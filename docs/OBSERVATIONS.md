# Engineering observations and verification notes

This note records measured results from the MATLAB R2026b Monte Carlo benchmark, unit test suites, and live end-to-end MATLAB-to-browser streaming, along with five technical defects caught and resolved during verification.

## Automated verification summary

| Check | Scope | Result | Measured highlights |
| :--- | :--- | :--- | :--- |
| `pytest tests/test_core_server.py` | FastAPI validation, HTTP 409 ordering, 2.0 s offline timeout, mode isolation, CSV escaping, WebSocket | 6/6 passed | Rejects extra fields and `NaN` with HTTP 422; clears stale vitals after 2.0 s timeout |
| `tests/test_core_matlab.m` (MATLAB R2026b) | 3 LVDS layouts, UDP gap tainting, `uint32` wraparound, apnea gating, Capon clutter rejection, BR-CMI gate, synthetic lock | 8/8 passed | Synthetic 100 Hz lock: 15.1 BrPM (truth 15.0 BrPM), 75.0 BPM (truth 75.0 BPM), SQI 100% |
| `matlab_simulation/evaluate_dsp(10)` | Monte Carlo SNR sweep (`-15` to `+15 dB`), `+24 dB` same-bin clutter, empty room, apnea, macro motion | Passed | Sharp CFAR knee between 0 dB (0% lock) and +5 dB (100% lock, 0.10 BrPM RR MAE, 0.03 BPM HR MAE); 0% false locks on empty room, apnea, and macro motion |
| Live MATLAB to browser stream | `run_synthetic_demo.m` posting `core_dsp.m` output to `core_server.py` and `web_dashboard/` | Passed | Rendered `MATLAB SIM` badge, 75.0 BPM / 14.9 BrPM, 100% SQI, auto-scaled Range-FFT profile, and automatic `RADAR OFFLINE` transition 2.0 s after stream end |

## Quantitative MATLAB DSP benchmark (`evaluate_dsp(10)`)

Measured on `cardiac_100hz` (`N = 10` Monte Carlo trials per operating point; truth `R = 1.854 m`, `Az = +12.0 deg`, `RR = 15.0 BrPM`, `HR = 75.0 BPM`, `+30 dB` static barrier at `1.05 m`):

| Target SNR (dB) | Detection rate | Cardiac lock | Range MAE (cm) | AoA MAE (deg) | RR MAE (BrPM) | HR MAE (BPM) | Mean SQI |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| -15 dB | 0% | 0% | -- | -- | -- | -- | -- |
| -10 dB | 0% | 0% | -- | -- | -- | -- | -- |
| -5 dB | 0% | 0% | -- | -- | -- | -- | -- |
| 0 dB | 0% | 0% | -- | -- | -- | -- | -- |
| 5 dB | 100% | 100% | 0.00 | 0.00 | 0.10 | 0.03 | 100% |
| 10 dB | 100% | 100% | 0.00 | 0.00 | 0.10 | 0.02 | 100% |
| 15 dB | 100% | 100% | 0.00 | 0.00 | 0.10 | 0.01 | 100% |

Edge-case and clutter results (`high_res_50hz`, `N = 10` trials each):
- Same-bin `+24 dB` static clutter (`-35 deg` reflector vs `+20 deg` breathing subject): AoA MAE = `0.00 deg`.
- Empty room (pure complex Gaussian noise): `0%` false detection rate.
- Stationary apnea subject: `0%` false RR lock, `0%` false HR lock.
- Macro body motion (`7.0 mm` at `0.80 Hz`, RMS velocity `> 18 mm/s`): `100%` `MACRO_LIFE_MOVEMENT` classification, `0%` false vital emission.

## Key technical findings resolved during testing

### 1. BR-CMI self-cancellation in free space
When no separate rigid wall was present (for example, an open-room macro-motion benchmark), the residual DC term of a moving human became the strongest static bin. Conjugating `rf_d(1, barrier_bin, :)` against the target bin canceled the subject's own motion (`vel_rms` collapsed from `24.9 mm/s` to `0.20 mm/s`), bypassing the macro-motion gate. Adding a `+6 dB` static-to-dynamic dominance check (`static_pwr >= 4 * dyn_pwr`) on the barrier pilot plus a `+/-2` range-bin target exclusion guard eliminated self-cancellation and restored `100%` macro-motion gating.

### 2. Hardcoded Range Profile y-axis clipped real MATLAB FFT power
The browser Range Profile originally used fixed `-85` to `-15 dB` y-axis bounds calibrated to `core_sim.py`. Live streaming from `core_dsp.m` revealed that unnormalized MATLAB Range-FFT power sits between `0` and `+80 dB`, pegging the live trace to the top rail. Switching `web_dashboard/core.js` to auto-scale across `range_dyn_db`, `range_static_db`, and `peakHoldData` resolved the clipping for both simulator and live MATLAB feeds.

### 3. Linear detrending biases short respiration windows
On an 8 s window containing two 0.25 Hz respiratory cycles (15.0 BrPM), applying linear detrending to unwrapped chest displacement tilted the sinusoid and shifted the spectral peak down to 13.18 BrPM. Replacing it with DC mean subtraction and 3-point log-parabolic peak interpolation restored accuracy to `0.10 BrPM` MAE.

### 4. Static clutter hijacks Capon MVDR without slow-time MTI
When a `+24 dB` static reflector at `-35 deg` shares the target's range bin, running Capon MVDR on raw slow-time snapshots steers the beam onto the reflector. Removing the slow-time mean per range bin before forming the spatial covariance matrix recovered the `+20 deg` subject with `0.00 deg` MAE in the Monte Carlo clutter test.

### 5. Single-element MATLAB arrays require cell wrapping for strict JSON schemas
MATLAB's `jsonencode` emits a 1-element numeric vector (such as a single harmonic `[0.5]`) as a bare scalar `0.5`, which fails strict Pydantic `list[float]` validation with HTTP 422. Assigning `num2cell(...)` to struct fields in `radar_matlab/core_publish.m` guarantees JSON array serialization for all vector lengths.

## Scope and current limitations

- Quantitative accuracy metrics above are measured on synthetic complex baseband radar models in MATLAB R2026b; paired live hardware validation on a physical TI IWR1843BOOST + DCA1000EVM bench is the next experimental phase.
- Because mmWave SDK firmware builds vary, `radar_matlab/probe_lvds_layout.m` must be run once on the first captured `.bin` file to confirm whether the board streams `non_interleaved_qi`, `non_interleaved_iq`, or `interleaved_legacy`.
- Clinical surrogates such as blood pressure estimation and trauma classification are excluded from this repository until paired reference-sensor data (ECG/PPG) is collected under an approved study protocol.
