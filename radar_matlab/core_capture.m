classdef core_capture < handle
    % DCA1000EVM UDP receiver with frame-aligned packet loss tracking.

    properties
        cfg
        port
        socket = []
        socket_backend = 'offline_replay'
        fid = -1
        is_recording = false
        decode_state = []
        frame_queue = {}
        loss_queue = logical([])
        session_id = ''
        epoch = 1
        frame_counter = 0
        lost_frames = 0
        t0_tic = uint64(0)
        t0_unix_s = 0
    end

    methods
        function obj = core_capture(cfg, save_bin_path, bind_socket)
            if nargin < 1 || isempty(cfg)
                cfg = core_cfg();
            end
            if nargin < 3 || isempty(bind_socket)
                bind_socket = true;
            end
            obj.cfg = cfg;
            obj.port = cfg.udp_data_port;
            obj.session_id = sprintf('iwr1843-%08x-%04x', ...
                randi([0, 2^32-1], 'uint32'), randi([0, 65535], 'uint32'));
            obj.t0_tic = tic;
            obj.t0_unix_s = posixtime(datetime('now', 'TimeZone', 'UTC'));

            if nargin >= 2 && ~isempty(save_bin_path)
                obj.fid = fopen(save_bin_path, 'wb', 'ieee-le');
                if obj.fid >= 0
                    obj.is_recording = true;
                    fprintf('[Capture] Recording raw UDP stream to %s\n', save_bin_path);
                else
                    warning('core_capture:RecordOpenFailed', 'Could not open %s for recording.', save_bin_path);
                end
            end

            if ~bind_socket
                return;
            end

            last_err = '';
            bound = false;
            if exist('udpport', 'file') == 2 || exist('udpport', 'class') == 8
                try
                    u = udpport("datagram", "IPV4", "LocalPort", obj.port, "EnablePortSharing", true);
                    u.Timeout = 0.03;
                    obj.socket = u;
                    obj.socket_backend = 'udpport';
                    bound = true;
                catch ME
                    try
                        stale = udpportfind("LocalPort", obj.port);
                        if ~isempty(stale), delete(stale); pause(0.05); end
                        u = udpport("datagram", "IPV4", "LocalPort", obj.port, "EnablePortSharing", true);
                        u.Timeout = 0.03;
                        obj.socket = u;
                        obj.socket_backend = 'udpport';
                        bound = true;
                    catch ME2
                        last_err = ME2.message;
                    end
                end
            end

            if ~bound && (exist('dsp.UDPReceiver', 'class') == 8 || exist('dsp.UDPReceiver', 'file') == 6)
                try
                    r = dsp.UDPReceiver( ...
                        'LocalIPPort', obj.port, ...
                        'MaximumMessageLength', 2048, ...
                        'ReceiveBufferSize', 8 * 1024 * 1024, ...
                        'MessageDataType', 'uint8');
                    setup(r);
                    obj.socket = r;
                    obj.socket_backend = 'dsp';
                    bound = true;
                catch ME_dsp
                    last_err = ME_dsp.message;
                end
            end

            if ~bound
                error('core_capture:BindFailed', 'Failed to bind UDP port %d: %s', obj.port, last_err);
            end
            fprintf('[Capture] UDP port %d ready (%s, layout=%s).\n', obj.port, obj.socket_backend, cfg.lvds_layout);
        end

        function ingest_packet(obj, packet)
            pkt = uint8(packet(:));
            if obj.fid >= 0
                fwrite(obj.fid, pkt, 'uint8');
            end
            [frames, losses, obj.decode_state] = core_decode_lvds(pkt, obj.cfg.frame_bytes, obj.decode_state);
            if obj.decode_state.epoch_reset
                obj.frame_queue = {};
                obj.loss_queue = logical([]);
                obj.epoch = obj.epoch + 1;
                obj.frame_counter = 0;
            end
            if ~isempty(frames)
                obj.frame_queue = [obj.frame_queue, frames];
                obj.loss_queue = [obj.loss_queue, losses];
                % Bound queued frames to prevent runaway memory if DSP stalls.
                max_q = 64;
                if numel(obj.frame_queue) > max_q
                    drop = numel(obj.frame_queue) - max_q;
                    obj.frame_queue(1:drop) = [];
                    obj.loss_queue(1:drop) = [];
                    obj.lost_frames = obj.lost_frames + drop;
                end
            end
        end

        function [full_chirp, avg_slice, status, meta] = read_frame(obj)
            full_chirp = complex(zeros(obj.cfg.n_adc, obj.cfg.n_rx, obj.cfg.n_tx, obj.cfg.n_loops, 'single'));
            avg_slice = complex(zeros(0, 0));
            status = 0;
            meta = struct();

            if ~isempty(obj.socket)
                obj.drain_socket();
                if isempty(obj.frame_queue)
                    deadline = tic;
                    while isempty(obj.frame_queue) && toc(deadline) < 0.04
                        if ~obj.drain_socket()
                            pause(0.001);
                        end
                    end
                end
            end

            if isempty(obj.frame_queue)
                return;
            end

            f_bytes = obj.frame_queue{1};
            had_loss = obj.loss_queue(1);
            obj.frame_queue(1) = [];
            obj.loss_queue(1) = [];

            [full_chirp, avg_slice, ok] = core_unpack_frame(f_bytes, obj.cfg);
            obj.frame_counter = obj.frame_counter + 1;
            mono_s = toc(obj.t0_tic);

            meta.session_id = obj.session_id;
            meta.epoch = obj.epoch;
            meta.frame_id = obj.frame_counter;
            meta.timestamp_s = mono_s;
            meta.unix_s = obj.t0_unix_s + mono_s;
            meta.lvds_layout = obj.cfg.lvds_layout;
            if ~ok
                obj.lost_frames = obj.lost_frames + 1;
                meta.capture_integrity = 'corrupt';
                status = -1;
            elseif had_loss
                obj.lost_frames = obj.lost_frames + 1;
                meta.capture_integrity = 'packet_loss';
                status = 1;
            else
                meta.capture_integrity = 'ok';
                status = 1;
            end
            meta.lost_frames = obj.lost_frames;
        end

        function drain_all(obj)
            if ~isempty(obj.socket)
                obj.drain_socket();
            end
        end

        function clear_buffer(obj)
            obj.frame_queue = {};
            obj.loss_queue = logical([]);
            obj.decode_state = [];
            obj.epoch = obj.epoch + 1;
            obj.frame_counter = 0;
        end

        function close(obj)
            if obj.fid >= 0
                fclose(obj.fid);
                obj.fid = -1;
                obj.is_recording = false;
            end
            if ~isempty(obj.socket)
                try
                    if strcmp(obj.socket_backend, 'udpport')
                        delete(obj.socket);
                    elseif strcmp(obj.socket_backend, 'dsp')
                        release(obj.socket);
                    end
                catch
                end
                obj.socket = [];
            end
        end

        function delete(obj)
            obj.close();
        end
    end

    methods (Access = private)
        function got_any = drain_socket(obj)
            got_any = false;
            max_pkts = 256;
            if strcmp(obj.socket_backend, 'udpport')
                try
                    for k = 1:max_pkts
                        if obj.socket.NumDatagramsAvailable <= 0, break; end
                        dg = read(obj.socket, 1, "uint8");
                        if ~isempty(dg.Data)
                            obj.ingest_packet(dg.Data);
                            got_any = true;
                        end
                    end
                catch
                end
            elseif strcmp(obj.socket_backend, 'dsp')
                try
                    for k = 1:max_pkts
                        raw = step(obj.socket);
                        if isempty(raw), break; end
                        obj.ingest_packet(raw);
                        got_any = true;
                    end
                catch
                end
            end
        end
    end
end
