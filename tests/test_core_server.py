"""Unit tests for the telemetry server, WebSocket stream, and CSV recorder."""

from __future__ import annotations

import csv
import json
import sys
import time
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "telemetry_server"))

import core_server  # noqa: E402
from core_sim import CoreRadarSimulator  # noqa: E402


@pytest.fixture(autouse=True)
def _reset_state(tmp_path, monkeypatch):
    monkeypatch.setattr(core_server, "CAPTURES_DIR", tmp_path / "captures")
    core_server.state.reset("BREATHING_SUBJECT")
    yield
    core_server.state.reset("BREATHING_SUBJECT")


def _sample_live_frame(frame_id: int = 1, epoch: int = 1, session_id: str = "s1", **overrides):
    sim = CoreRadarSimulator()
    fr = sim.step(0.10)
    fr["session_id"] = session_id
    fr["epoch"] = epoch
    fr["frame_id"] = frame_id
    fr["source"] = "MATLAB_LIVE"
    fr.update(overrides)
    return fr


def test_index_static_and_security_headers():
    with TestClient(core_server.app) as client:
        r = client.get("/")
        assert r.status_code == 200
        assert "PULSE-BARRIER Core" in r.text
        assert r.headers.get("x-frame-options") == "DENY"
        assert "frame-ancestors 'none'" in r.headers.get("content-security-policy", "")
        assert client.get("/static/core.css").status_code == 200
        assert client.get("/static/core.js").status_code == 200


def test_rejects_extra_fields_and_nan_inf():
    with TestClient(core_server.app) as client:
        bad_extra = _sample_live_frame(extra_x=123.0)
        assert client.post("/api/frame", json=bad_extra).status_code == 422

        bad_nan = json.dumps(_sample_live_frame()).replace('"snr_db": 24.', '"snr_db": NaN')
        if "NaN" not in bad_nan:
            bad_nan = json.dumps({**_sample_live_frame(), "extra_nan": 1}).replace(": 1}", ": NaN}")
        r = client.post("/api/frame", content=bad_nan, headers={"Content-Type": "application/json"})
        assert r.status_code == 422


def test_live_ingest_ordering_and_timeout_clears_vitals():
    with TestClient(core_server.app) as client:
        assert client.post("/api/frame", json=_sample_live_frame(frame_id=5, hr_bpm=78.0)).status_code == 200
        assert client.post("/api/frame", json=_sample_live_frame(frame_id=5)).status_code == 409
        assert client.post("/api/frame", json=_sample_live_frame(frame_id=4)).status_code == 409
        assert client.post("/api/frame", json=_sample_live_frame(frame_id=1, epoch=2, hr_bpm=74.0)).status_code == 200

        st = client.get("/api/state").json()
        assert st["source"] == "MATLAB_LIVE"
        assert st["offline"] is False
        assert st["hr_bpm"] == 74.0

        core_server.state.last_live_rx_s = time.time() - 5.0
        st_off = client.get("/api/state").json()
        assert st_off["source"] == "RADAR_OFFLINE"
        assert st_off["offline"] is True
        assert st_off["hr_bpm"] is None
        assert st_off["rr_bpm"] is None
        assert st_off["target_range_m"] is None


def test_mode_isolation_live_and_simulator():
    with TestClient(core_server.app) as client:
        client.post("/api/mode", json={"mode": "LIVE"})
        st = client.get("/api/state").json()
        assert st["source"] == "RADAR_OFFLINE"
        assert st["offline"] is True

        client.post("/api/mode", json={"mode": "SIMULATOR"})
        r = client.post("/api/frame", json=_sample_live_frame(frame_id=1))
        assert r.status_code == 200
        assert r.json()["status"] == "IGNORED_IN_SIMULATOR_MODE"
        st2 = client.get("/api/state").json()
        assert st2["source"] == "SIMULATOR"


def test_csv_recording_unique_filenames_and_escaping():
    with TestClient(core_server.app) as client:
        r1 = client.post("/api/record/start").json()
        assert r1["recording_active"] is True
        f1 = core_server.CAPTURES_DIR / r1["file"]
        assert f1.exists()

        fr = _sample_live_frame(frame_id=1, session_id="sess,with,commas", hr_bpm=72.5)
        assert client.post("/api/frame", json=fr).status_code == 200
        stop1 = client.post("/api/record/stop").json()
        assert stop1["rows"] == 1

        r2 = client.post("/api/record/start").json()
        assert r2["file"] != r1["file"]
        client.post("/api/record/stop")

        with f1.open("r", encoding="utf-8", newline="") as fh:
            rows = list(csv.reader(fh))
        assert len(rows) == 2
        assert len(rows[0]) == len(rows[1])
        assert rows[1][1] == "sess,with,commas"


def test_websocket_streams_json_and_simulator_scenarios():
    with TestClient(core_server.app) as client:
        client.post("/api/scenario", json={"scenario": "EMPTY_ROOM"})
        with client.websocket_connect("/ws") as ws:
            msg = json.loads(ws.receive_text())
            assert msg["source"] == "SIMULATOR"
            assert msg["state"] == "NO_LIFE"
            assert msg["hr_bpm"] is None
            assert msg["rr_bpm"] is None

        client.post("/api/scenario", json={"scenario": "MACRO_MOTION"})
        st = client.get("/api/state").json()
        assert st["state"] == "MACRO_LIFE_MOVEMENT"
        assert st["hr_bpm"] is None
