# Signal processing formulation

This document specifies the mathematical pipeline implemented in [radar_matlab/core_dsp.m](../radar_matlab/core_dsp.m) for a 77 GHz 2-TX by 4-RX TDM-MIMO FMCW radar (TI IWR1843BOOST).

## 1. FMCW range mapping and virtual array

Each chirp sweeps carrier frequency $f_c = 77\text{ GHz}$ ($\lambda = c / f_c \approx 3.893\text{ mm}$) at slope $S$ and is sampled at fast-time rate $f_{s,\text{fast}}$ for $N_{\text{adc}} = 256$ complex samples. After per-chirp DC subtraction, Hann windowing, and an $N_{\text{fft}} = 512$ Range FFT, bin $k$ maps to one-way range:

$$
R_k = k \cdot \frac{c \, f_{s,\text{fast}}}{2 \, S \, N_{\text{fft}}}, \qquad \Delta R = \frac{c}{2 \, S \, T_{\text{adc}}}
$$

Chirp loops are coherently averaged per frame across TX1 and TX3 into an 8-element uniform linear virtual array ($M = N_{\text{tx}} N_{\text{rx}} = 8$ with half-wavelength spacing $d = \lambda / 2$), stored in a rolling slow-time FIFO $X \in \mathbb{C}^{M \times N_{\text{half}} \times N_{\text{slow}}}$ sampled at frame rate $f_{s,\text{slow}}$.

## 2. Static clutter suppression and micro-Doppler

For each virtual channel $m$ and range bin $k$, slow-time mean subtraction isolates moving scatterers while preserving the static wall profile:

$$
X_{\text{static}}[m, k] = \frac{1}{N_{\text{slow}}} \sum_{n=1}^{N_{\text{slow}}} X[m, k, n], \qquad X_{\text{dyn}}[m, k, n] = X[m, k, n] - X_{\text{static}}[m, k]
$$

The Range-Doppler map applies a Hann window and a 64-point Doppler FFT across the newest 64 frames of $X_{\text{dyn}}$, yielding an unambiguous micro-Doppler span:

$$
v_{\max} = \pm \frac{\lambda \, f_{s,\text{slow}}}{4}
$$

At $f_{s,\text{slow}} = 50\text{ Hz}$, $v_{\max} = \pm 48.67\text{ mm/s}$. At $100\text{ Hz}$, $v_{\max} = \pm 97.34\text{ mm/s}$.

## 3. Barrier-referenced common-mode interferometer (BR-CMI)

Radar mount vibration induces an identical phase shift across all range bins. To cancel common-mode platform phase without attenuating target motion, the pipeline identifies the strongest static peak $k_b$ beyond $0.20\text{ m}$ and activates BR-CMI only when both conditions hold:

1. Barrier peak-to-median static SNR is at least $15\text{ dB}$.
2. Static power dominates dynamic power at $k_b$ by at least $+6\text{ dB}$ ($P_{\text{static}}[k_b] \ge 4 \, P_{\text{dyn}}[k_b]$), preventing a moving human in free space from being selected as a rigid barrier pilot.

When active and separated from the detected target bin by $|k_b - k_t| > 2$, the barrier pilot phase $\phi_b[n] = \angle X[1, k_b, n]$ is conjugated out of both $X_{\text{dyn}}$ and the beamformed target signal:

$$
\tilde{z}[n] = z[n] \cdot e^{-j \phi_b[n]}
$$

## 4. Multi-channel CASO-CFAR detection

Target detection runs 1D Cell-Averaging Smallest-Of Constant False Alarm Rate (CASO-CFAR) on the channel-averaged dynamic range power profile with $G = 2$ guard cells, $K = 6$ training cells per side, and target false-alarm probability $P_{\text{fa}} = 10^{-4}$.

Because dynamic power is averaged across $M = 8$ virtual channels, the threshold multiplier $\alpha$ is solved exactly from the regularized incomplete beta survival function rather than a single-channel exponential approximation:

$$
I_x(M K, M) = P_{\text{fa}}, \qquad x = \frac{1}{1 + \alpha / K}
$$

## 5. Capon MVDR azimuth beamforming

At the detected target range bin $k_t$, the spatial covariance matrix is estimated from slow-time mean-removed snapshots $\mathbf{Y} = X_{\text{dyn}}[:, k_t, :] \in \mathbb{C}^{M \times N_{\text{slow}}}$ with $2\%$ trace diagonal loading:

$$
\hat{\mathbf{R}} = \frac{1}{N_{\text{slow}}} \mathbf{Y}\mathbf{Y}^H, \qquad \tilde{\mathbf{R}} = \hat{\mathbf{R}} + \delta \mathbf{I}, \qquad \delta = \max\!\left(10^{-6}, \; 0.02 \frac{\operatorname{tr}(\hat{\mathbf{R}})}{M}\right)
$$

Across $\theta \in [-60^\circ, +60^\circ]$ with ULA steering vector $a_m(\theta) = \exp\!\left(-j \pi (m - 1) \sin \theta\right)$, the Capon Minimum Variance Distortionless Response (MVDR) spectrum and steering weights are:

$$
P_{\text{MVDR}}(\theta) = \frac{1}{\mathbf{a}^H(\theta) \tilde{\mathbf{R}}^{-1} \mathbf{a}(\theta)}, \qquad \mathbf{w}_{\text{opt}} = \frac{\tilde{\mathbf{R}}^{-1} \mathbf{a}(\hat{\theta})}{\mathbf{a}^H(\hat{\theta}) \tilde{\mathbf{R}}^{-1} \mathbf{a}(\hat{\theta})}
$$

## 6. Phase extraction and vital-sign estimation

The beamformed slow-time series $z[n] = \mathbf{w}_{\text{opt}}^H X[:, k_t, n]$ undergoes an algebraic Kasa circle fit for I/Q DC offset removal only when the unwrapped phase arc exceeds $20^\circ$ (avoiding unstable circle fits on short micro-motion arcs). Unwrapped phase converts to chest wall displacement in millimeters:

$$
d[n] = \frac{\lambda \cdot 10^3}{4\pi} \, \operatorname{unwrap}\!\left(\angle z_{\text{corr}}[n]\right) - \bar{d}
$$

Only the window mean $\bar{d}$ is subtracted; linear detrending is avoided because it tilts 2-cycle respiratory sinusoids on an 8 s window and biases respiration estimates low.

Cardiopulmonary estimation applies four explicit gates:

1. **Macro motion gate:** RMS velocity $v_{\text{rms}} > 18.0\text{ mm/s}$ transitions directly to `MACRO_LIFE_MOVEMENT` and emits `NaN` for both `rr_bpm` and `hr_bpm`.
2. **Minimum window duration:** Vital rates require at least $4.0\text{ s}$ of slow-time history.
3. **Respiration estimation ($0.08\text{ to }1.00\text{ Hz}$):** Requires peak-to-median power ratio $> 4.0$ on the Hann-windowed displacement spectrum, refined by 3-point log-parabolic interpolation. Detected respiratory harmonics ($k f_r$, up to $4 f_r$) are notched ($\pm 0.06\text{ Hz}$) from the cardiac spectrum.
4. **Cardiac estimation ($0.50\text{ to }3.50\text{ Hz}$):** Computed from the FFT-bandpass-filtered micro-velocity signal (radar seismocardiogram proxy, `rSCG`). Signal Quality Index (SQI) maps the cardiac peak-to-median ratio $\rho$ via:

$$
\text{SQI} = 100 \left(1 - \exp\!\left(-\frac{\max(0, \, \rho - 1.5)}{5.0}\right)\right)
$$

`MICRO_CARDIAC_LOCK` and `hr_bpm` are emitted only when $\rho \ge 4.0$ and $\text{SQI} \ge 45\%$.
