function results = evaluate_dsp(n_trials)
% Quantitative Monte Carlo benchmark for core_dsp.m across SNR, clutter, apnea, and macro motion.

    root_dir = fileparts(fileparts(mfilename('fullpath')));
    addpath(fullfile(root_dir, 'radar_matlab'));

    if nargin < 1 || isempty(n_trials)
        n_trials = 10;
    end

    cfg = core_cfg('cardiac_100hz');
    n_half = floor(cfg.n_fft / 2);
    n_slow = round(8.0 * cfg.fs_slow);
    t = (0 : n_slow - 1) / cfg.fs_slow;
    r_ax = (0 : n_half - 1) * ((cfg.c * cfg.fs_fast) / (2.0 * cfg.slope * cfg.n_fft));
    [~, b_bin] = min(abs(r_ax - 1.05));
    [~, t_bin] = min(abs(r_ax - 1.85));
    r_true = r_ax(t_bin);
    az_true = 12.0;
    rr_true = 15.0;
    hr_true = 75.0;

    k = (0 : cfg.n_virt - 1).';
    a_h = exp(-1j * pi * k * sind(az_true));
    disp_m = 0.0018 * sin(2 * pi * (rr_true / 60.0) * t) ...
           + 0.00035 * sin(2 * pi * (hr_true / 60.0) * t) ...
           + 0.00012 * sin(2 * pi * (2 * hr_true / 60.0) * t);
    phi = exp(1j * (4 * pi / cfg.lambda) * disp_m);
    tgt_sig = reshape(a_h * phi, [cfg.n_virt, 1, n_slow]);

    snr_grid_db = [-15, -10, -5, 0, 5, 10, 15];
    fprintf('\n=== PULSE-BARRIER Core DSP Benchmark (cardiac_100hz, N=%d trials/point) ===\n', n_trials);
    fprintf('Truth: R=%.3f m | Az=+%.1f deg | RR=%.1f BrPM | HR=%.1f BPM | Barrier=+30 dB @ 1.05 m\n\n', ...
        r_true, az_true, rr_true, hr_true);
    fprintf('| Target SNR (dB) | Det Rate | Cardiac Lock | Range MAE (cm) | AoA MAE (deg) | RR MAE (BrPM) | HR MAE (BPM) | Mean SQI |\n');
    fprintf('| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n');

    rng(100);
    snr_rows = struct([]);
    for si = 1:numel(snr_grid_db)
        snr_db = snr_grid_db(si);
        % Noise standard deviation per complex channel matching per-bin coherent SNR.
        sigma = 10^(-snr_db / 20.0) / sqrt(2.0);
        wall_amp = 10^(30.0 / 20.0) * sigma * sqrt(2.0);

        det_cnt = 0;
        lock_cnt = 0;
        r_errs = [];
        az_errs = [];
        rr_errs = [];
        hr_errs = [];
        sqis = [];

        for tr = 1:n_trials
            rf = sigma * (randn(cfg.n_virt, n_half, n_slow) + 1j * randn(cfg.n_virt, n_half, n_slow));
            rf(:, b_bin, :) = rf(:, b_bin, :) + wall_amp;
            rf(:, t_bin, :) = rf(:, t_bin, :) + tgt_sig;

            out = core_dsp(rf, cfg);
            if out.detected
                det_cnt = det_cnt + 1;
                r_errs(end + 1) = abs(out.target_range_m - r_true) * 100.0; %#ok<AGROW>
                az_errs(end + 1) = abs(out.target_az_deg - az_true); %#ok<AGROW>
            end
            if isfinite(out.rr_bpm)
                rr_errs(end + 1) = abs(out.rr_bpm - rr_true); %#ok<AGROW>
            end
            if strcmp(out.state, 'MICRO_CARDIAC_LOCK') && isfinite(out.hr_bpm)
                lock_cnt = lock_cnt + 1;
                hr_errs(end + 1) = abs(out.hr_bpm - hr_true); %#ok<AGROW>
                sqis(end + 1) = out.sqi_pct; %#ok<AGROW>
            end
        end

        row = struct( ...
            'snr_db', snr_db, ...
            'det_pct', 100.0 * det_cnt / n_trials, ...
            'lock_pct', 100.0 * lock_cnt / n_trials, ...
            'r_mae_cm', mean_or_nan(r_errs), ...
            'az_mae_deg', mean_or_nan(az_errs), ...
            'rr_mae_brpm', mean_or_nan(rr_errs), ...
            'hr_mae_bpm', mean_or_nan(hr_errs), ...
            'mean_sqi', mean_or_nan(sqis));
        snr_rows = [snr_rows; row]; %#ok<AGROW>
        fprintf('| %d dB | %.0f%% | %.0f%% | %s | %s | %s | %s | %s |\n', ...
            row.snr_db, row.det_pct, row.lock_pct, fmt_num(row.r_mae_cm, '%.2f'), ...
            fmt_num(row.az_mae_deg, '%.2f'), fmt_num(row.rr_mae_brpm, '%.2f'), ...
            fmt_num(row.hr_mae_bpm, '%.2f'), fmt_pct(row.mean_sqi));
    end

    % Same-bin +24 dB static clutter rejection benchmark.
    cfg50 = core_cfg('high_res_50hz');
    n_slow50 = round(6.0 * cfg50.fs_slow);
    t50 = (0 : n_slow50 - 1) / cfg50.fs_slow;
    a_clutter = exp(-1j * pi * k * sind(-35.0));
    a_subj = exp(-1j * pi * k * sind(20.0));
    phi_resp = exp(1j * (4 * pi / cfg50.lambda) * (0.0018 * sin(2 * pi * 0.25 * t50)));
    clutter_errs = zeros(1, n_trials);
    for tr = 1:n_trials
        rf = 0.03 * (randn(cfg50.n_virt, n_half, n_slow50) + 1j * randn(cfg50.n_virt, n_half, n_slow50));
        rf(:, t_bin, :) = rf(:, t_bin, :) + reshape(40.0 * a_clutter * ones(1, n_slow50) + 2.5 * a_subj * phi_resp, [cfg50.n_virt, 1, n_slow50]);
        out = core_dsp(rf, cfg50);
        clutter_errs(tr) = abs(out.target_az_deg - 20.0);
    end

    % Negative and gating edge-case checks.
    empty_fp = 0;
    apnea_rr_fp = 0;
    apnea_hr_fp = 0;
    macro_ok = 0;
    macro_vital_fp = 0;
    phi_macro = exp(1j * (4 * pi / cfg50.lambda) * (0.007 * sin(2 * pi * 0.80 * t50)));
    for tr = 1:n_trials
        rf_empty = 0.05 * (randn(cfg50.n_virt, n_half, n_slow50) + 1j * randn(cfg50.n_virt, n_half, n_slow50));
        o_e = core_dsp(rf_empty, cfg50);
        if o_e.detected, empty_fp = empty_fp + 1; end

        rf_apnea = 0.05 * (randn(cfg50.n_virt, n_half, n_slow50) + 1j * randn(cfg50.n_virt, n_half, n_slow50));
        rf_apnea(:, t_bin, :) = rf_apnea(:, t_bin, :) + 1.0;
        o_a = core_dsp(rf_apnea, cfg50);
        if isfinite(o_a.rr_bpm), apnea_rr_fp = apnea_rr_fp + 1; end
        if isfinite(o_a.hr_bpm), apnea_hr_fp = apnea_hr_fp + 1; end

        rf_macro = 0.03 * (randn(cfg50.n_virt, n_half, n_slow50) + 1j * randn(cfg50.n_virt, n_half, n_slow50));
        rf_macro(:, t_bin, :) = rf_macro(:, t_bin, :) + reshape(3.0 * a_subj * phi_macro, [cfg50.n_virt, 1, n_slow50]);
        o_m = core_dsp(rf_macro, cfg50);
        if strcmp(o_m.state, 'MACRO_LIFE_MOVEMENT'), macro_ok = macro_ok + 1; end
        if isfinite(o_m.rr_bpm) || isfinite(o_m.hr_bpm), macro_vital_fp = macro_vital_fp + 1; end
    end

    fprintf('\nEdge-Case & Clutter Summary (N=%d trials each):\n', n_trials);
    fprintf('  Same-bin +24 dB static clutter (-35 deg vs +20 deg subject): AoA MAE = %.2f deg\n', mean(clutter_errs));
    fprintf('  Empty room false detection rate: %.0f%%\n', 100.0 * empty_fp / n_trials);
    fprintf('  Apnea false lock rate: RR = %.0f%%, HR = %.0f%%\n', 100.0 * apnea_rr_fp / n_trials, 100.0 * apnea_hr_fp / n_trials);
    fprintf('  Macro motion (>18 mm/s): state accuracy = %.0f%%, false vital emission = %.0f%%\n', ...
        100.0 * macro_ok / n_trials, 100.0 * macro_vital_fp / n_trials);

    results = struct( ...
        'snr_rows', snr_rows, ...
        'clutter_aoa_mae_deg', mean(clutter_errs), ...
        'empty_fp_pct', 100.0 * empty_fp / n_trials, ...
        'apnea_rr_fp_pct', 100.0 * apnea_rr_fp / n_trials, ...
        'apnea_hr_fp_pct', 100.0 * apnea_hr_fp / n_trials, ...
        'macro_state_pct', 100.0 * macro_ok / n_trials, ...
        'macro_vital_fp_pct', 100.0 * macro_vital_fp / n_trials);
end

function m = mean_or_nan(v)
    if isempty(v), m = NaN; else, m = mean(v); end
end

function s = fmt_num(x, spec)
    if isfinite(x), s = sprintf(spec, x); else, s = '--'; end
end

function s = fmt_pct(x)
    if isfinite(x), s = sprintf('%.0f%%', x); else, s = '--'; end
end
