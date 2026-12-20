function last_out = run_synthetic_demo(cfg, hud_url, duration_extra_frames)
% Stream synthetic 77 GHz through-barrier complex baseband frames through core_dsp.m to telemetry_server.

    root_dir = fileparts(fileparts(mfilename('fullpath')));
    addpath(fullfile(root_dir, 'radar_matlab'));

    if nargin < 1 || isempty(cfg)
        cfg = core_cfg('high_res_50hz');
    elseif ischar(cfg) || isstring(cfg)
        cfg = core_cfg(cfg);
    end
    if nargin < 2 || isempty(hud_url)
        hud_url = 'http://127.0.0.1:8000/api/frame';
    end
    if nargin < 3 || isempty(duration_extra_frames)
        duration_extra_frames = 80;
    end

    fprintf('\n[MATLAB SIM] Streaming synthetic 77 GHz through-barrier baseband through core_dsp.m -> %s\n', hud_url);
    rng(42);
    n_half = floor(cfg.n_fft / 2);
    n_slow = round(8.0 * cfg.fs_slow);
    win_r = 0.5 * (1.0 - cos(2.0 * pi * (0 : cfg.n_adc - 1).' / max(1, cfg.n_adc - 1)));
    t_fast = (0 : cfg.n_adc - 1).' / cfg.fs_fast;
    f_bar = 2.0 * cfg.slope * 1.05 / cfg.c;
    f_tgt = 2.0 * cfg.slope * 1.85 / cfg.c;
    steer = exp(-1j * pi * (0 : cfg.n_virt - 1).' * sind(12.0));
    sig_bar = 45.0 * exp(1j * 2.0 * pi * f_bar * t_fast);
    sig_tgt = 4.0 * exp(1j * 2.0 * pi * f_tgt * t_fast);

    rf_cube = complex(zeros(cfg.n_virt, n_half, n_slow));
    sid = sprintf('matlab-sim-%06d', randi([1, 999999]));
    step_s = 0.12;
    total_frames = n_slow + duration_extra_frames;
    last_out = struct();

    for f = 1:total_frames
        t_s = (f - 1) / cfg.fs_slow;
        resp = 0.0018 * sin(2.0 * pi * 0.25 * t_s);
        card = 0.00035 * sin(2.0 * pi * 1.25 * t_s) + 0.00012 * sin(2.0 * pi * 2.50 * t_s);
        phi = exp(1j * (4.0 * pi / cfg.lambda) * (resp + card));
        noise = 0.08 * (randn(cfg.n_adc, cfg.n_virt) + 1j * randn(cfg.n_adc, cfg.n_virt));
        frame_tx = sig_bar + (sig_tgt * phi) * steer.' + noise;
        frame_dc = bsxfun(@minus, frame_tx, mean(frame_tx, 1));
        rf_full = fft(bsxfun(@times, frame_dc, win_r), cfg.n_fft, 1);
        rf_cube(:, :, 1:end-1) = rf_cube(:, :, 2:end);
        rf_cube(:, :, end) = rf_full(1:n_half, :).';

        if f >= round(4.5 * cfg.fs_slow) && mod(f, max(1, round(step_s * cfg.fs_slow))) == 0
            n_use = min(f, n_slow);
            out = core_dsp(rf_cube(:, :, end - n_use + 1 : end), cfg);
            last_out = out;
            meta = struct('session_id', sid, 'epoch', 1, 'frame_id', f, ...
                          'timestamp_s', t_s, 'source', 'MATLAB_SIM', 'capture_integrity', 'ok');
            core_publish(out, meta, cfg, hud_url);
            fprintf('[MATLAB SIM F%04d] %-19s | R=%.2fm | Az=%.1f deg | RR=%s | HR=%s | SQI=%.0f%%\n', ...
                f, out.state, zero_if_nan(out.target_range_m), zero_if_nan(out.target_az_deg), ...
                fmt_opt(out.rr_bpm), fmt_opt(out.hr_bpm), out.sqi_pct);
            pause(0.05);
        end
    end
    fprintf('[MATLAB SIM] Completed %d frames.\n', total_frames);
end

function s = fmt_opt(x)
    if isfinite(x)
        s = sprintf('%.1f', x);
    else
        s = '--';
    end
end

function y = zero_if_nan(x)
    if isfinite(x), y = x; else, y = 0.0; end
end
