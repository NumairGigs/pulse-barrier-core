function test_core_matlab()
% MATLAB verification suite for LVDS unpacking, packet reassembly, and DSP.

    root_dir = fileparts(fileparts(mfilename('fullpath')));
    addpath(fullfile(root_dir, 'radar_matlab'));
    addpath(fullfile(root_dir, 'matlab_simulation'));
    addpath(fullfile(root_dir, 'tests'));

    fprintf('=== Running pulse-barrier-core MATLAB Test Suite ===\n');

    test_lvds_layouts_roundtrip();
    test_decode_loss_spill_wraparound_and_resync();
    test_dsp_apnea_gating_and_range_doppler_recency();
    test_dsp_capon_rejects_static_clutter();
    test_dsp_brcmi_15db_gate();
    test_dsp_breathing_and_heart_lock();
    test_probe_lvds_layout();
    test_json_single_element_array();

    fprintf('ALL 8 MATLAB CORE TEST GROUPS PASSED.\n');
end

function test_lvds_layouts_roundtrip()
    cfg_qi = core_cfg('high_res_50hz', 'non_interleaved_qi');
    t_fast = (0 : cfg_qi.n_adc - 1).' / cfg_qi.fs_fast;
    r_true = 1.50;
    f_beat = 2.0 * cfg_qi.slope * r_true / cfg_qi.c;
    steer = exp(-1j * pi * (0 : 3) * sind(18.0));
    cube = complex(zeros(cfg_qi.n_adc, cfg_qi.n_rx, cfg_qi.n_tx, cfg_qi.n_loops));
    for l = 1:cfg_qi.n_loops
        for ti = 1:cfg_qi.n_tx
            tx_ph = exp(-1j * pi * (ti - 1) * 4 * sind(18.0));
            sig = 4000.0 * exp(1j * 2.0 * pi * f_beat * t_fast) * (tx_ph * steer);
            cube(:, :, ti, l) = sig;
        end
    end

    layouts = {'non_interleaved_qi', 'non_interleaved_iq', 'interleaved_legacy'};
    for i = 1:numel(layouts)
        lay = layouts{i};
        cfg = core_cfg('high_res_50hz', lay);
        raw = encode_frame_bytes(cube, lay);
        [out_cube, avg_slice, ok] = core_unpack_frame(raw, cfg);
        assert(ok, 'Expected valid unpack for %s', lay);
        assert(isequal(size(out_cube), [cfg.n_adc, cfg.n_rx, cfg.n_tx, cfg.n_loops]), 'Bad shape for %s', lay);
        assert(isequal(size(avg_slice), [cfg.n_virt, cfg.n_adc]), 'Bad avg_slice shape for %s', lay);
        err = max(abs(double(out_cube(:)) - round(real(cube(:))) - 1j * round(imag(cube(:)))));
        assert(err < 1e-3, 'Roundtrip error %.4f too high for %s', err, lay);
    end
    fprintf('  [PASS] All 3 LVDS layouts round-trip cleanly.\n');
end

function test_decode_loss_spill_wraparound_and_resync()
    cfg = core_cfg('high_res_50hz');
    fb = cfg.frame_bytes;
    pay = 1456;

    % Gap spans frame 1 into frame 2; seq wraps past 2^32 - 1.
    p1 = make_pkt(uint32(4294967294), uint64(0), ones(fb - 100, 1, 'uint8'));
    p2_gap_end = uint64(fb + 500);
    p3 = make_pkt(uint32(1), p2_gap_end, 2 * ones(fb, 1, 'uint8'));

    st = [];
    [f1, l1, st] = core_decode_lvds(p1, fb, st);
    assert(isempty(f1) && isempty(l1), 'Incomplete frame should not emit early');
    [f2, l2, st] = core_decode_lvds(p3, fb, st);
    assert(numel(f2) == 2, 'Expected 2 frames emitted');
    assert(all(l2), 'Both frame 1 and frame 2 must be tainted when drop spans boundary');
    assert(st.expected_seq == uint32(2), 'uint32 sequence wraparound failed');

    p_late = make_pkt(uint32(0), uint64(fb), 3 * ones(100, 1, 'uint8'));
    prev_oo = st.packets_out_of_order;
    [f_late, ~, st] = core_decode_lvds(p_late, fb, st);
    assert(isempty(f_late) && st.packets_out_of_order == prev_oo + 1, 'Late packet not ignored');

    p_far = make_pkt(uint32(50), uint64(20 * fb), 4 * ones(fb, 1, 'uint8'));
    [f_resync, l_resync, st] = core_decode_lvds(p_far, fb, st);
    assert(st.epoch_reset, 'Expected epoch_reset on severe drop');
    assert(numel(f_resync) == 1 && ~l_resync(1), 'Clean frame after resync must not be tainted');
    fprintf('  [PASS] Loss boundary taint, uint32 wrap, late pkt, and severe resync.\n');
end

function test_dsp_apnea_gating_and_range_doppler_recency()
    cfg = core_cfg('high_res_50hz');
    rng(7);
    n_half = floor(cfg.n_fft / 2);
    n_slow = round(6.0 * cfg.fs_slow);
    t = (0 : n_slow - 1) / cfg.fs_slow;
    r_ax = (0 : n_half - 1) * ((cfg.c * cfg.fs_fast) / (2.0 * cfg.slope * cfg.n_fft));
    [~, t_bin] = min(abs(r_ax - 1.50));

    rf_cube = 0.05 * (randn(cfg.n_virt, n_half, n_slow) + 1j * randn(cfg.n_virt, n_half, n_slow));
    rf_cube(:, t_bin, :) = rf_cube(:, t_bin, :) + 1.0;
    out_ap = core_dsp(rf_cube, cfg);
    assert(~isfinite(out_ap.rr_bpm), 'Apnea must emit NaN rr_bpm, got %.2f', out_ap.rr_bpm);
    assert(~isfinite(out_ap.hr_bpm), 'Apnea must emit NaN hr_bpm, got %.2f', out_ap.hr_bpm);

    rf_rec = 0.05 * (randn(cfg.n_virt, n_half, n_slow) + 1j * randn(cfg.n_virt, n_half, n_slow));
    rf_rec(:, t_bin, end-63:end) = rf_rec(:, t_bin, end-63:end) + 10.0 * reshape(exp(1j * 2 * pi * 6.0 * t(end-63:end)), [1, 1, 64]);
    out_rec = core_dsp(rf_rec, cfg);
    assert(max(out_rec.range_doppler_db(:)) > 15.0, 'Range-Doppler missed recent 64-frame burst (truncated old frames?)');
    fprintf('  [PASS] Apnea null-output gating and recent-64-frame Range-Doppler.\n');
end

function test_dsp_capon_rejects_static_clutter()
    cfg = core_cfg('high_res_50hz');
    rng(11);
    n_half = floor(cfg.n_fft / 2);
    n_slow = round(6.0 * cfg.fs_slow);
    t = (0 : n_slow - 1) / cfg.fs_slow;
    r_ax = (0 : n_half - 1) * ((cfg.c * cfg.fs_fast) / (2.0 * cfg.slope * cfg.n_fft));
    [~, t_bin] = min(abs(r_ax - 1.80));

    k = (0 : cfg.n_virt - 1).';
    % Static clutter at -35 deg; breathing target at +20 deg.
    a_clutter = exp(-1j * pi * k * sind(-35.0));
    a_human = exp(-1j * pi * k * sind(20.0));
    phi_h = exp(1j * (4 * pi / cfg.lambda) * (0.0018 * sin(2 * pi * 0.25 * t)));

    rf_cube = 0.03 * (randn(cfg.n_virt, n_half, n_slow) + 1j * randn(cfg.n_virt, n_half, n_slow));
    rf_cube(:, t_bin, :) = rf_cube(:, t_bin, :) + reshape(40.0 * a_clutter * ones(1, n_slow) + 2.5 * a_human * phi_h, [cfg.n_virt, 1, n_slow]);

    out = core_dsp(rf_cube, cfg);
    assert(out.detected && abs(out.target_az_deg - 20.0) <= 4.0, ...
        'Capon AoA locked onto static clutter: got %.1f deg (expected ~20 deg)', out.target_az_deg);
    fprintf('  [PASS] MTI Capon AoA locked on +20 deg human despite +24 dB static clutter at -35 deg.\n');
end

function test_dsp_brcmi_15db_gate()
    cfg = core_cfg('high_res_50hz');
    rng(13);
    n_half = floor(cfg.n_fft / 2);
    n_slow = round(5.0 * cfg.fs_slow);
    rf_noise = 0.1 * (randn(cfg.n_virt, n_half, n_slow) + 1j * randn(cfg.n_virt, n_half, n_slow));
    out = core_dsp(rf_noise, cfg);
    assert(~out.brcmi_active, 'BR-CMI must stay OFF when barrier pilot SNR < 15 dB');
    fprintf('  [PASS] BR-CMI 15 dB pilot SNR gate stays closed on pure noise.\n');
end

function test_dsp_breathing_and_heart_lock()
    cfg = core_cfg('cardiac_100hz');
    rng(21);
    n_half = floor(cfg.n_fft / 2);
    n_slow = round(8.0 * cfg.fs_slow);
    t = (0 : n_slow - 1) / cfg.fs_slow;
    r_ax = (0 : n_half - 1) * ((cfg.c * cfg.fs_fast) / (2.0 * cfg.slope * cfg.n_fft));
    [~, b_bin] = min(abs(r_ax - 1.05));
    [~, t_bin] = min(abs(r_ax - 1.85));

    k = (0 : cfg.n_virt - 1).';
    a_h = exp(-1j * pi * k * sind(10.0));
    disp_m = 0.0018 * sin(2 * pi * 0.25 * t) + 0.00035 * sin(2 * pi * 1.25 * t) + 0.00012 * sin(2 * pi * 2.50 * t);
    phi = exp(1j * (4 * pi / cfg.lambda) * disp_m);

    rf_cube = 0.03 * (randn(cfg.n_virt, n_half, n_slow) + 1j * randn(cfg.n_virt, n_half, n_slow));
    rf_cube(:, b_bin, :) = rf_cube(:, b_bin, :) + 30.0;
    rf_cube(:, t_bin, :) = rf_cube(:, t_bin, :) + reshape(3.0 * a_h * phi, [cfg.n_virt, 1, n_slow]);

    out = core_dsp(rf_cube, cfg);
    assert(out.brcmi_active && out.barrier_detected, 'Expected active BR-CMI barrier');
    assert(abs(out.rr_bpm - 15.0) <= 1.5, 'Expected RR ~15 BrPM, got %.2f', out.rr_bpm);
    assert(strcmp(out.state, 'MICRO_CARDIAC_LOCK'), 'Expected MICRO_CARDIAC_LOCK, got %s', out.state);
    assert(abs(out.hr_bpm - 75.0) <= 2.5, 'Expected HR ~75 BPM, got %.2f', out.hr_bpm);
    fprintf('  [PASS] Breathing (%.1f BrPM) and cardiac lock (%.1f BPM, SQI %.0f%%).\n', out.rr_bpm, out.hr_bpm, out.sqi_pct);
end

function test_probe_lvds_layout()
    cfg = core_cfg('high_res_50hz', 'non_interleaved_qi');
    t_fast = (0 : cfg.n_adc - 1).' / cfg.fs_fast;
    f_beat = 2.0 * cfg.slope * 1.60 / cfg.c;
    steer = exp(-1j * pi * (0 : 3) * sind(5.0));
    cube = complex(zeros(cfg.n_adc, cfg.n_rx, cfg.n_tx, cfg.n_loops));
    for l = 1:cfg.n_loops
        for ti = 1:cfg.n_tx
            cube(:, :, ti, l) = 3500.0 * exp(1j * 2 * pi * f_beat * t_fast) * steer;
        end
    end
    raw = encode_frame_bytes(cube, 'non_interleaved_qi');
    tmp_bin = [tempname, '.bin'];
    fid = fopen(tmp_bin, 'wb', 'ieee-le');
    fwrite(fid, raw, 'uint8');
    fclose(fid);
    cleaner = onCleanup(@() delete(tmp_bin));
    rep = probe_lvds_layout(tmp_bin, 'high_res_50hz');
    [~, best_i] = max([rep.score]);
    assert(strcmp(rep(best_i).layout, 'non_interleaved_qi'), 'Probe failed to select non_interleaved_qi');
    fprintf('  [PASS] LVDS layout probe identifies non_interleaved_qi cleanly.\n');
end

function test_json_single_element_array()
    s = struct();
    s.resp_harmonics_hz = num2cell(0.5);
    js = jsonencode(s);
    assert(contains(js, '[0.5]'), 'Expected JSON array [0.5], got %s', js);
    fprintf('  [PASS] Single-element num2cell field encodes as JSON array.\n');
end

function pkt = make_pkt(seq_u32, off_u64, payload_u8)
    sb = typecast(uint32(seq_u32), 'uint8').';
    ob = typecast(uint64(off_u64), 'uint8').';
    pkt = [sb; ob(1:6); payload_u8(:)];
end

function raw_u8 = encode_frame_bytes(cube, layout)
    [n_adc, n_rx, n_tx, n_loops] = size(cube);
    switch layout
        case 'non_interleaved_qi'
            blk = zeros(2, n_adc, n_rx, n_tx, n_loops, 'int16');
            blk(1, :, :, :, :) = int16(round(imag(cube)));
            blk(2, :, :, :, :) = int16(round(real(cube)));
            raw_u8 = typecast(blk(:), 'uint8');
        case 'non_interleaved_iq'
            blk = zeros(2, n_adc, n_rx, n_tx, n_loops, 'int16');
            blk(1, :, :, :, :) = int16(round(real(cube)));
            blk(2, :, :, :, :) = int16(round(imag(cube)));
            raw_u8 = typecast(blk(:), 'uint8');
        case 'interleaved_legacy'
            rf = reshape(permute(cube, [1, 3, 4, 2]), [n_adc * n_tx * n_loops, n_rx]);
            w = zeros(8, size(rf, 1), 'int16');
            w(1, :) = int16(round(real(rf(:, 1)))).';
            w(2, :) = int16(round(real(rf(:, 2)))).';
            w(3, :) = int16(round(imag(rf(:, 1)))).';
            w(4, :) = int16(round(imag(rf(:, 2)))).';
            w(5, :) = int16(round(real(rf(:, 3)))).';
            w(6, :) = int16(round(real(rf(:, 4)))).';
            w(7, :) = int16(round(imag(rf(:, 3)))).';
            w(8, :) = int16(round(imag(rf(:, 4)))).';
            raw_u8 = typecast(w(:), 'uint8');
    end
end
