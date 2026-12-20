# PULSE-BARRIER Core

Non-contact 77 GHz through-barrier cardiopulmonary sensing workbench for the Texas Instruments IWR1843BOOST radar evaluation module and DCA1000EVM raw ADC capture card. The repository contains the complete MATLAB acquisition and signal processing chain, a FastAPI and WebSocket telemetry server, an offline browser monitor, and automated test suites for both Python and MATLAB.

## System overview

```mermaid
flowchart LR
    A["IWR1843BOOST<br/>77 GHz 2-TX x 4-RX"] -->|LVDS ADC| B["DCA1000EVM<br/>UDP 4096 / 4098"]
    B -->|Raw packets| C["MATLAB Capture<br/>core_decode_lvds + core_unpack_frame"]
    C -->|Complex cube| D["MATLAB DSP<br/>MTI, BR-CMI, CASO-CFAR, Capon MVDR"]
    D -->|HTTP JSON| E["FastAPI Server<br/>core_server.py"]
    F["Built-in Simulator<br/>core_sim.py"] --> E
    E -->|WebSocket 10 Hz| G["Web Dashboard<br/>Offline Canvas UI"]
    E --> H["CSV Captures<br/>captures/*.csv"]
```

For framing invariants, signal processing math, and server contracts, see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). For measured test outputs and engineering notes, see [docs/OBSERVATIONS.md](docs/OBSERVATIONS.md).

## Web interface screenshots and observations

All screenshots below were captured from the live local server (`core_server.py`) at `1280x800` with zero external CDN dependencies and strict Content Security Policy headers.

### 1. Lab Dark workstation overview

![Lab Dark workstation overview showing Spatial Detection Sector, Cardiopulmonary Lock, Range Profile, and Range-Doppler Map](docs/screenshots/01_dark_overview.png)

Observations:
- The single-row command bar (`56.7 px` height at `1280x800`) keeps the polar sector, vital readouts, range profile, and Range-Doppler map visible above the fold.
- The `0-3.0 m, +/-60 deg` polar scope overlays the dashed static barrier arc (`1.05 m`), the Capon angular energy lobe, and the locked target reticle (`1.85 m @ +10.6 deg`).
- The right-hand Cardiopulmonary Lock panel pairs tabular Heart Rate (`BPM`) and Respiration (`BrPM`) readouts with a Signal Quality Index (SQI) meter and a visible `45%` cardiac lock gate marker.

### 2. Daylight Bench theme and synchronized slow-time waveforms

![Daylight Bench light theme showing Range Profile, Range-Doppler Map, Chest Phase Displacement, and Cardiac Proxy rSCG waveforms](docs/screenshots/02_light_waveforms.png)

Observations:
- The Daylight Bench theme (`L` shortcut or top-bar toggle) switches both CSS surfaces and canvas colormaps to high-contrast light palettes for bright lab environments.
- Hovering or tapping either the Chest Phase Displacement (`mm`) scope or the bandpass-filtered Cardiac Proxy (`rSCG`, `0.50-3.50 Hz`) scope locks a synchronized time cursor across both traces.
- The Range-Doppler map includes a calibrated `dB` colorbar across the newest 64 slow-time frames (`+/-48.7 mm/s` unambiguous micro-Doppler span at 50 Hz frame rate).

### 3. Capon MVDR AoA spectrum and Peak Hold envelope

![Azimuth AoA Spectrum view with active Peak Hold envelope on Range Profile](docs/screenshots/03_aoa_peak_hold.png)

Observations:
- Toggling `AoA Spectrum` switches the hero scope from the 2D polar sector to the 1D Capon MVDR angular spectrum (`-60` to `+60` deg) with a dashed peak-azimuth marker.
- Enabling `Peak Hold` (`H` shortcut) retains the maximum dynamic Moving Target Indication (MTI) range envelope as a dashed amber trace alongside a `Clear Peak` reset button.

### 4. Fail-closed offline state and hardware bring-up guidance

![RADAR OFFLINE state clearing stale vitals and displaying DCA1000EVM bring-up instructions](docs/screenshots/04_offline_bringup.png)

Observations:
- When `Live Only` mode is active without incoming MATLAB packets (or when a live stream times out for more than `2.0 s`), the server switches to `RADAR_OFFLINE` and replaces `HR`, `RR`, and `SQI` with `--` so stale vitals are never held on screen.
- The offline panel lists the three DCA1000EVM bring-up checks (5 V power and SW2 position, static Ethernet IP `192.168.33.30`, and MATLAB launch command) plus a direct button to switch back to the built-in simulator.

## Repository structure

| Path | Role |
| :--- | :--- |
| `config/` | TI IWR1843 `.cfg` profiles (`50 Hz` through-barrier, `100 Hz` cardiac, `25 Hz` legacy) |
| `matlab/core_cfg.m` | Single configuration generator matching RF parameters and CLI commands per profile |
| `matlab/core_cli.m` | Serial CLI uploader with XDS110 User UART auto-detection and strict ACK checking |
| `matlab/core_dca.m` | DCA1000EVM FPGA UDP command controller (port 4096) with pre-flush and ACK verification |
| `matlab/core_decode_lvds.m` | Byte-offset UDP packet reassembler with boundary-accurate loss tracking and epoch resync |
| `matlab/core_unpack_frame.m` | Raw ADC unpacker supporting `non_interleaved_qi`, `non_interleaved_iq`, and `interleaved_legacy` |
| `matlab/core_capture.m` | Dual-backend (`udpport` / `dsp.UDPReceiver`) capture controller with raw `.bin` recording |
| `matlab/core_dsp.m` | Pure-MATLAB DSP chain (MTI, BR-CMI, CASO-CFAR, Capon MVDR, Kasa DC fit, vital gating) |
| `matlab/core_publish.m` | Validated HTTP JSON publisher to `/api/frame` with 1 s failure backoff |
| `matlab/probe_lvds_layout.m` | Diagnostic utility that scores all three LVDS layouts on a captured `.bin` file |
| `matlab/run_core.m` | Entry point for live hardware, synthetic benchmark, offline replay, probe, and self-tests |
| `server/core_server.py` | FastAPI + WebSocket server, strict Pydantic schema validation, offline timeout, CSV recorder |
| `server/core_sim.py` | Synthetic 77 GHz simulator supporting `BREATHING_SUBJECT`, `EMPTY_ROOM`, and `MACRO_MOTION` |
| `dashboard/` | Offline HTML, CSS, and Canvas 2D monitor (`index.html`, `core.css`, `core.js`) |
| `tests/` | Python pytest suite (`test_core_server.py`) and MATLAB verification suite (`test_core_matlab.m`) |
| `docs/` | Architecture specification, engineering observations, and verified Web UI screenshots |
| `START_RADAR_PC.bat` | Windows launcher for Python environment check, server startup, browser open, and MATLAB launch |
| `START_MATLAB_ONLY.bat` | Standalone MATLAB launcher accepting `(mode, profile, lvds_layout)` arguments |

## Radar profiles

All profiles use 2-TX (TX1 and TX3) by 4-RX TDM-MIMO (8 virtual azimuth channels) at 77 GHz with 256 ADC samples per chirp.

| Profile | Config file | Slope | ADC rate | Sampled BW | Range res. | Loops | Frame rate | Frame size | Raw rate |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `high_res_50hz` | `config/iwr1843_barrier_50Hz.cfg` | 60 MHz/us | 10 MSPS | 1.536 GHz | 9.76 cm | 4 | 50 Hz | 32,768 B | 13.1 Mbps |
| `cardiac_100hz` | `config/iwr1843_cardiac_100Hz.cfg` | 60 MHz/us | 10 MSPS | 1.536 GHz | 9.76 cm | 4 | 100 Hz | 32,768 B | 26.2 Mbps |
| `legacy_25hz` | `config/iwr1843_barrier_25Hz.cfg` | 20 MHz/us | 5 MSPS | 1.024 GHz | 14.64 cm | 16 | 25 Hz | 131,072 B | 26.2 Mbps |

## Quick start

### Option A: Browser monitor and simulator (Python 3.10+)

Install Python dependencies and start the server:

```powershell
pip install -r requirements.txt
cd server
python core_server.py
```

Open `http://127.0.0.1:8000` in a browser. On Windows, you can also double-click `START_RADAR_PC.bat` and select mode `[5]`.

### Option B: MATLAB synthetic pipeline into the live monitor

With `core_server.py` running on port 8000, run the MATLAB synthetic through-barrier benchmark:

```matlab
cd matlab
run_core(2, 'high_res_50hz')
```

### Option C: Live TI IWR1843BOOST + DCA1000EVM capture

1. Supply 5 V / 2.5 A DC power to the DCA1000EVM barrel jack.
2. Set all DCA1000EVM `SW2` switches to the UP position (software configuration mode).
3. Configure the host Ethernet adapter to static IP `192.168.33.30`, subnet mask `255.255.255.0`, and blank gateway.
4. Connect the IWR1843BOOST over USB. `core_cli.m` auto-detects the `XDS110 Class Application/User UART` COM port and prompts if multiple ports are present.
5. Start the server and run live capture (`mode = 1`):

```matlab
cd matlab
run_core(1, 'high_res_50hz', 'non_interleaved_qi')
```

After your first capture saves to `captures/live_*.bin`, verify the active firmware wire format against a flat wall or corner reflector at a known range:

```matlab
cd matlab
probe_lvds_layout('../captures/live_high_res_50hz_YYYYMMDD_HHMMSS.bin', 'high_res_50hz')
```

## Verification and tests

Run the Python backend and WebSocket suite:

```powershell
python -m pytest tests/test_core_server.py -v
```

Run the MATLAB LVDS, packet reassembly, and DSP test suite (no hardware required):

```matlab
cd tests
test_core_matlab
```

Measured verification results:
- `pytest tests/test_core_server.py`: 6/6 passed (`0.71 s`), covering HTTP security headers, strict schema rejection (`extra="forbid"`, `NaN`/`Inf`), out-of-order HTTP 409 handling, 2.0 s offline vital suppression, mode isolation, and RFC 4180 CSV escaping.
- `tests/test_core_matlab.m` (MATLAB R2026b): 8/8 passed, verifying all three LVDS wire formats, boundary-spanning packet-loss tainting, `uint32` wraparound, apnea `NaN` honesty, Capon clutter suppression (`+20 deg` target recovered under `+24 dB` static clutter at `-35 deg`), 15 dB BR-CMI pilot gating, and synthetic lock (`15.1 BrPM` vs `15.0 BrPM` truth; `75.0 BPM` vs `75.0 BPM` truth; `100%` SQI).
- Browser verification: 0 console errors and 0 CSP violations across `1280x800`, `900x700`, and `390x844` viewports, with 0 horizontal overflow and 44 px minimum touch targets on mobile.

## Scope and limitations

- Quantitative vital-sign results above were verified in MATLAB R2026b and Python synthetic benchmarks; paired physical bench measurements on live IWR1843BOOST + DCA1000EVM hardware remain the next experimental stage.
- Respiration (`rr_bpm`) and heart rate (`hr_bpm`) return `null` (`--` in the UI) during apnea, macro body motion (`v_rms > 18.0 mm/s`), observation windows shorter than `4.0 s`, or cardiac SQI below `45%`.
- Blood pressure estimation and clinical diagnostic labels are excluded until calibrated against paired reference instruments (ECG/PPG) under an approved study protocol.

## License

Released under the [MIT License](LICENSE).
