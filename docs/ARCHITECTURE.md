# System architecture

This document describes the data path, framing contracts, and failure handling in `pulse_barrier_code`.

## End-to-end pipeline

The system separates hardware capture and signal processing in MATLAB from telemetry transport and visualization in Python and the browser.

```mermaid
flowchart LR
    HW["TI IWR1843BOOST<br/>77 GHz 2-TX x 4-RX"] -->|LVDS ADC| DCA["TI DCA1000EVM<br/>UDP 4096 / 4098"]
    DCA -->|Raw UDP| DEC["core_decode_lvds.m<br/>Byte-offset framing"]
    DEC -->|Aligned frames| UNP["core_unpack_frame.m<br/>3 LVDS wire formats"]
    UNP -->|Complex cube| DSP["core_dsp.m<br/>MTI, BR-CMI, CFAR, MVDR"]
    DSP -->|JSON POST| API["core_server.py<br/>FastAPI + Pydantic"]
    SIM["core_sim.py<br/>Synthetic generator"] --> API
    API -->|10 Hz WS| UI["dashboard/<br/>Offline Canvas UI"]
    API -->|Atomic rows| CSV["captures/*.csv"]
```

## Hardware and framing layer

`core_cli.m` opens the XDS110 User UART at 115200 baud and sends the selected chirp configuration from `core_cfg.m`. Upload fails immediately if the radar rejects any mandatory framing command (`flushCfg`, `dfeDataOutputMode`, `channelCfg`, `adcCfg`, `adcbufCfg`, `profileCfg`, `chirpCfg`, `frameCfg`, or `lvdsStreamCfg`).

`core_dca.m` configures the DCA1000EVM FPGA over UDP port 4096, flushes stale receive datagrams before each command, and verifies each `5AA5` / `AAEE` acknowledgment frame against the expected command code.

`core_decode_lvds.m` reassembles incoming UDP payloads on port 4098 using the 4-byte sequence counter and 6-byte byte offset in each 10-byte DCA1000 header:

- Out-of-order or duplicate packets (`byte_offset < expected_offset`) are dropped without shifting frame phase.
- Gaps within two frame lengths are zero-filled and tracked as `[gap_start, gap_end]` byte intervals so every frame touched by a boundary-spanning drop is flagged as `packet_loss`.
- Larger drops reset the stream on a fresh epoch so subsequent clean frames are not tainted.

`core_unpack_frame.m` decodes aligned frames into `[n_adc, n_rx, n_tx, n_loops]` complex arrays across three wire layouts: `non_interleaved_qi` (xWR18xx SDK 3.x default with `SampleSwap=1`), `non_interleaved_iq` (`SampleSwap=0`), and `interleaved_legacy` (2-lane xWR12xx/14xx). All-zero, non-finite, or constant frames are rejected before entering the slow-time buffer.

## Signal processing pipeline

`core_dsp.m` operates on a rolling Range-FFT FIFO `[n_virt, n_half, n_slow]` where `n_virt = 8` (TX1 and TX3 across RX1 to RX4):

1. Static clutter suppression: subtracts the slow-time mean per range bin and virtual antenna to produce `rf_dyn`, while preserving `rf_static` for barrier tracking.
2. Range-Doppler map: applies a Hann window and 64-point Doppler FFT across the newest 64 slow-time frames.
3. Barrier-Referenced Common-Mode Interferometer (BR-CMI): detects the dominant static reflector beyond 0.20 m. When its peak-to-median SNR reaches at least 15 dB, its phase is conjugated out of `rf_dyn` and the beamformed target signal to suppress common-mode radar platform vibration.
4. Detection: runs 1D Cell-Averaging Smallest-Of Constant False Alarm Rate (CASO-CFAR) with 2 guard cells, 6 training cells per side, and an exact regularized incomplete beta threshold for `n_virt`-integrated complex Gaussian power (`Pfa = 1e-4`).
5. Azimuth beamforming: estimates Angle of Arrival (AoA) on the mean-removed dynamic target bin using diagonally loaded Capon Minimum Variance Distortionless Response (MVDR) across `-60` to `+60` deg.
6. Phase extraction: removes I/Q DC offset via a Kasa circle fit when the slow-time phase arc exceeds 20 deg, unwraps phase into millimeter displacement, and subtracts the window mean without linear detrending.
7. Vital sign gating: computes respiration rate (`0.08` to `1.00 Hz`) and bandpass-filtered cardiac micro-velocity (`0.50` to `3.50 Hz`) with respiratory harmonic notching (`+/-0.06 Hz`) and log-parabolic peak interpolation. Values emit `NaN` (serialized as `null`) when observation time is under 4.0 s, RMS velocity exceeds 18.0 mm/s (`MACRO_LIFE_MOVEMENT`), spectral peak-to-median ratio falls below 4.0, or cardiac Signal Quality Index (SQI) is below 45%.

## Telemetry server and browser monitor

`server/core_server.py` validates every frame posted to `/api/frame` with Pydantic (`extra="forbid"`, `allow_inf_nan=False`) and rejects out-of-order `(session_id, epoch, frame_id)` tuples with HTTP 409. A single background coroutine advances `CoreRadarSimulator` at 10 Hz so multiple browser tabs share one clock.

If no valid live packet arrives within 2.0 s while in `LIVE` mode or after a live session latches, `resolve_current_frame()` transitions to `RADAR_OFFLINE` and clears `hr_bpm`, `rr_bpm`, `target_range_m`, and `target_az_deg` to `null`. CSV capture writes run on a single-worker thread executor using Python's `csv.writer` with unique randomized filenames under `captures/`.

The frontend (`dashboard/index.html`, `core.css`, `core.js`) uses zero third-party CDNs or frameworks and complies with strict Content Security Policy headers (`default-src 'self'; script-src 'self'; style-src 'self'; frame-ancestors 'none'`).
