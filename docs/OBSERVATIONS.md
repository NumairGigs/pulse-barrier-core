# Engineering observations and verification notes

This note summarizes measured results from the test suites, live end-to-end streaming checks, and browser verification, along with engineering issues identified and resolved during development.

## Automated verification summary

| Check | Scope | Result | Measured highlights |
| :--- | :--- | :--- | :--- |
| `pytest tests/test_core_server.py` | FastAPI validation, ordering, offline timeout, mode isolation, CSV escaping, WebSocket | 6/6 passed (0.71 s) | Rejects extra fields and `NaN` with HTTP 422; drops stale `(session_id, epoch, frame_id)` with HTTP 409; clears vitals after 2.0 s live timeout |
| `tests/test_core_matlab.m` (MATLAB R2026b) | 3 LVDS layouts, UDP gap tainting, uint32 wraparound, apnea gating, Capon clutter rejection, BR-CMI gate, synthetic lock | 8/8 passed | Synthetic 100 Hz lock measured 15.1 BrPM (truth 15.0 BrPM), 75.0 BPM (truth 75.0 BPM), SQI 100% |
| MATLAB to FastAPI live ingest | `run_core(2, 'high_res_50hz')` posting to `core_server.py` | Passed | Verified JSON array encoding via `num2cell`, monotonic frame ingestion, and browser rendering |
| Browser click-through QA | Desktop `1280x800`, Tablet `900x700`, Mobile `390x844`, Lab Dark and Daylight Bench themes | Passed | 0 console errors, 0 CSP violations, 0 horizontal overflow, 44 px minimum touch targets on mobile |

## Key technical observations

### 1. Linear detrending biases short respiration windows
On an 8 s window containing two 0.25 Hz respiratory cycles (15.0 BrPM), applying `detrend(..., 'linear')` to unwrapped chest displacement tilted the sinusoid and shifted the spectral peak down to 13.18 BrPM (a 12% error). Switching to DC mean subtraction (`disp_mm - mean(disp_mm)`) paired with 3-point log-parabolic peak interpolation brought the estimate back to 15.1 BrPM.

### 2. Static clutter hijacks azimuth estimation without slow-time MTI
When a strong static reflector (such as a wall or chair at `-35` deg, `+24` dB stronger than the subject) shares the same range bin as a breathing subject at `+20` deg, running Capon MVDR on raw complex slow-time snapshots steers the beam onto the static reflector. Subtracting the slow-time mean per range bin before building the spatial covariance matrix restores lock onto the `+20` deg target within 4 deg.

### 3. Single-element MATLAB arrays require cell wrapping for strict JSON schemas
MATLAB's `jsonencode` serializes a 1-element numeric vector (for example, a single detected respiratory harmonic `[0.5]`) as a scalar (`0.5`) rather than a JSON array (`[0.5]`), causing strict Pydantic validation (`list[float]`) to return HTTP 422. Assigning `num2cell(...)` directly to struct fields in `core_publish.m` forces `jsonencode` to emit `[0.5]` consistently.

### 4. Packet-loss gaps across frame boundaries must taint both frames
In raw DCA1000EVM UDP streams, a dropped packet near a 32,768-byte frame boundary can require zero-filling that crosses from frame `N` into frame `N+1`. Storing dropped byte intervals as `[gap_start, gap_end]` ranges in `core_decode_lvds.m` ensures both affected frames are labeled `packet_loss`, while drops exceeding two frame lengths trigger a clean epoch reset instead of corrupting subsequent frames.

### 5. Web UI observations from live browser testing
- Polar sector geometry: placing the `0 deg` azimuth label using a fixed pixel offset (`R + 10`) instead of a percentage radius (`1.05 * rMax`) eliminated top-edge clipping and prevented collision between the `+60 deg` spoke label and the `3.0 m` range ring label.
- Command bar density: keeping the header controls concise allowed the entire command bar to fit on a single 56.7 px row at `1280x800`, keeping the Spatial Detection Sector, Cardiopulmonary Lock panel, Range Profile, and Range-Doppler Map visible above the fold.
- Fail-closed telemetry: switching to `Live Only` with no active MATLAB stream transitions the monitor to `RADAR OFFLINE` within one poll interval, replaces `HR`, `RR`, and `SQI` with `--`, clears all five canvases, and surfaces the hardware bring-up steps with a single-click simulator fallback.
- Dual bench themes: Lab Dark (`#0B0F14` / `#121820`) and Daylight Bench Light (`#F1F5F9` / `#FFFFFF`) both pass WCAG AA text contrast (`>= 5.9:1` on primary accents and `>= 7.0:1` on secondary labels) and use distinct Range-Doppler colormaps so target peaks stay legible under bright lab lighting.

## Scope and current limitations

- Physical hardware validation on a live TI IWR1843BOOST + DCA1000EVM bench is the next milestone; current quantitative accuracy metrics come from synthetic complex baseband radar simulations and unit tests.
- The default LVDS wire layout is `non_interleaved_qi` (TI mmWave SDK 3.x with `adcbufCfg -1 0 1 1 1`). Because firmware builds differ, `probe_lvds_layout.m` must be run once on the first captured `.bin` file to confirm the active hardware wire format.
- Blood pressure surrogates and clinical triage labels are excluded from this repository because they require paired reference-sensor calibration data (such as ECG or PPG under an ethics-approved protocol).
