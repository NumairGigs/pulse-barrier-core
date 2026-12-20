"""FastAPI and WebSocket telemetry server for TI IWR1843BOOST + DCA1000EVM."""

from __future__ import annotations

import asyncio
import concurrent.futures
import contextlib
import csv
import json
import os
import secrets
import time
from pathlib import Path
from typing import Any, Literal, Optional

from fastapi import FastAPI, Request, WebSocket, WebSocketDisconnect
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, ConfigDict, Field, model_validator

try:
    from core_sim import CoreRadarSimulator
except ImportError:
    from telemetry_server.core_sim import CoreRadarSimulator


BASE_DIR = Path(__file__).resolve().parents[1]
DASHBOARD_DIR = BASE_DIR / "web_dashboard"
CAPTURES_DIR = BASE_DIR / "captures"
LIVE_STALE_TIMEOUT_S = 2.0
VALID_MODES = ("AUTO", "SIMULATOR", "LIVE")


class CoreFramePayload(BaseModel):
    model_config = ConfigDict(extra="forbid", allow_inf_nan=False)

    session_id: str = Field(min_length=1, max_length=64)
    epoch: int = Field(ge=1)
    frame_id: int = Field(ge=1)
    timestamp_s: float = Field(ge=0.0)
    source: Literal["MATLAB_LIVE", "MATLAB_SIM", "REPLAY", "SIMULATOR", "RADAR_OFFLINE"]
    profile: str = Field(default="high_res_50hz", min_length=1, max_length=32)
    lvds_layout: str = Field(default="non_interleaved_qi", min_length=1, max_length=32)
    capture_integrity: Literal["ok", "packet_loss", "corrupt", "offline"] = "ok"
    state: Literal["NO_LIFE", "MACRO_LIFE_MOVEMENT", "LOW_SQI_SEARCHING", "MICRO_CARDIAC_LOCK"]
    detected: bool
    target_range_m: Optional[float] = Field(default=None, ge=0.0, le=100.0)
    target_az_deg: Optional[float] = Field(default=None, ge=-90.0, le=90.0)
    snr_db: float = Field(default=0.0, ge=-40.0, le=120.0)
    rr_bpm: Optional[float] = Field(default=None, ge=0.0, le=100.0)
    hr_bpm: Optional[float] = Field(default=None, ge=0.0, le=260.0)
    sqi_pct: float = Field(default=0.0, ge=0.0, le=100.0)
    vel_rms_mms: float = Field(default=0.0, ge=0.0)
    brcmi_active: bool = False
    barrier_detected: bool = False
    barrier_range_m: Optional[float] = Field(default=None, ge=0.0, le=100.0)
    barrier_snr_db: float = Field(default=0.0, ge=-40.0, le=120.0)
    doppler_max_mms: float = Field(default=48.0, gt=0.0)
    fs_slow_hz: float = Field(default=50.0, gt=0.0)
    range_axis_m: list[float] = Field(default_factory=list, max_length=256)
    range_dyn_db: list[float] = Field(default_factory=list, max_length=256)
    range_static_db: list[float] = Field(default_factory=list, max_length=256)
    range_doppler_db: list[list[float]] = Field(default_factory=list, max_length=64)
    aoa_grid_deg: list[float] = Field(default_factory=list, max_length=181)
    aoa_spectrum_db: list[float] = Field(default_factory=list, max_length=181)
    time_axis_s: list[float] = Field(default_factory=list, max_length=512)
    phase_disp_mm: list[float] = Field(default_factory=list, max_length=512)
    rscg_wave: list[float] = Field(default_factory=list, max_length=512)
    resp_harmonics_hz: list[float] = Field(default_factory=list, max_length=16)

    @model_validator(mode="after")
    def check_vector_lengths(self) -> "CoreFramePayload":
        if self.range_axis_m:
            n = len(self.range_axis_m)
            if len(self.range_dyn_db) != n or len(self.range_static_db) != n:
                raise ValueError("range_dyn_db and range_static_db lengths must match range_axis_m")
        if self.aoa_grid_deg and len(self.aoa_spectrum_db) != len(self.aoa_grid_deg):
            raise ValueError("aoa_spectrum_db length must match aoa_grid_deg")
        if self.time_axis_s and (
            len(self.phase_disp_mm) != len(self.time_axis_s)
            or len(self.rscg_wave) != len(self.time_axis_s)
        ):
            raise ValueError("phase_disp_mm and rscg_wave lengths must match time_axis_s")
        return self


class ModeRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    mode: Literal["AUTO", "SIMULATOR", "LIVE"]


class ScenarioRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    scenario: Literal["BREATHING_SUBJECT", "EMPTY_ROOM", "MACRO_MOTION"]


class _ServerState:
    def __init__(self) -> None:
        self.mode: str = "AUTO"
        self.sim = CoreRadarSimulator()
        self.latest_sim_frame: dict[str, Any] = self.sim.step(0.10)
        self.latest_live_frame: dict[str, Any] | None = None
        self.last_live_rx_s: float = 0.0
        self.last_seq: tuple[str, int, int] | None = None
        self.live_latched: bool = False
        self.recording_active: bool = False
        self.recording_path: Path | None = None
        self.recording_rows: int = 0
        self.ws_clients: set[WebSocket] = set()
        self.disk_io = concurrent.futures.ThreadPoolExecutor(max_workers=1, thread_name_prefix="pb-csv")

    def reset(self, scenario: str = "BREATHING_SUBJECT") -> None:
        self.mode = "AUTO"
        self.sim = CoreRadarSimulator()
        self.sim.set_scenario(scenario)
        self.latest_sim_frame = self.sim.step(0.10)
        self.latest_live_frame = None
        self.last_live_rx_s = 0.0
        self.last_seq = None
        self.live_latched = False
        self.recording_active = False
        self.recording_path = None
        self.recording_rows = 0


state = _ServerState()

CSV_HEADER = [
    "server_unix_s",
    "session_id",
    "epoch",
    "frame_id",
    "timestamp_s",
    "source",
    "profile",
    "lvds_layout",
    "capture_integrity",
    "state",
    "detected",
    "target_range_m",
    "target_az_deg",
    "snr_db",
    "rr_bpm",
    "hr_bpm",
    "sqi_pct",
    "vel_rms_mms",
    "brcmi_active",
    "barrier_detected",
    "barrier_range_m",
    "barrier_snr_db",
]


def _safe_capture_path(filename: str) -> Path:
    base_abs = os.path.abspath(str(CAPTURES_DIR))
    full_abs = os.path.abspath(os.path.join(base_abs, filename))
    if os.path.commonpath([full_abs, base_abs]) != base_abs:
        raise ValueError("Invalid capture path")
    return Path(full_abs)


def _init_csv_sync(path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="", encoding="utf-8") as fh:
        writer = csv.writer(fh)
        writer.writerow(CSV_HEADER)


def _append_csv_sync(path: Path, row: list[Any]) -> None:
    with path.open("a", newline="", encoding="utf-8") as fh:
        writer = csv.writer(fh)
        writer.writerow(row)


def build_offline_frame(now_s: float, reason: str = "no_live_stream") -> dict[str, Any]:
    return {
        "session_id": "offline",
        "epoch": 1,
        "frame_id": 0,
        "timestamp_s": round(now_s, 3),
        "source": "RADAR_OFFLINE",
        "profile": state.latest_live_frame["profile"] if state.latest_live_frame else "high_res_50hz",
        "lvds_layout": state.latest_live_frame["lvds_layout"] if state.latest_live_frame else "non_interleaved_qi",
        "capture_integrity": "offline",
        "state": "NO_LIFE",
        "detected": False,
        "target_range_m": None,
        "target_az_deg": None,
        "snr_db": 0.0,
        "rr_bpm": None,
        "hr_bpm": None,
        "sqi_pct": 0.0,
        "vel_rms_mms": 0.0,
        "brcmi_active": False,
        "barrier_detected": False,
        "barrier_range_m": None,
        "barrier_snr_db": 0.0,
        "doppler_max_mms": state.latest_live_frame["doppler_max_mms"] if state.latest_live_frame else 48.0,
        "fs_slow_hz": state.latest_live_frame["fs_slow_hz"] if state.latest_live_frame else 50.0,
        "range_axis_m": [],
        "range_dyn_db": [],
        "range_static_db": [],
        "range_doppler_db": [],
        "aoa_grid_deg": [],
        "aoa_spectrum_db": [],
        "time_axis_s": [],
        "phase_disp_mm": [],
        "rscg_wave": [],
        "resp_harmonics_hz": [],
        "stale": True,
        "offline": True,
        "offline_reason": reason,
        "stream_age_s": round(max(0.0, now_s - state.last_live_rx_s), 3) if state.last_live_rx_s > 0 else None,
        "server_mode": state.mode,
        "recording_active": state.recording_active,
        "recording_file": state.recording_path.name if state.recording_path else None,
        "recording_rows": state.recording_rows,
    }


def resolve_current_frame(now_s: float) -> dict[str, Any]:
    if state.mode == "SIMULATOR":
        frame = dict(state.latest_sim_frame)
        frame["stale"] = False
        frame["offline"] = False
        frame["stream_age_s"] = 0.0
    elif state.mode == "LIVE" or state.live_latched:
        if state.latest_live_frame is not None and state.last_live_rx_s > 0:
            age = max(0.0, now_s - state.last_live_rx_s)
            if age <= LIVE_STALE_TIMEOUT_S and state.latest_live_frame.get("source") != "RADAR_OFFLINE":
                frame = dict(state.latest_live_frame)
                frame["stale"] = False
                frame["offline"] = False
                frame["stream_age_s"] = round(age, 3)
            else:
                frame = build_offline_frame(now_s, reason="live_stream_timeout")
        else:
            frame = build_offline_frame(now_s, reason="awaiting_live_stream")
    else:
        frame = dict(state.latest_sim_frame)
        frame["stale"] = False
        frame["offline"] = False
        frame["stream_age_s"] = 0.0

    frame["server_mode"] = state.mode
    frame["recording_active"] = state.recording_active
    frame["recording_file"] = state.recording_path.name if state.recording_path else None
    frame["recording_rows"] = state.recording_rows
    return frame


def _frame_to_csv_row(now_s: float, frame: dict[str, Any]) -> list[Any]:
    return [
        round(now_s, 4),
        frame["session_id"],
        frame["epoch"],
        frame["frame_id"],
        frame["timestamp_s"],
        frame["source"],
        frame["profile"],
        frame["lvds_layout"],
        frame["capture_integrity"],
        frame["state"],
        int(bool(frame["detected"])),
        "" if frame["target_range_m"] is None else frame["target_range_m"],
        "" if frame["target_az_deg"] is None else frame["target_az_deg"],
        frame["snr_db"],
        "" if frame["rr_bpm"] is None else frame["rr_bpm"],
        "" if frame["hr_bpm"] is None else frame["hr_bpm"],
        frame["sqi_pct"],
        frame["vel_rms_mms"],
        int(bool(frame["brcmi_active"])),
        int(bool(frame["barrier_detected"])),
        "" if frame["barrier_range_m"] is None else frame["barrier_range_m"],
        frame["barrier_snr_db"],
    ]


async def _sim_ticker() -> None:
    """Single shared simulator clock so multiple open browser tabs never speed up time."""
    while True:
        state.latest_sim_frame = state.sim.step(0.10)
        await asyncio.sleep(0.10)


@contextlib.asynccontextmanager
async def lifespan(_app: FastAPI):
    task = asyncio.create_task(_sim_ticker())
    try:
        yield
    finally:
        task.cancel()
        with contextlib.suppress(asyncio.CancelledError):
            await task


app = FastAPI(title="PULSE-BARRIER CORE", version="1.0", lifespan=lifespan)

app.add_middleware(
    CORSMiddleware,
    allow_origin_regex=r"^https?://(localhost|127\.0\.0\.1)(:\d+)?$",
    allow_credentials=False,
    allow_methods=["GET", "POST", "OPTIONS"],
    allow_headers=["Content-Type"],
)


@app.middleware("http")
async def security_headers_middleware(request: Request, call_next):
    resp = await call_next(request)
    resp.headers["X-Frame-Options"] = "DENY"
    resp.headers["X-Content-Type-Options"] = "nosniff"
    resp.headers["Content-Security-Policy"] = (
        "default-src 'self'; "
        "connect-src 'self' ws: wss:; "
        "img-src 'self' data:; "
        "style-src 'self'; "
        "script-src 'self'; "
        "frame-ancestors 'none'"
    )
    return resp


@app.exception_handler(RequestValidationError)
async def validation_error_handler(_request: Request, exc: RequestValidationError):
    detail = [
        {"loc": list(e.get("loc", ())), "msg": str(e.get("msg", "")), "type": str(e.get("type", ""))}
        for e in exc.errors()
    ]
    return JSONResponse({"status": "ERROR", "error": "Invalid payload", "detail": detail}, status_code=422)


app.mount("/static", StaticFiles(directory=str(DASHBOARD_DIR)), name="static")


@app.get("/")
async def index():
    idx = DASHBOARD_DIR / "index.html"
    if not idx.exists():
        return JSONResponse({"error": "web_dashboard/index.html missing"}, status_code=404)
    return FileResponse(str(idx))


@app.get("/api/health")
async def health():
    now_s = time.time()
    frame = resolve_current_frame(now_s)
    return {
        "status": "ONLINE",
        "version": app.version,
        "mode": state.mode,
        "source": frame["source"],
        "offline": frame["offline"],
        "stale": frame["stale"],
        "stream_age_s": frame["stream_age_s"],
        "scenario": state.sim.scenario,
        "ws_clients": len(state.ws_clients),
        "recording_active": state.recording_active,
        "recording_file": state.recording_path.name if state.recording_path else None,
        "recording_rows": state.recording_rows,
    }


@app.get("/api/state")
async def get_state():
    return resolve_current_frame(time.time())


@app.post("/api/frame")
async def ingest_frame(payload: CoreFramePayload):
    if state.mode == "SIMULATOR":
        return {"status": "IGNORED_IN_SIMULATOR_MODE"}

    now_s = time.time()
    data = payload.model_dump()
    try:
        json.dumps(data, separators=(",", ":"), allow_nan=False)
    except ValueError as exc:
        return JSONResponse({"status": "ERROR", "error": f"Non-finite value rejected: {exc}"}, status_code=422)

    seq = (payload.session_id, payload.epoch, payload.frame_id)
    if state.last_seq is not None and state.last_seq[0] == seq[0]:
        if seq[1] < state.last_seq[1] or (seq[1] == state.last_seq[1] and seq[2] <= state.last_seq[2]):
            return JSONResponse(
                {"status": "DROPPED_OUT_OF_ORDER", "received": list(seq), "last_accepted": list(state.last_seq)},
                status_code=409,
            )

    state.last_seq = seq
    state.latest_live_frame = data
    is_offline_src = payload.source == "RADAR_OFFLINE"
    state.last_live_rx_s = 0.0 if is_offline_src else now_s
    state.live_latched = True

    if state.recording_active and state.recording_path is not None and not is_offline_src:
        row = _frame_to_csv_row(now_s, data)
        rec_path = state.recording_path
        loop = asyncio.get_running_loop()
        await loop.run_in_executor(state.disk_io, _append_csv_sync, rec_path, row)
        state.recording_rows += 1

    return {"status": "ACCEPTED", "source": payload.source, "frame_id": payload.frame_id}


@app.post("/api/mode")
async def set_mode(req: ModeRequest):
    state.mode = req.mode
    if req.mode == "SIMULATOR":
        state.live_latched = False
        state.latest_live_frame = None
        state.last_live_rx_s = 0.0
        state.last_seq = None
    elif req.mode == "LIVE":
        state.live_latched = True
    else:
        state.live_latched = False
    return {"status": "OK", "mode": state.mode}


@app.post("/api/scenario")
async def set_scenario(req: ScenarioRequest):
    state.sim.set_scenario(req.scenario)
    state.latest_sim_frame = state.sim.step(0.10)
    return {"status": "OK", "scenario": state.sim.scenario}


@app.post("/api/record/start")
async def start_recording():
    if state.recording_active and state.recording_path is not None:
        return {
            "status": "ALREADY_RECORDING",
            "recording_active": True,
            "file": state.recording_path.name,
            "rows": state.recording_rows,
        }
    tag = time.strftime("%Y%m%d_%H%M%S", time.gmtime())
    filename = f"sess_{tag}_{secrets.token_hex(3)}.csv"
    out_path = _safe_capture_path(filename)
    loop = asyncio.get_running_loop()
    # Initialize file header before setting recording_active so no append can be truncated.
    await loop.run_in_executor(state.disk_io, _init_csv_sync, out_path)
    state.recording_path = out_path
    state.recording_rows = 0
    state.recording_active = True
    return {"status": "RECORDING", "recording_active": True, "file": out_path.name, "rows": 0}


@app.post("/api/record/stop")
async def stop_recording():
    fname = state.recording_path.name if state.recording_path else None
    rows = state.recording_rows
    state.recording_active = False
    state.recording_path = None
    state.recording_rows = 0
    return {"status": "STOPPED", "recording_active": False, "file": fname, "rows": rows}


@app.websocket("/ws")
async def ws_stream(websocket: WebSocket):
    await websocket.accept()
    state.ws_clients.add(websocket)
    try:
        while True:
            frame = resolve_current_frame(time.time())
            await websocket.send_text(json.dumps(frame, separators=(",", ":"), allow_nan=False))
            await asyncio.sleep(0.10)
    except (WebSocketDisconnect, RuntimeError, ConnectionResetError, BrokenPipeError):
        pass
    finally:
        state.ws_clients.discard(websocket)


if __name__ == "__main__":
    import uvicorn

    host = os.environ.get("PB_HOST", "127.0.0.1")
    port = int(os.environ.get("PB_PORT", "8000"))
    print(f"PULSE-BARRIER CORE listening at http://{host}:{port}")
    uvicorn.run("core_server:app", host=host, port=port, reload=False, log_level="warning")
