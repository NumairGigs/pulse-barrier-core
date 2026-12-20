function cfg = core_cfg(profile_name, lvds_layout)
% Configuration for TI IWR1843BOOST (77-81 GHz, 2-TX x 4-RX TDM-MIMO) + DCA1000EVM.

    if nargin < 1 || isempty(profile_name)
        profile_name = 'high_res_50hz';
    end
    if nargin < 2 || isempty(lvds_layout)
        lvds_layout = 'non_interleaved_qi';
    end

    key = lower(strtrim(char(profile_name)));
    switch key
        case {'high_res_50hz', '50hz', 'default'}
            key = 'high_res_50hz';
        case {'cardiac_100hz', '100hz', 'cardiac'}
            key = 'cardiac_100hz';
        case {'legacy_25hz', '25hz', 'legacy'}
            key = 'legacy_25hz';
        otherwise
            error('core_cfg:InvalidProfile', ...
                'Unknown profile "%s". Valid options: high_res_50hz, cardiac_100hz, legacy_25hz.', key);
    end

    layout = lower(strtrim(char(lvds_layout)));
    if ~any(strcmp(layout, {'non_interleaved_qi', 'non_interleaved_iq', 'interleaved_legacy'}))
        error('core_cfg:InvalidLayout', ...
            'Unknown lvds_layout "%s". Valid options: non_interleaved_qi, non_interleaved_iq, interleaved_legacy.', layout);
    end

    cfg = struct();
    cfg.profile_name = key;
    cfg.lvds_layout = layout;
    cfg.radar_model = 'TI IWR1843BOOST (77-81 GHz)';
    cfg.capture_model = 'TI DCA1000EVM';

    cfg.c = 299792458.0;
    cfg.fc = 77.0e9;
    cfg.lambda = cfg.c / cfg.fc;
    cfg.n_rx = 4;
    cfg.n_tx = 2;
    cfg.tx_order = [1, 3];
    cfg.n_virt = cfg.n_rx * cfg.n_tx;
    cfg.n_adc = 256;
    cfg.n_fft = 512;
    cfg.steering_sign = -1;

    switch key
        case 'high_res_50hz'
            cfg.slope = 60.0e12;
            cfg.fs_fast = 10.0e6;
            cfg.idle_time_us = 7.0;
            cfg.adc_start_time_us = 6.0;
            cfg.ramp_end_time_us = 42.0;
            cfg.n_loops = 4;
            cfg.frame_period_ms = 20.0;
            cfg.range_gate_min = 0.10;
            cfg.range_gate_max = 3.00;
            cfg.cfg_filename = 'iwr1843_barrier_50Hz.cfg';
            doppler_cfar_cmd = 'cfarCfg -1 1 0 1 0 1 1 15.0 1';
            cq_rx_sat_cmd = 'CQRxSatMonitor 0 3 4 63 0';
        case 'cardiac_100hz'
            cfg.slope = 60.0e12;
            cfg.fs_fast = 10.0e6;
            cfg.idle_time_us = 7.0;
            cfg.adc_start_time_us = 6.0;
            cfg.ramp_end_time_us = 42.0;
            cfg.n_loops = 4;
            cfg.frame_period_ms = 10.0;
            cfg.range_gate_min = 0.15;
            cfg.range_gate_max = 3.00;
            cfg.cfg_filename = 'iwr1843_cardiac_100Hz.cfg';
            doppler_cfar_cmd = 'cfarCfg -1 1 0 1 0 1 1 15.0 1';
            cq_rx_sat_cmd = 'CQRxSatMonitor 0 3 4 63 0';
        case 'legacy_25hz'
            cfg.slope = 20.0e12;
            cfg.fs_fast = 5.0e6;
            cfg.idle_time_us = 10.0;
            cfg.adc_start_time_us = 2.0;
            cfg.ramp_end_time_us = 60.0;
            cfg.n_loops = 16;
            cfg.frame_period_ms = 40.0;
            cfg.range_gate_min = 0.10;
            cfg.range_gate_max = 3.00;
            cfg.cfg_filename = 'iwr1843_barrier_25Hz.cfg';
            doppler_cfar_cmd = 'cfarCfg -1 1 0 4 2 3 1 15.0 1';
            cq_rx_sat_cmd = 'CQRxSatMonitor 0 3 5 121 0';
    end

    cfg.t_adc = cfg.n_adc / cfg.fs_fast;
    cfg.t_chirp = (cfg.idle_time_us + cfg.ramp_end_time_us) * 1e-6;
    cfg.bandwidth = cfg.slope * cfg.t_adc;
    cfg.range_res_m = cfg.c / (2.0 * cfg.bandwidth);
    cfg.range_max_m = (cfg.c * cfg.fs_fast) / (4.0 * cfg.slope);
    cfg.v_max_mps = cfg.lambda / (4.0 * cfg.n_tx * cfg.t_chirp);
    cfg.fs_slow = 1000.0 / cfg.frame_period_ms;
    cfg.window_sec = 8.0;
    cfg.n_frames_win = round(cfg.window_sec * cfg.fs_slow);

    cfg.resp_hz = [0.08, 1.00];   % 4.8-60 BrPM
    cfg.hr_hz = [0.50, 3.50];     % 30-210 BPM
    cfg.overlap_hz = [0.50, 1.00];
    cfg.cfar_pfa = 1e-4;
    cfg.brcmi_min_snr_db = 15.0;

    % Empty string triggers XDS110 auto-detection in core_cli.
    cfg.cli_port = '';
    cfg.cli_baud = 115200;

    cfg.dca_ip = '192.168.33.180';
    cfg.host_ip = '192.168.33.30';
    cfg.udp_config_port = 4096;
    cfg.udp_data_port = 4098;
    cfg.packet_header_bytes = 10;
    cfg.packet_payload_bytes = 1456;
    cfg.bytes_per_sample = 4;
    cfg.chirp_bytes = cfg.n_adc * cfg.n_rx * cfg.bytes_per_sample;
    cfg.frame_bytes = cfg.n_loops * cfg.n_tx * cfg.chirp_bytes;

    % Match SampleSwap bit in adcbufCfg to the selected non-interleaved layout.
    sample_swap = 1;
    if strcmp(layout, 'non_interleaved_iq')
        sample_swap = 0;
    end
    fs_ksps = round(cfg.fs_fast / 1e3);
    slope_mhz_us = cfg.slope / 1e12;

    cfg.cli_commands = {
        'sensorStop';
        'flushCfg';
        'dfeDataOutputMode 1';
        'channelCfg 15 5 0';
        'adcCfg 2 1';
        sprintf('adcbufCfg -1 0 %d 1 1', sample_swap);
        'lowPower 0 0';
        sprintf('profileCfg 0 77.0 %.1f %.1f %.1f 0 0 %.3f 0 %d %d 0 0 30', ...
            cfg.idle_time_us, cfg.adc_start_time_us, cfg.ramp_end_time_us, ...
            slope_mhz_us, cfg.n_adc, fs_ksps);
        'chirpCfg 0 0 0 0 0 0 0 1';
        'chirpCfg 1 1 0 0 0 0 0 4';
        sprintf('frameCfg 0 1 %d 0 %.1f 1 0', cfg.n_loops, cfg.frame_period_ms);
        'guiMonitor -1 0 0 0 0 0 0';
        'cfarCfg -1 0 2 8 4 3 0 15.0 1';
        doppler_cfar_cmd;
        'multiObjBeamForming -1 1 0.5';
        'clutterRemoval -1 0';
        'calibDcRangeSig -1 0 -5 8 256';
        'extendedMaxVelocity -1 0';
        'lvdsStreamCfg -1 0 1 0';
        'compRangeBiasAndRxChanPhase 0.0 1 0 1 0 1 0 1 0 1 0 1 0 1 0 1 0 1 0 1 0 1 0 1 0';
        'measureRangeBiasAndRxChanPhase 0 1.0 0.1';
        cq_rx_sat_cmd;
        'CQSigImgMonitor 0 127 4';
        'analogMonitor 0 0';
        'aoaFovCfg -1 -90 90 -90 90';
        sprintf('cfarFovCfg -1 0 %.2f %.2f', cfg.range_gate_min, cfg.range_gate_max);
        'cfarFovCfg -1 1 -20.0 20.0';
        'calibData 0 0 0'
    };
end
