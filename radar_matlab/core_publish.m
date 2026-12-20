function [ok, err_msg] = core_publish(dsp_out, meta, cfg, url)
% Publish a validated JSON telemetry frame to telemetry_server/core_server.py (/api/frame).
% Uses num2cell on variable-length arrays so 1-element vectors always emit JSON [...].

    if nargin < 4 || isempty(url)
        url = 'http://127.0.0.1:8000/api/frame';
    end
    ok = false;
    err_msg = '';

    persistent last_fail_t
    now_s = posixtime(datetime('now', 'TimeZone', 'UTC'));
    if ~isempty(last_fail_t) && (now_s - last_fail_t) < 1.0
        err_msg = 'backoff';
        return;
    end

    payload = struct();
    payload.session_id = char(string(meta.session_id));
    payload.epoch = round(double(meta.epoch));
    payload.frame_id = round(double(meta.frame_id));
    payload.timestamp_s = round(double(meta.timestamp_s), 4);
    payload.source = char(string(meta.source));
    payload.profile = char(cfg.profile_name);
    payload.lvds_layout = char(cfg.lvds_layout);
    payload.capture_integrity = char(string(meta.capture_integrity));
    payload.state = char(string(dsp_out.state));
    payload.detected = logical(dsp_out.detected);
    payload.target_range_m = opt_num(dsp_out.target_range_m, 3);
    payload.target_az_deg = opt_num(dsp_out.target_az_deg, 1);
    payload.snr_db = round(finite_or(dsp_out.snr_db, 0.0), 2);
    payload.rr_bpm = opt_num(dsp_out.rr_bpm, 1);
    payload.hr_bpm = opt_num(dsp_out.hr_bpm, 1);
    payload.sqi_pct = round(max(0.0, min(100.0, finite_or(dsp_out.sqi_pct, 0.0))), 1);
    payload.vel_rms_mms = round(max(0.0, finite_or(dsp_out.vel_rms_mms, 0.0)), 2);
    payload.brcmi_active = logical(dsp_out.brcmi_active);
    payload.barrier_detected = logical(dsp_out.barrier_detected);
    payload.barrier_range_m = opt_num(dsp_out.barrier_range_m, 3);
    payload.barrier_snr_db = round(finite_or(dsp_out.barrier_snr_db, 0.0), 2);
    payload.doppler_max_mms = round(finite_or(dsp_out.doppler_max_mms, 48.0), 2);
    payload.fs_slow_hz = round(double(cfg.fs_slow), 1);

    payload.range_axis_m = num2cell(round(clean_vec(dsp_out.range_axis_m, 0.0), 3));
    payload.range_dyn_db = num2cell(round(clean_vec(dsp_out.range_dyn_db, -120.0), 2));
    payload.range_static_db = num2cell(round(clean_vec(dsp_out.range_static_db, -120.0), 2));
    payload.aoa_grid_deg = num2cell(round(clean_vec(dsp_out.aoa_grid_deg, 0.0), 1));
    payload.aoa_spectrum_db = num2cell(round(clean_vec(dsp_out.aoa_spectrum_db, -40.0), 2));
    payload.time_axis_s = num2cell(round(clean_vec(dsp_out.time_axis_s, 0.0), 3));
    payload.phase_disp_mm = num2cell(round(clean_vec(dsp_out.phase_disp_mm, 0.0), 4));
    payload.rscg_wave = num2cell(round(clean_vec(dsp_out.rscg_wave, 0.0), 4));
    payload.resp_harmonics_hz = num2cell(round(clean_vec(dsp_out.resp_harmonics_hz, 0.0), 3));

    rd = double(dsp_out.range_doppler_db);
    rd(~isfinite(rd)) = -120.0;
    rd = round(rd, 2);
    rd_rows = cell(1, size(rd, 1));
    for r = 1:size(rd, 1)
        rd_rows{r} = num2cell(rd(r, :));
    end
    payload.range_doppler_db = rd_rows;

    try
        opts = weboptions('MediaType', 'application/json', 'Timeout', 0.5, 'CharacterEncoding', 'UTF-8');
        webwrite(url, payload, opts);
        last_fail_t = [];
        ok = true;
    catch ME
        last_fail_t = now_s;
        err_msg = char(ME.message);
        fprintf(2, '[Publish] POST %s failed: %s (backing off 1.0 s)\n', url, err_msg);
    end
end

function val = opt_num(x, decimals)
    if isempty(x) || ~isnumeric(x) || ~isfinite(x(1))
        val = [];
    else
        val = round(double(x(1)), decimals);
    end
end

function val = finite_or(x, fb)
    if isempty(x) || ~isnumeric(x) || ~isfinite(x(1))
        val = fb;
    else
        val = double(x(1));
    end
end

function v = clean_vec(x, fb)
    if isempty(x)
        v = [];
        return;
    end
    v = double(x(:)).';
    v(~isfinite(v)) = fb;
end
