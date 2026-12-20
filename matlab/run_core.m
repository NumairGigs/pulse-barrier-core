function run_core(mode, profile_name, lvds_layout, bin_path)
% Entry point for TI IWR1843BOOST + DCA1000EVM capture, replay, and synthetic tests.

    root_dir = fileparts(fileparts(mfilename('fullpath')));
    addpath(fullfile(root_dir, 'matlab'));
    addpath(fullfile(root_dir, 'tests'));

    if nargin < 2 || isempty(profile_name)
        profile_name = 'high_res_50hz';
    end
    if nargin < 3 || isempty(lvds_layout)
        lvds_layout = 'non_interleaved_qi';
    end

    if nargin < 1 || isempty(mode)
        fprintf('\n=== PULSE-BARRIER CORE (IWR1843BOOST + DCA1000EVM) ===\n');
        fprintf('  Profile: %s | LVDS layout: %s\n\n', profile_name, lvds_layout);
        fprintf('  [1] Live Radar Hardware (requires IWR1843 + DCA1000)\n');
        fprintf('  [2] Synthetic Simulation Test (no hardware)\n');
        fprintf('  [3] Offline .bin Capture Replay\n');
        fprintf('  [4] Probe LVDS Layout on .bin File\n');
        fprintf('  [5] Run MATLAB Self-Test Suite\n');
        fprintf('  [0] Exit\n\n');
        raw = strtrim(input('Select mode [0-5]: ', 's'));
        if isempty(raw), return; end
        mode = str2double(raw);
    end

    if ~isnumeric(mode) || ~isscalar(mode) || ~isfinite(mode)
        error('run_core:InvalidMode', 'Invalid mode selection.');
    end

    cfg = core_cfg(profile_name, lvds_layout);
    switch mode
        case 0
            return;
        case 1
            run_live(cfg);
        case 2
            run_synthetic(cfg);
        case 3
            if nargin < 4, bin_path = ''; end
            run_replay(cfg, bin_path);
        case 4
            if nargin < 4, bin_path = ''; end
            probe_lvds_layout(bin_path, profile_name);
        case 5
            test_core_matlab();
        otherwise
            error('run_core:InvalidMode', 'Unsupported mode %g.', mode);
    end
end

function run_live(cfg)
    save_dir = fullfile(fileparts(fileparts(mfilename('fullpath'))), 'captures');
    if exist(save_dir, 'dir') ~= 7
        mkdir(save_dir);
    end
    bin_file = fullfile(save_dir, sprintf('live_%s_%s.bin', cfg.profile_name, datestr(now, 'yyyymmdd_HHMMSS')));

    cap = core_capture(cfg, bin_file, true);
    cap_guard = onCleanup(@() cap.close());
    cli = core_cli(cfg.cli_port, cfg.cli_baud);
    cli_guard = onCleanup(@() cli.close());
    dca = core_dca(cfg);
    dca_guard = onCleanup(@() dca.stop());

    cli.connect();
    if ~cli.upload_config(cfg.cli_commands)
        error('run_core:ConfigFailed', 'Radar MCU rejected configuration.');
    end
    dca.arm();
    cli.start_sensor();

    n_half = floor(cfg.n_fft / 2);
    n_slow = cfg.n_frames_win;
    rf_cube = complex(zeros(cfg.n_virt, n_half, n_slow));
    win_r = 0.5 * (1.0 - cos(2.0 * pi * (0 : cfg.n_adc - 1) / max(1, cfg.n_adc - 1)));
    frame_idx = 0;
    last_push = tic;
    last_ok_t = tic;
    offline_sent = false;
    hud_url = 'http://127.0.0.1:8000/api/frame';

    fprintf('\n[Live] Streaming active. Recording to %s. Press Ctrl+C to stop.\n', bin_file);
    while true
        [~, avg_slice, status, meta] = cap.read_frame();
        if status == 0
            if toc(last_ok_t) > 2.0 && ~offline_sent
                fprintf(2, '[Live] Timeout: no UDP frames for >2.0 s.\n');
                offline_sent = true;
            end
            pause(0.002);
            continue;
        end
        if status < 0
            fprintf(2, '[Live] Corrupt/zero frame dropped (frame %d).\n', meta.frame_id);
            continue;
        end

        last_ok_t = tic;
        offline_sent = false;
        frame_idx = frame_idx + 1;

        x_dc = bsxfun(@minus, double(avg_slice), mean(double(avg_slice), 2));
        rf_full = fft(bsxfun(@times, x_dc, win_r), cfg.n_fft, 2);
        rf_cube(:, :, 1:end-1) = rf_cube(:, :, 2:end);
        rf_cube(:, :, end) = rf_full(:, 1:n_half);

        if frame_idx >= round(2.0 * cfg.fs_slow) && toc(last_push) >= 0.12
            last_push = tic;
            n_use = min(frame_idx, n_slow);
            out = core_dsp(rf_cube(:, :, end - n_use + 1 : end), cfg);
            meta.source = 'MATLAB_LIVE';
            core_publish(out, meta, cfg, hud_url);
            cap.drain_all();
            fprintf('[Live E%d F%05d] %-19s | R=%.2fm | Az=%.1f deg | RR=%s | HR=%s | SQI=%.0f%% | %s\n', ...
                meta.epoch, meta.frame_id, out.state, zero_if_nan(out.target_range_m), ...
                zero_if_nan(out.target_az_deg), fmt_opt(out.rr_bpm), fmt_opt(out.hr_bpm), ...
                out.sqi_pct, meta.capture_integrity);
        end
    end
end

function run_synthetic(cfg)
    fprintf('\n[SIM] Running synthetic through-drywall 77 GHz benchmark (no hardware).\n');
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
    hud_url = 'http://127.0.0.1:8000/api/frame';
    step_s = 0.12;
    total_frames = n_slow + 80;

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
            meta = struct('session_id', sid, 'epoch', 1, 'frame_id', f, ...
                          'timestamp_s', t_s, 'source', 'SIMULATOR', 'capture_integrity', 'ok');
            core_publish(out, meta, cfg, hud_url);
            fprintf('[SIM F%04d] %-19s | R=%.2fm | Az=%.1f deg | RR=%s | HR=%s | SQI=%.0f%%\n', ...
                f, out.state, zero_if_nan(out.target_range_m), zero_if_nan(out.target_az_deg), ...
                fmt_opt(out.rr_bpm), fmt_opt(out.hr_bpm), out.sqi_pct);
            pause(0.05);
        end
    end
    fprintf('[SIM] Done.\n');
end

function run_replay(cfg, bin_path)
    if isempty(bin_path)
        [f, p] = uigetfile('*.bin', 'Select DCA1000 .bin Capture File');
        if isequal(f, 0), return; end
        bin_path = fullfile(p, f);
    end
    fid = fopen(bin_path, 'rb', 'ieee-le');
    if fid < 0
        error('run_core:OpenFailed', 'Cannot open %s', bin_path);
    end
    raw = fread(fid, Inf, '*uint8');
    fclose(fid);

    cap = core_capture(cfg, '', false);
    stride = 10 + cfg.packet_payload_bytes;
    is_pkt = false;
    if numel(raw) >= 2 * stride
        b0 = typecast([raw(5:10); uint8([0; 0])], 'uint64');
        b1 = typecast([raw(stride + 5 : stride + 10); uint8([0; 0])], 'uint64');
        is_pkt = (b1 > b0) && ((b1 - b0) == uint64(cfg.packet_payload_bytes));
    end

    if is_pkt
        % Step by fixed packet stride so payload bytes are never mistaken for headers.
        pos = 1;
        while pos + stride - 1 <= numel(raw)
            cap.ingest_packet(raw(pos : pos + stride - 1));
            pos = pos + stride;
        end
    else
        n_frames = floor(numel(raw) / cfg.frame_bytes);
        offset = uint64(0);
        seq = uint32(1);
        for k = 1:n_frames
            chunk = raw((k - 1) * cfg.frame_bytes + 1 : k * cfg.frame_bytes);
            pkt = [typecast(seq, 'uint8').'; typecast(offset, 'uint8').'; chunk];
            pkt = pkt([1:10, 13:end]); % Drop upper 2 bytes of uint64 to form the 6-byte DCA1000 byte offset.
            cap.ingest_packet(pkt);
            offset = offset + uint64(cfg.frame_bytes);
            seq = uint32(mod(double(seq) + 1, 4294967296.0));
        end
    end

    n_half = floor(cfg.n_fft / 2);
    n_slow = cfg.n_frames_win;
    rf_cube = complex(zeros(cfg.n_virt, n_half, n_slow));
    win_r = 0.5 * (1.0 - cos(2.0 * pi * (0 : cfg.n_adc - 1) / max(1, cfg.n_adc - 1)));
    idx = 0;
    hud_url = 'http://127.0.0.1:8000/api/frame';
    while true
        [~, avg_slice, status, meta] = cap.read_frame();
        if status == 0, break; end
        if status < 0, continue; end
        idx = idx + 1;
        x_dc = bsxfun(@minus, double(avg_slice), mean(double(avg_slice), 2));
        rf_full = fft(bsxfun(@times, x_dc, win_r), cfg.n_fft, 2);
        rf_cube(:, :, 1:end-1) = rf_cube(:, :, 2:end);
        rf_cube(:, :, end) = rf_full(:, 1:n_half);
        if idx >= round(2.0 * cfg.fs_slow) && mod(idx, max(1, round(0.1 * cfg.fs_slow))) == 0
            n_use = min(idx, n_slow);
            out = core_dsp(rf_cube(:, :, end - n_use + 1 : end), cfg);
            meta.source = 'REPLAY';
            core_publish(out, meta, cfg, hud_url);
            fprintf('[REPLAY F%04d] %-19s | R=%.2fm | RR=%s | HR=%s | SQI=%.0f%% | %s\n', ...
                meta.frame_id, out.state, zero_if_nan(out.target_range_m), ...
                fmt_opt(out.rr_bpm), fmt_opt(out.hr_bpm), out.sqi_pct, meta.capture_integrity);
        end
    end
    fprintf('[REPLAY] Finished %d frames.\n', idx);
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
