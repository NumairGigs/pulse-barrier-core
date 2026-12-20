# PULSE-BARRIER Core

[![CI](https://github.com/NumairGigs/pulse-barrier-core/actions/workflows/ci.yml/badge.svg)](https://github.com/NumairGigs/pulse-barrier-core/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Non-contact 77 GHz through-barrier cardiopulmonary sensing workbench for the Texas Instruments IWR1843BOOST FMCW radar and DCA1000EVM raw LVDS capture card. The repository separates the main MATLAB radar acquisition and DSP pipeline (`radar_matlab/`), standalone MATLAB simulation and Monte Carlo benchmarks (`matlab_simulation/`), a fail-closed FastAPI telemetry bridge (`telemetry_server/`), and a zero-CDN offline browser monitor (`web_dashboard/`).

## Repository structure

```text
pulse-barrier-core/
├── radar_matlab/         # Main code: IWR1843 CLI, DCA1000 UDP/LVDS unpack, and core_dsp.m
├── matlab_simulation/    # Standalone MATLAB synthetic stream and Monte Carlo DSP benchmark
├── radar_profiles/       # TI IWR1843BOOST mmWave SDK .cfg profiles (50 Hz, 100 Hz, 25 Hz)
├── telemetry_server/     # FastAPI + WebSocket bridge, Pydantic validation, CSV recorder, fallback sim
├── web_dashboard/        # Offline Canvas 2D radar monitor (Lab Dark and Daylight Bench themes)
├── scripts/              # Windows bench launchers (start_radar_pc.bat, start_matlab.bat)
├── tests/                # Automated Python pytest and MATLAB verification suites
└── docs/                 # Signal-processing equations, architecture, observations, and screenshots
```

| Folder | Contents and responsibility |
| :--- | :--- |
| [`radar_matlab/`](radar_matlab/) | Main radar stack: `core_cfg.m`, `core_cli.m` (XDS110 UART), `core_dca.m` (FPGA UDP 4096), `core_decode_lvds.m` (byte-offset reassembly), `core_unpack_frame.m` (3 LVDS wire layouts), `core_capture.m`, `core_dsp.m`, `core_publish.m`, `probe_lvds_layout.m`, and `run_core.m` |
| [`matlab_simulation/`](matlab_simulation/) | Simulation and quantitative evaluation: `run_synthetic_demo.m` (feeds synthetic 77 GHz baseband through `core_dsp.m` to the live web monitor) and `evaluate_dsp.m` (Monte Carlo SNR sweep, clutter rejection, apnea, and macro-motion benchmark) |
| [`radar_profiles/`](radar_profiles/) | Hardware `.cfg` chirp files for 50 Hz through-barrier (`iwr1843_barrier_50Hz.cfg`), 100 Hz cardiac (`iwr1843_cardiac_100Hz.cfg`), and 25 Hz legacy (`iwr1843_barrier_25Hz.cfg`) |
| [`telemetry_server/`](telemetry_server/) | `core_server.py` (FastAPI + 10 Hz WebSocket + 2.0 s fail-closed offline timeout + RFC 4180 CSV capture) and `core_sim.py` (Python fallback generator when MATLAB is not running) |
| [`web_dashboard/`](web_dashboard/) | Offline HTML/CSS/Canvas 2D UI (`index.html`, `core.css`, `core.js`) with Polar/AoA views, auto-scaling Range Profile + Peak Hold, Range-Doppler heatmap, synchronized waveforms, and scope zoom modal |
| [`scripts/`](scripts/) | Windows batch launchers: `start_radar_pc.bat` (server + browser + MATLAB menu) and `start_matlab.bat` |
| [`tests/`](tests/) | `test_core_server.py` (6 pytest tests) and `test_core_matlab.m` (8 MATLAB test groups covering LVDS, UDP packet loss, and DSP) |
| [`docs/`](docs/) | [`SIGNAL_PROCESSING.md`](docs/SIGNAL_PROCESSING.md), [`ARCHITECTURE.md`](docs/ARCHITECTURE.md), [`OBSERVATIONS.md`](docs/OBSERVATIONS.md), and captured Web UI screenshots |

## Signal processing overview

```mermaid
flowchart LR
    A["IWR1843BOOST<br/>77 GHz 2-TX x 4-RX"] -->|LVDS ADC| B["DCA1000EVM<br/>UDP 4096 / 4098"]
    B -->|Raw packets| C["radar_matlab/<br/>LVDS Reassembly + Unpack"]
    C -->|Range-FFT FIFO| D["radar_matlab/core_dsp.m<br/>MTI, BR-CMI, CFAR, MVDR"]
    S["matlab_simulation/<br/>Synthetic Baseband"] --> D
    D -->|HTTP JSON| E["telemetry_server/<br/>FastAPI + Pydantic"]
    E -->|10 Hz WS| G["web_dashboard/<br/>Offline Canvas UI"]
    E --> H["captures/*.csv"]
```

[`radar_matlab/core_dsp.m`](radar_matlab/core_dsp.m) processes an 8-virtual-channel (`TX1`, `TX3` x `RX1..RX4`) rolling Range-FFT cube through six deterministic stages (full derivations in [`docs/SIGNAL_PROCESSING.md`](docs/SIGNAL_PROCESSING.md)):

1. **FMCW range and slow-time MTI:** Maps beat frequency $f_b$ to range $R = \frac{c f_b}{2 S}$ and subtracts the slow-time mean per range bin so static clutter cannot dominate detection or beamforming.
2. **Barrier-Referenced Common-Mode Interferometer (BR-CMI):** Identifies a rigid barrier pilot ($\ge 15\text{ dB}$ static SNR and $\ge +6\text{ dB}$ static-over-dynamic dominance) and conjugates its phase $\tilde{z}[n] = z[n] e^{-j\angle z_{\text{wall}}[n]}$ out of non-adjacent target bins ($|k_b - k_t| > 2$) to cancel radar mount vibration.
3. **Multi-channel CASO-CFAR:** Computes exact 8-channel integrated false-alarm thresholds from the regularized incomplete beta survival function $I_{1/(1+\alpha/K)}(MK, M) = P_{\text{fa}}$ ($P_{\text{fa}} = 10^{-4}$).
4. **Diagonally loaded Capon MVDR:** Estimates azimuth across $-60^\circ$ to $+60^\circ$ via $P_{\text{MVDR}}(\theta) = \left[\mathbf{a}^H(\theta)(\hat{\mathbf{R}} + \delta\mathbf{I})^{-1}\mathbf{a}(\theta)\right]^{-1}$ on mean-removed dynamic snapshots.
5. **Phase-to-displacement transduction:** Removes I/Q DC offset via a Kasa circle fit when arc span exceeds $20^\circ$, converts unwrapped phase to chest displacement $d[n] = \frac{\lambda}{4\pi}\Delta\phi[n]$, and subtracts the window mean without linear detrending.
6. **Gated cardiopulmonary estimation:** Extracts respiration ($0.08\text{ to }1.00\text{ Hz}$) and harmonic-notched cardiac micro-velocity ($0.50\text{ to }3.50\text{ Hz}$) with log-parabolic peak refinement. Outputs `NaN` (`null`) during macro motion ($v_{\text{rms}} > 18\text{ mm/s}$), windows under $4.0\text{ s}$, apnea, or cardiac $\text{SQI} < 45\%$.

## Quantitative MATLAB DSP benchmark

Reproduced via `matlab_simulation/evaluate_dsp(10)` in MATLAB R2026b (`cardiac_100hz`, $N = 10$ Monte Carlo trials per SNR; truth $R = 1.854\text{ m}$, $\theta = +12.0^\circ$, $\text{RR} = 15.0\text{ BrPM}$, $\text{HR} = 75.0\text{ BPM}$, $+30\text{ dB}$ static barrier at $1.05\text{ m}$):

| Target SNR (dB) | Detection rate | Cardiac lock | Range MAE (cm) | AoA MAE (deg) | RR MAE (BrPM) | HR MAE (BPM) | Mean SQI |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| -15 to 0 dB | 0% | 0% | -- | -- | -- | -- | -- |
| 5 dB | 100% | 100% | 0.00 | 0.00 | 0.10 | 0.03 | 100% |
| 10 dB | 100% | 100% | 0.00 | 0.00 | 0.10 | 0.02 | 100% |
| 15 dB | 100% | 100% | 0.00 | 0.00 | 0.10 | 0.01 | 100% |

Edge-case and clutter checks (`high_res_50hz`, $N = 10$ trials each):
- **Same-bin $+24\text{ dB}$ static clutter** ($-35^\circ$ reflector vs $+20^\circ$ breathing target): AoA MAE = `0.00 deg`.
- **Empty room noise:** `0%` false detection rate.
- **Stationary apnea target:** `0%` false RR lock and `0%` false HR lock.
- **Macro body motion ($>18\text{ mm/s}$):** `100%` `MACRO_LIFE_MOVEMENT` classification and `0%` false vital emission.

## Web interface screenshots and observations

<table>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/01_matlab_dsp_live.png" alt="Live MATLAB core_dsp.m stream rendered in Lab Dark workstation" />
      <br />
      <strong>1. Live MATLAB DSP stream (<code>MATLAB SIM</code>)</strong>: Driven directly by <code>matlab_simulation/run_synthetic_demo.m</code> and <code>radar_matlab/core_dsp.m</code> (75.0 BPM, 14.9 BrPM, 100% SQI, Capon MVDR needle lobe at 1.85 m @ +12.0 deg, auto-scaled Range-FFT profile behind the 1.07 m barrier).
    </td>
    <td width="50%">
      <img src="docs/screenshots/02_light_waveforms.png" alt="Daylight Bench light theme with Range Profile, Range-Doppler, and synchronized waveforms" />
      <br />
      <strong>2. Daylight Bench theme and waveforms</strong>: High-contrast light theme (<code>L</code>) with calibrated Range-Doppler colorbar and synchronized time cursor across Chest Phase Displacement (mm) and Cardiac Proxy rSCG (0.50-3.50 Hz).
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/03_aoa_peak_hold.png" alt="Capon MVDR Azimuth AoA Spectrum and Range Profile Peak Hold" />
      <br />
      <strong>3. Capon AoA spectrum and Peak Hold</strong>: 1D azimuth spectrum view (-60 to +60 deg) paired with dashed amber Peak Hold envelope (<code>H</code>) and <code>Clear Peak</code> reset on the Range Profile.
    </td>
    <td width="50%">
      <img src="docs/screenshots/04_offline_bringup.png" alt="Fail-closed RADAR OFFLINE screen after live stream timeout" />
      <br />
      <strong>4. Fail-closed <code>RADAR OFFLINE</code> timeout</strong>: When incoming MATLAB packets stop for more than 2.0 s, stale vitals clear to <code>--</code>, all scopes clear, and DCA1000EVM bring-up steps appear.
    </td>
  </tr>
</table>

Additional engineering observations (including the BR-CMI free-space self-cancellation fix, Range Profile FFT auto-scaling fix, and linear-detrend RR bias measurement) are documented in [`docs/OBSERVATIONS.md`](docs/OBSERVATIONS.md).

## Radar profiles

All profiles in [`radar_profiles/`](radar_profiles/) use 2-TX (`TX1` + `TX3`) by 4-RX TDM-MIMO at 77 GHz with 256 ADC samples per chirp.

| Profile | Config file | Slope | ADC rate | Sampled BW | Range res. | Loops | Frame rate | Frame size | Raw rate |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `high_res_50hz` | `radar_profiles/iwr1843_barrier_50Hz.cfg` | 60 MHz/us | 10 MSPS | 1.536 GHz | 9.76 cm | 4 | 50 Hz | 32,768 B | 13.1 Mbps |
| `cardiac_100hz` | `radar_profiles/iwr1843_cardiac_100Hz.cfg` | 60 MHz/us | 10 MSPS | 1.536 GHz | 9.76 cm | 4 | 100 Hz | 32,768 B | 26.2 Mbps |
| `legacy_25hz` | `radar_profiles/iwr1843_barrier_25Hz.cfg` | 20 MHz/us | 5 MSPS | 1.024 GHz | 14.64 cm | 16 | 25 Hz | 131,072 B | 26.2 Mbps |

## Quick start

### 1. Run tests and start the telemetry server (Python 3.10+)

```bash
pip install -r requirements-dev.txt
python -m pytest tests/test_core_server.py -v
cd telemetry_server && python core_server.py
```

Open `http://127.0.0.1:8000`. On Windows, you can also run `scripts\start_radar_pc.bat`.

### 2. Run the MATLAB verification suite and Monte Carlo benchmark

```matlab
cd tests
test_core_matlab

cd ../matlab_simulation
evaluate_dsp(10)
```

To stream real MATLAB `core_dsp.m` output into the running browser monitor (`MATLAB SIM` mode):

```matlab
cd matlab_simulation
run_synthetic_demo('high_res_50hz')
```

### 3. Live TI IWR1843BOOST + DCA1000EVM hardware capture

1. Supply 5 V / 2.5 A DC power to the DCA1000EVM barrel jack and set all `SW2` switches UP (software configuration mode).
2. Set the host Ethernet adapter to static IP `192.168.33.30`, mask `255.255.255.0`, and blank gateway.
3. Connect the IWR1843BOOST USB port (`radar_matlab/core_cli.m` auto-detects the XDS110 User UART COM port).
4. Start the telemetry server and run live acquisition:

```matlab
cd radar_matlab
run_core(1, 'high_res_50hz', 'non_interleaved_qi')
```

After the first raw capture saves to `captures/live_*.bin`, confirm the active firmware LVDS wire format against a static wall or corner reflector:

```matlab
cd radar_matlab
probe_lvds_layout('../captures/live_high_res_50hz_YYYYMMDD_HHMMSS.bin', 'high_res_50hz')
```

## Scope and limitations

- Quantitative vital-sign errors above are verified on synthetic 77 GHz complex baseband models in MATLAB R2026b; paired live bench validation on physical IWR1843BOOST + DCA1000EVM hardware is the next experimental phase.
- Respiration (`rr_bpm`) and heart rate (`hr_bpm`) return `null` (`--` in the UI) during apnea, macro body motion ($v_{\text{rms}} > 18.0\text{ mm/s}$), windows shorter than $4.0\text{ s}$, or cardiac $\text{SQI} < 45\%$.
- Clinical surrogates (blood pressure estimation, trauma classification) are excluded until calibrated against paired reference instruments (ECG/PPG) under an approved study protocol.

## Citation and license

Citation metadata is provided in [`CITATION.cff`](CITATION.cff). Released under the [MIT License](LICENSE).
