function out = core_dsp(rf_cube, cfg, lock_range_m)
% 77 GHz 2TXx4RX vital-sign DSP pipeline on Range-FFT FIFO [n_virt, n_half, n_slow].

    if nargin < 3 || isempty(lock_range_m) || ~isfinite(lock_range_m)
        lock_range_m = NaN;
    end

    [n_virt, n_half, n_slow] = size(rf_cube);
    r_axis = (0 : n_half - 1) * ((cfg.c * cfg.fs_fast) / (2.0 * cfg.slope * cfg.n_fft));
    valid_mask = (r_axis >= cfg.range_gate_min) & (r_axis <= cfg.range_gate_max);
    valid_idx = find(valid_mask);
    if isempty(valid_idx)
        valid_idx = 2:n_half;
    end
    r_valid = r_axis(valid_idx);

    % Remove slow-time mean per range bin to suppress static clutter before AoA and CFAR.
    rf_d = double(rf_cube);
    rf_static = mean(rf_d, 3);
    rf_dyn = rf_d - rf_static;

    static_pwr = mean(abs(rf_static).^2, 1);
    dyn_pwr = squeeze(mean(mean(abs(rf_dyn).^2, 3), 1)).';
    noise_floor = max(median(dyn_pwr(valid_idx)), 1e-12);

    range_static_db = 10.0 * log10(max(static_pwr(valid_idx), 1e-12));
    range_dyn_db = 10.0 * log10(max(dyn_pwr(valid_idx), 1e-12));

    % Compute Range-Doppler map from the newest 64 frames.
    n_rd = min(64, n_slow);
    rd_slice = rf_dyn(:, valid_idx, end - n_rd + 1 : end);
    w_d = hann_vec(n_rd);
    rd_win = bsxfun(@times, rd_slice, reshape(w_d, [1, 1, n_rd]));
    rd_fft = fftshift(fft(rd_win, 64, 3), 3);
    rd_pwr = squeeze(mean(abs(rd_fft).^2, 1));
    rd_db = 10.0 * log10(max(rd_pwr.', 1e-12));
    doppler_max_mms = (cfg.lambda * cfg.fs_slow / 4.0) * 1e3;

    % Barrier-referenced common-mode phase subtraction (15 dB pilot SNR and +6 dB static dominance).
    barrier_detected = false;
    barrier_range_m = NaN;
    barrier_bin = NaN;
    static_valid = static_pwr(valid_idx);
    static_med = max(median(static_valid), 1e-12);
    [b_pk, b_loc] = max(static_valid);
    b_snr_db = 10.0 * log10(b_pk / static_med);
    b_dyn = max(dyn_pwr(valid_idx(b_loc)), 1e-12);
    brcmi_active = false;
    if b_snr_db >= cfg.brcmi_min_snr_db && r_valid(b_loc) >= 0.20 && (b_pk >= 4.0 * b_dyn)
        barrier_detected = true;
        barrier_range_m = r_valid(b_loc);
        barrier_bin = valid_idx(b_loc);
        b_phase = angle(rf_d(1, barrier_bin, :));
        ref_rot = exp(-1j * b_phase);
        rf_dyn = bsxfun(@times, rf_dyn, ref_rot);
        brcmi_active = true;
    end

    dyn_valid = dyn_pwr(valid_idx);
    [det_locs, snr_vec] = caso_cfar_1d(dyn_valid, 2, 6, cfg.cfar_pfa, n_virt);

    [r_out, p_dyn_out, p_stat_out, rd_out] = downsample_scopes(r_valid, range_dyn_db, range_static_db, rd_db, 101, 24, 40);

    out = struct();
    out.state = 'NO_LIFE';
    out.detected = false;
    out.target_range_m = NaN;
    out.target_az_deg = NaN;
    out.snr_db = 0.0;
    out.rr_bpm = NaN;
    out.hr_bpm = NaN;
    out.sqi_pct = 0.0;
    out.vel_rms_mms = 0.0;
    out.brcmi_active = brcmi_active;
    out.barrier_detected = barrier_detected;
    out.barrier_range_m = barrier_range_m;
    out.barrier_snr_db = b_snr_db;
    out.range_axis_m = r_out;
    out.range_dyn_db = p_dyn_out;
    out.range_static_db = p_stat_out;
    out.range_doppler_db = rd_out;
    out.doppler_max_mms = doppler_max_mms;
    out.aoa_grid_deg = linspace(-60, 60, 61);
    out.aoa_spectrum_db = zeros(1, 61);
    out.phase_disp_mm = zeros(1, min(n_slow, 200));
    out.rscg_wave = zeros(1, min(n_slow, 200));
    out.time_axis_s = (0 : min(n_slow, 200) - 1) / cfg.fs_slow;
    out.resp_harmonics_hz = [];

    if isfinite(lock_range_m)
        [~, loc] = min(abs(r_valid - lock_range_m));
        tgt_bin = valid_idx(loc);
        tgt_range = r_valid(loc);
        tgt_snr_db = 10.0 * log10(max(dyn_valid(loc), 1e-12) / noise_floor);
        has_cand = true;
    elseif ~isempty(det_locs)
        [~, best_i] = max(snr_vec);
        loc = det_locs(best_i);
        tgt_bin = valid_idx(loc);
        tgt_range = r_valid(loc);
        tgt_snr_db = snr_vec(best_i);
        has_cand = true;
    else
        has_cand = false;
    end

    if ~has_cand
        return;
    end

    tva = squeeze(rf_dyn(:, tgt_bin, :));
    if size(tva, 1) ~= n_virt
        tva = tva.';
    end
    [az_deg, aoa_db, steer_w] = capon_mvdr_ula(tva, out.aoa_grid_deg, cfg.steering_sign);
    out.aoa_spectrum_db = aoa_db;
    out.target_range_m = tgt_range;
    out.target_az_deg = az_deg;
    out.snr_db = tgt_snr_db;

    z_raw = steer_w' * squeeze(rf_d(:, tgt_bin, :));
    if brcmi_active && abs(barrier_bin - tgt_bin) > 2
        b_phase = angle(rf_d(1, barrier_bin, :));
        z_raw = z_raw .* exp(-1j * b_phase(:).');
    end
    z_raw = z_raw(:);

    z_corr = safe_dc_remove(z_raw);
    disp_mm = unwrap(angle(z_corr)) * ((cfg.lambda * 1e3) / (4.0 * pi));
    % Subtract mean only; linear detrend tilts 2-cycle respiratory windows and biases RR low.
    disp_mm = disp_mm - mean(disp_mm);

    vel_mms = [0.0; diff(disp_mm)] * cfg.fs_slow;
    vel_rms = sqrt(mean(vel_mms.^2));
    out.vel_rms_mms = vel_rms;

    n_disp = min(numel(disp_mm), 200);
    out.phase_disp_mm = disp_mm(end - n_disp + 1 : end).';
    out.time_axis_s = (0 : n_disp - 1) / cfg.fs_slow;

    win_dur_s = n_slow / cfg.fs_slow;
    if vel_rms > 18.0
        out.detected = true;
        out.state = 'MACRO_LIFE_MOVEMENT';
        return;
    end

    if tgt_snr_db < 6.0 && std(disp_mm) < 0.03
        return;
    end

    out.detected = true;
    out.state = 'LOW_SQI_SEARCHING';

    n_fft_s = max(1024, 2^nextpow2(n_slow * 4));
    f_ax = (0 : n_fft_s / 2) * (cfg.fs_slow / n_fft_s);
    w_s = hann_vec(n_slow);
    D_spec = abs(fft((disp_mm - mean(disp_mm)) .* w_s, n_fft_s)).^2;
    D_half = D_spec(1 : n_fft_s / 2 + 1);

    resp_mask = (f_ax >= cfg.resp_hz(1)) & (f_ax <= cfg.resp_hz(2));
    f_resp_hz = NaN;
    resp_harmonics = [];
    if win_dur_s >= 4.0 && any(resp_mask)
        r_band = D_half(resp_mask);
        f_r = f_ax(resp_mask);
        r_med = max(median(r_band), 1e-12);
        [r_pk, r_i] = max(r_band);
        if (r_pk / r_med) > 4.0
            f_resp_hz = refine_peak_freq(f_r, r_band, r_i);
            out.rr_bpm = f_resp_hz * 60.0;
            if f_resp_hz >= cfg.overlap_hz(1)
                resp_harmonics = [1.0, 2.0, 3.0, 4.0] * f_resp_hz;
            else
                resp_harmonics = [2.0, 3.0, 4.0] * f_resp_hz;
            end
            resp_harmonics = resp_harmonics(resp_harmonics <= cfg.hr_hz(2) + 0.2);
        end
    end
    out.resp_harmonics_hz = resp_harmonics;

    rscg = fft_bandpass(vel_mms, cfg.fs_slow, cfg.hr_hz(1), min(12.0, 0.45 * cfg.fs_slow));
    out.rscg_wave = rscg(end - n_disp + 1 : end).';

    if win_dur_s < 4.0
        return;
    end

    C_spec = abs(fft((rscg - mean(rscg)) .* w_s, n_fft_s)).^2;
    C_half = C_spec(1 : n_fft_s / 2 + 1);

    if ~isempty(resp_harmonics)
        for hi = 1:numel(resp_harmonics)
            fh = resp_harmonics(hi);
            notch = abs(f_ax - fh) <= 0.06;
            C_half(notch) = 0.0;
        end
    end

    hr_mask = (f_ax >= cfg.hr_hz(1)) & (f_ax <= cfg.hr_hz(2));
    c_band = C_half(hr_mask);
    f_h = f_ax(hr_mask);
    c_pos = c_band(c_band > 0);
    if isempty(c_pos)
        return;
    end
    c_med = max(median(c_pos), 1e-12);
    [c_pk, c_i] = max(c_band);
    spec_ratio = c_pk / c_med;
    sqi_pct = max(0.0, min(100.0, 100.0 * (1.0 - exp(-max(0.0, spec_ratio - 1.5) / 5.0))));
    out.sqi_pct = sqi_pct;

    if spec_ratio >= 4.0 && sqi_pct >= 45.0
        out.hr_bpm = refine_peak_freq(f_h, c_band, c_i) * 60.0;
        out.state = 'MICRO_CARDIAC_LOCK';
    end
end

function w = hann_vec(n)
    if n <= 1
        w = 1.0;
    else
        w = 0.5 * (1.0 - cos(2.0 * pi * (0:n-1).' / (n - 1)));
    end
end

function f_pk = refine_peak_freq(f_vec, p_vec, idx)
    f_pk = f_vec(idx);
    if idx <= 1 || idx >= numel(p_vec)
        return;
    end
    y1 = log(max(p_vec(idx - 1), 1e-12));
    y2 = log(max(p_vec(idx), 1e-12));
    y3 = log(max(p_vec(idx + 1), 1e-12));
    denom = y1 - 2.0 * y2 + y3;
    if abs(denom) < 1e-12
        return;
    end
    delta = max(-0.5, min(0.5, 0.5 * (y1 - y3) / denom));
    df = f_vec(2) - f_vec(1);
    f_pk = f_vec(idx) + delta * df;
end

function z_out = safe_dc_remove(z)
    z = z(:);
    ang = unwrap(angle(z));
    arc_rad = max(ang) - min(ang);
    if arc_rad < (20.0 * pi / 180.0)
        z_out = z;
        return;
    end
    % Kasa circle fit for I/Q DC offset removal.
    x = real(z);
    y = imag(z);
    A = [2 * x, 2 * y, ones(size(x))];
    b = x.^2 + y.^2;
    if rank(A) < 3
        z_out = z;
        return;
    end
    sol = A \ b;
    cx = sol(1);
    cy = sol(2);
    rad_sq = sol(3) + cx^2 + cy^2;
    if ~isfinite(cx) || ~isfinite(cy) || rad_sq <= 0
        z_out = z;
        return;
    end
    r_est = sqrt(rad_sq);
    dists = hypot(x - cx, y - cy);
    if std(dists) / max(r_est, eps) > 0.45
        z_out = z;
        return;
    end
    z_out = z - complex(cx, cy);
end

function y = fft_bandpass(x, fs, f_lo, f_hi)
    x = x(:);
    n = numel(x);
    if n < 8
        y = zeros(size(x));
        return;
    end
    X = fft(x - mean(x));
    f = (0:n-1).' * (fs / n);
    f_fold = min(f, fs - f);
    mask = double(f_fold >= f_lo & f_fold <= f_hi);
    % Cosine taper across 0.08 Hz transition edges reduces ringing.
    tw = 0.08;
    lo_t = (f_fold >= f_lo - tw) & (f_fold < f_lo);
    hi_t = (f_fold > f_hi) & (f_fold <= f_hi + tw);
    mask(lo_t) = 0.5 * (1.0 - cos(pi * (f_fold(lo_t) - (f_lo - tw)) / tw));
    mask(hi_t) = 0.5 * (1.0 + cos(pi * (f_fold(hi_t) - f_hi) / tw));
    y = real(ifft(X .* mask));
end

function [det_idx, snr_db] = caso_cfar_1d(pwr, n_guard, n_train, pfa, n_int)
    n = numel(pwr);
    det_idx = [];
    snr_db = [];
    alpha_cache = containers.Map('KeyType', 'double', 'ValueType', 'double');
    med_all = max(median(pwr), 1e-12);
    for i = 1:n
        l0 = max(1, i - n_guard - n_train);
        l1 = max(0, i - n_guard - 1);
        r0 = min(n + 1, i + n_guard + 1);
        r1 = min(n, i + n_guard + n_train);
        left = pwr(l0:l1);
        right = pwr(r0:r1);
        if isempty(left) && isempty(right)
            continue;
        end
        if isempty(left)
            noise = mean(right);
            n_side = numel(right);
        elseif isempty(right)
            noise = mean(left);
            n_side = numel(left);
        else
            if mean(left) <= mean(right)
                noise = mean(left);
                n_side = numel(left);
            else
                noise = mean(right);
                n_side = numel(right);
            end
        end
        noise = max(noise, 1e-12);
        key = double(n_side);
        if ~isKey(alpha_cache, key)
            alpha_cache(key) = exact_cfar_alpha(n_side, n_int, pfa);
        end
        if pwr(i) > alpha_cache(key) * noise
            det_idx(end + 1) = i; %#ok<AGROW>
            snr_db(end + 1) = 10.0 * log10(pwr(i) / med_all); %#ok<AGROW>
        end
    end
end

function alpha = exact_cfar_alpha(n_side, n_int, pfa)
    % Exact CA/CASO multiplier for averaged n_int-channel complex Gaussian power.
    m = max(1, round(n_int));
    k = max(1, round(n_side));
    if m == 1
        alpha = k * (pfa^(-1.0 / k) - 1.0);
        return;
    end
    % Binary search regularized beta survival I_x(m*k, m) = pfa where x = 1 / (1 + alpha / k).
    lo = 0.0;
    hi = 50.0;
    target = pfa;
    for it = 1:48
        mid = 0.5 * (lo + hi);
        x = 1.0 / (1.0 + mid / k);
        tail = beta_inc_reg(x, m * k, m);
        if tail > target
            lo = mid;
        else
            hi = mid;
        end
    end
    alpha = 0.5 * (lo + hi);
end

function val = beta_inc_reg(x, a, b)
    % Finite binomial sum for regularized incomplete beta with integer b.
    s = 0.0;
    log_x = log(max(x, realmin));
    log_1mx = log(max(1.0 - x, realmin));
    for j = 0 : (b - 1)
        log_term = gammaln(a + j) - gammaln(a) - gammaln(j + 1) + a * log_x + j * log_1mx;
        s = s + exp(log_term);
    end
    val = max(0.0, min(1.0, s));
end

function [az_deg, spec_db, w_best] = capon_mvdr_ula(tva, az_grid, sign_dir)
    [n_ant, n_snap] = size(tva);
    R = (tva * tva') / max(1, n_snap);
    R = 0.5 * (R + R');
    diag_load = max(1e-6, 0.02 * real(trace(R)) / max(1, n_ant));
    R_inv = inv(R + diag_load * eye(n_ant));
    k = (0 : n_ant - 1).';
    pwr = zeros(size(az_grid));
    for i = 1:numel(az_grid)
        a = exp(sign_dir * 1j * pi * k * sind(az_grid(i)));
        denom = real(a' * R_inv * a);
        pwr(i) = 1.0 / max(denom, 1e-12);
    end
    [p_max, idx] = max(pwr);
    az_deg = az_grid(idx);
    spec_db = 10.0 * log10(max(pwr / max(p_max, 1e-12), 1e-4));
    a_best = exp(sign_dir * 1j * pi * k * sind(az_deg));
    w_best = (R_inv * a_best) / max(real(a_best' * R_inv * a_best), 1e-12);
end

function [r_out, pd_out, ps_out, rd_out] = downsample_scopes(r_in, pd_in, ps_in, rd_in, n_r, n_d, n_rd_r)
    r_out = linspace(r_in(1), r_in(end), n_r);
    if numel(r_in) >= 2
        pd_out = interp1(r_in, pd_in, r_out, 'linear', pd_in(end));
        ps_out = interp1(r_in, ps_in, r_out, 'linear', ps_in(end));
    else
        pd_out = repmat(pd_in(1), 1, n_r);
        ps_out = repmat(ps_in(1), 1, n_r);
    end
    [d_in, rr_in] = size(rd_in);
    d_idx = round(linspace(1, d_in, n_d));
    r_idx = round(linspace(1, rr_in, n_rd_r));
    rd_out = rd_in(d_idx, r_idx);
end
