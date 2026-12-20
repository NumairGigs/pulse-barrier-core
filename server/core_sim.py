"""Synthetic 77 GHz IWR1843 frame generator for offline testing."""

from __future__ import annotations

import math
import time
import numpy as np


class CoreRadarSimulator:
    VALID_SCENARIOS = ("BREATHING_SUBJECT", "EMPTY_ROOM", "MACRO_MOTION")

    def __init__(self, fs_slow_hz: float = 50.0) -> None:
        self.fs_slow = float(fs_slow_hz)
        self.c = 299792458.0
        self.fc = 77.0e9
        self.lam = self.c / self.fc
        self.slope = 60.0e12
        self.fs_fast = 10.0e6
        self.n_range = 101
        self.n_rd_d = 24
        self.n_rd_r = 40
        self.n_az = 61
        self.n_wave = 200
        self.range_axis = np.linspace(0.10, 3.00, self.n_range)
        self.aoa_grid = np.linspace(-60.0, 60.0, self.n_az)
        self.scenario = "BREATHING_SUBJECT"
        self.sim_time = 0.0
        self.frame_id = 0
        self.session_id = f"sim-{int(time.time())}"
        self._rng = np.random.default_rng(42)

    def set_scenario(self, scenario: str) -> None:
        if scenario not in self.VALID_SCENARIOS:
            raise ValueError(f"Unsupported scenario '{scenario}'. Valid: {self.VALID_SCENARIOS}")
        self.scenario = scenario

    def step(self, dt_s: float = 0.10) -> dict:
        self.sim_time += max(0.01, float(dt_s))
        self.frame_id += 1
        t = self.sim_time
        r = self.range_axis
        doppler_max_mms = round((self.lam * self.fs_slow / 4.0) * 1e3, 2)

        noise_floor = -68.0
        static_db = noise_floor + 34.0 * np.exp(-((r - 1.05) / 0.065) ** 2) + self._rng.normal(0.0, 0.8, r.size)
        dyn_db = noise_floor + self._rng.normal(0.0, 1.0, r.size)
        rd_db = np.full((self.n_rd_d, self.n_rd_r), noise_floor, dtype=float) + self._rng.normal(0.0, 1.2, (self.n_rd_d, self.n_rd_r))
        aoa_db = np.full(self.n_az, -24.0, dtype=float) + self._rng.normal(0.0, 0.5, self.n_az)

        t_axis = np.linspace(0.0, (self.n_wave - 1) / self.fs_slow, self.n_wave)
        t_rel = t - t_axis[::-1]

        detected = False
        state = "NO_LIFE"
        target_range_m = None
        target_az_deg = None
        snr_db = 0.0
        rr_bpm = None
        hr_bpm = None
        sqi_pct = 0.0
        vel_rms_mms = 0.0
        phase_disp = np.zeros(self.n_wave, dtype=float)
        rscg = np.zeros(self.n_wave, dtype=float)
        resp_harmonics = []

        if self.scenario == "BREATHING_SUBJECT":
            detected = True
            state = "MICRO_CARDIAC_LOCK"
            r0 = 1.85
            az0 = 12.0 + 1.5 * math.sin(0.08 * t)
            rr_true = 15.0 + 0.6 * math.sin(0.05 * t)
            hr_true = 72.0 + 2.5 * math.sin(0.07 * t)
            f_r = rr_true / 60.0
            f_h = hr_true / 60.0
            snr_db = 24.5 + float(self._rng.normal(0.0, 0.4))
            dyn_db += snr_db * np.exp(-((r - r0) / 0.07) ** 2)
            r_idx = int(round((r0 - 0.10) / (3.00 - 0.10) * (self.n_rd_r - 1)))
            mid_d = self.n_rd_d // 2
            for d in range(self.n_rd_d):
                for rr in range(self.n_rd_r):
                    rd_db[d, rr] += snr_db * math.exp(-((rr - r_idx) / 1.4) ** 2 - ((d - mid_d) / 1.8) ** 2)
            aoa_db = -22.0 + 22.0 * np.exp(-((self.aoa_grid - az0) / 9.5) ** 2)
            phase_disp = (
                1.65 * np.sin(2.0 * math.pi * f_r * t_rel)
                + 0.24 * np.sin(2.0 * math.pi * f_h * t_rel)
                + self._rng.normal(0.0, 0.03, self.n_wave)
            )
            rscg = (
                0.85 * np.sin(2.0 * math.pi * f_h * t_rel)
                + 0.35 * np.sin(4.0 * math.pi * f_h * t_rel + 0.4)
                + self._rng.normal(0.0, 0.04, self.n_wave)
            )
            vel = np.gradient(phase_disp, 1.0 / self.fs_slow)
            vel_rms_mms = float(np.sqrt(np.mean(vel ** 2)))
            target_range_m = round(r0, 3)
            target_az_deg = round(az0, 1)
            rr_bpm = round(rr_true, 1)
            hr_bpm = round(hr_true, 1)
            sqi_pct = 86.0
            resp_harmonics = [round(2.0 * f_r, 3), round(3.0 * f_r, 3)]

        elif self.scenario == "MACRO_MOTION":
            detected = True
            state = "MACRO_LIFE_MOVEMENT"
            r0 = 1.60 + 0.22 * math.sin(0.6 * t)
            az0 = -8.0 + 10.0 * math.sin(0.45 * t)
            snr_db = 28.0 + float(self._rng.normal(0.0, 0.6))
            dyn_db += snr_db * np.exp(-((r - r0) / 0.11) ** 2)
            r_idx = int(round((r0 - 0.10) / (3.00 - 0.10) * (self.n_rd_r - 1)))
            mid_d = self.n_rd_d // 2
            d_shift = int(round(4.0 * math.cos(0.6 * t)))
            for d in range(self.n_rd_d):
                for rr in range(self.n_rd_r):
                    rd_db[d, rr] += snr_db * math.exp(-((rr - r_idx) / 2.2) ** 2 - ((d - (mid_d + d_shift)) / 2.5) ** 2)
            aoa_db = -20.0 + 20.0 * np.exp(-((self.aoa_grid - az0) / 11.0) ** 2)
            phase_disp = 6.5 * np.sin(2.0 * math.pi * 0.65 * t_rel) + self._rng.normal(0.0, 0.3, self.n_wave)
            rscg = np.zeros(self.n_wave, dtype=float)
            vel = np.gradient(phase_disp, 1.0 / self.fs_slow)
            vel_rms_mms = float(np.sqrt(np.mean(vel ** 2)))
            target_range_m = round(r0, 3)
            target_az_deg = round(az0, 1)
            sqi_pct = 0.0

        return {
            "session_id": self.session_id,
            "epoch": 1,
            "frame_id": self.frame_id,
            "timestamp_s": round(t, 4),
            "source": "SIMULATOR",
            "profile": "high_res_50hz",
            "lvds_layout": "non_interleaved_qi",
            "capture_integrity": "ok",
            "state": state,
            "detected": detected,
            "target_range_m": target_range_m,
            "target_az_deg": target_az_deg,
            "snr_db": round(snr_db, 2),
            "rr_bpm": rr_bpm,
            "hr_bpm": hr_bpm,
            "sqi_pct": round(sqi_pct, 1),
            "vel_rms_mms": round(vel_rms_mms, 2),
            "brcmi_active": True,
            "barrier_detected": True,
            "barrier_range_m": 1.05,
            "barrier_snr_db": 34.0,
            "doppler_max_mms": doppler_max_mms,
            "fs_slow_hz": self.fs_slow,
            "range_axis_m": np.round(r, 3).tolist(),
            "range_dyn_db": np.round(dyn_db, 2).tolist(),
            "range_static_db": np.round(static_db, 2).tolist(),
            "range_doppler_db": np.round(rd_db, 2).tolist(),
            "aoa_grid_deg": np.round(self.aoa_grid, 1).tolist(),
            "aoa_spectrum_db": np.round(aoa_db, 2).tolist(),
            "time_axis_s": np.round(t_axis, 3).tolist(),
            "phase_disp_mm": np.round(phase_disp, 4).tolist(),
            "rscg_wave": np.round(rscg, 4).tolist(),
            "resp_harmonics_hz": resp_harmonics,
        }
