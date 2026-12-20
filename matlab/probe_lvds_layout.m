function report = probe_lvds_layout(bin_path, profile_name)
% Unpack one aligned DCA1000 frame across all three LVDS layouts and rank by Range-FFT SNR and RX coherence.

    if nargin < 2 || isempty(profile_name)
        profile_name = 'high_res_50hz';
    end
    cfg = core_cfg(profile_name);

    if nargin < 1 || isempty(bin_path)
        [f, p] = uigetfile('*.bin', 'Select DCA1000 .bin Capture File');
        if isequal(f, 0)
            error('probe_lvds_layout:Canceled', 'No file selected.');
        end
        bin_path = fullfile(p, f);
    end

    fid = fopen(bin_path, 'rb', 'ieee-le');
    if fid < 0
        error('probe_lvds_layout:OpenFailed', 'Cannot open %s', bin_path);
    end
    raw = fread(fid, Inf, '*uint8');
    fclose(fid);
    if numel(raw) < cfg.frame_bytes
        error('probe_lvds_layout:TooShort', 'File is smaller than one frame (%d B).', cfg.frame_bytes);
    end

    frame_bytes = extract_first_frame(raw, cfg);
    if isempty(frame_bytes)
        error('probe_lvds_layout:NoAlignedFrame', 'Could not extract an aligned frame from %s.', bin_path);
    end

    layouts = {'non_interleaved_qi', 'non_interleaved_iq', 'interleaved_legacy'};
    report = struct([]);
    fprintf('\n=== LVDS Layout Probe (%s | %s) ===\n', bin_path, cfg.profile_name);
    fprintf('%-22s | %10s | %10s | %10s | %10s\n', 'Layout', 'Peak (m)', 'SNR (dB)', 'RX Coh', 'Valid');
    fprintf('%s\n', repmat('-', 1, 72));

    best_score = -Inf;
    best_layout = '';
    n_fft = cfg.n_fft;
    n_half = floor(n_fft / 2);
    r_ax = (0 : n_half - 1) * ((cfg.c * cfg.fs_fast) / (2.0 * cfg.slope * n_fft));
    w = 0.5 * (1.0 - cos(2.0 * pi * (0 : cfg.n_adc - 1).' / max(1, cfg.n_adc - 1)));

    for i = 1:numel(layouts)
        lay = layouts{i};
        [full_chirp, ~, ok] = core_unpack_frame(frame_bytes, cfg, lay);
        if ~ok
            fprintf('%-22s | %10s | %10s | %10s | %10s\n', lay, '--', '--', '--', 'false');
            continue;
        end
        x = double(squeeze(full_chirp(:, :, 1, :)));
        x = bsxfun(@minus, x, mean(x, 1));
        X = fft(bsxfun(@times, x, w), n_fft, 1);
        Xh = X(1:n_half, :, :);
        pwr = squeeze(mean(mean(abs(Xh).^2, 3), 2));
        pwr(1:2) = 0; % Ignore DC leakage bins.
        [pk, pk_bin] = max(pwr);
        med_p = max(median(pwr(3:end)), 1e-12);
        snr_db = 10.0 * log10(pk / med_p);

        % Inter-RX phase coherence at the peak range bin.
        v_rx = mean(squeeze(Xh(pk_bin, :, :)), 2);
        coh = abs(sum(v_rx ./ max(abs(v_rx), 1e-12))) / numel(v_rx);
        score = snr_db + 15.0 * coh;

        entry = struct('layout', lay, 'peak_m', r_ax(pk_bin), 'snr_db', snr_db, ...
                       'rx_coherence', coh, 'valid', ok, 'score', score);
        report = [report; entry]; %#ok<AGROW>
        fprintf('%-22s | %10.3f | %10.2f | %10.3f | %10s\n', lay, r_ax(pk_bin), snr_db, coh, 'true');
        if score > best_score
            best_score = score;
            best_layout = lay;
        end
    end

    fprintf('\nRecommended cfg.lvds_layout: "%s"\n', best_layout);
end

function frame_bytes = extract_first_frame(raw, cfg)
    frame_bytes = uint8([]);
    stride = 10 + cfg.packet_payload_bytes;
    is_pkt = false;
    if numel(raw) >= 2 * stride
        b0 = typecast([raw(5:10); uint8([0; 0])], 'uint64');
        b1 = typecast([raw(stride + 5 : stride + 10); uint8([0; 0])], 'uint64');
        is_pkt = (b1 > b0) && ((b1 - b0) == uint64(cfg.packet_payload_bytes));
    end
    if is_pkt
        st = [];
        pos = 1;
        while pos + stride - 1 <= numel(raw)
            pkt = raw(pos : pos + stride - 1);
            [frames, ~, st] = core_decode_lvds(pkt, cfg.frame_bytes, st);
            if ~isempty(frames)
                frame_bytes = frames{1};
                return;
            end
            pos = pos + stride;
        end
    else
        frame_bytes = raw(1 : cfg.frame_bytes);
    end
end
