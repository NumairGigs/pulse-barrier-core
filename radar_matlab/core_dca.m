classdef core_dca < handle
    % DCA1000EVM FPGA UDP command controller.

    properties
        ip
        port
        is_armed = false
        socket_backend = 'udpport'
        timeout_sec = 1.2
    end

    properties (Constant)
        CMD_RESET_FPGA     = uint16(hex2dec('0001'));
        CMD_CONFIG_FPGA    = uint16(hex2dec('0003'));
        CMD_START_RECORD   = uint16(hex2dec('0005'));
        CMD_STOP_RECORD    = uint16(hex2dec('0006'));
        CMD_SYSTEM_CONNECT = uint16(hex2dec('0009'));
        CMD_CONFIG_RECORD  = uint16(hex2dec('000B'));

        HEADER = uint8([hex2dec('5A'); hex2dec('A5')]);
        FOOTER = uint8([hex2dec('AA'); hex2dec('EE')]);
    end

    methods
        function obj = core_dca(cfg)
            if nargin < 1 || isempty(cfg)
                cfg = core_cfg();
            end
            obj.ip = cfg.dca_ip;
            obj.port = cfg.udp_config_port;
        end

        function ok = arm(obj)
            u = obj.create_udp_socket(obj.port, 1.2);
            if isempty(u)
                error('core_dca:BindFailed', ...
                    'Cannot bind UDP port %d. Close mmWave Studio or conflicting tools.', obj.port);
            end
            cleanup = onCleanup(@() obj.close_udp_socket(u));

            if ~obj.send_cmd(u, obj.CMD_SYSTEM_CONNECT, uint8([]))
                error('core_dca:ConnectFailed', ...
                    'DCA1000 connect failed at %s:%d. Check static IP 192.168.33.30, 5V power, and SW2.', ...
                    obj.ip, obj.port);
            end
            pause(0.05);

            payload_cfg = uint8([1; 2; 1; 2; 3; 30]);
            if ~obj.send_cmd(u, obj.CMD_CONFIG_FPGA, payload_cfg)
                error('core_dca:ConfigFpgaFailed', 'DCA1000 FPGA mode config rejected.');
            end
            pause(0.05);

            payload_rec = [typecast(uint16(1472), 'uint8')'; ...
                           typecast(uint16(25), 'uint8')'; ...
                           typecast(uint16(0), 'uint8')'];
            if ~obj.send_cmd(u, obj.CMD_CONFIG_RECORD, payload_rec)
                error('core_dca:ConfigRecordFailed', 'DCA1000 record config rejected.');
            end
            pause(0.05);

            if ~obj.send_cmd(u, obj.CMD_START_RECORD, uint8([]))
                error('core_dca:StartFailed', 'DCA1000 START_RECORD rejected.');
            end

            obj.is_armed = true;
            ok = true;
            fprintf('[DCA1000] FPGA armed (%s).\n', obj.socket_backend);
        end

        function ok = stop(obj)
            if ~obj.is_armed
                ok = true;
                return;
            end
            u = obj.create_udp_socket(obj.port, 0.8);
            if isempty(u)
                ok = false;
                return;
            end
            cleanup = onCleanup(@() obj.close_udp_socket(u));
            ok = obj.send_cmd(u, obj.CMD_STOP_RECORD, uint8([]));
            if ok
                obj.is_armed = false;
                fprintf('[DCA1000] Capture stopped.\n');
            end
        end

        function delete(obj)
            if obj.is_armed
                obj.stop();
            end
        end
    end

    methods (Access = private)
        function flush_rx(obj, u)
            if strcmp(obj.socket_backend, 'udpport')
                try
                    while u.NumDatagramsAvailable > 0
                        read(u, 1, "uint8");
                    end
                catch
                end
            elseif strcmp(obj.socket_backend, 'dsp')
                try
                    for k = 1:64
                        raw = step(u.rx);
                        if isempty(raw), break; end
                    end
                catch
                end
            end
        end

        function ok = send_cmd(obj, u, cmd_code, data_payload)
            cmd_bytes = typecast(uint16(cmd_code), 'uint8')';
            len_bytes = typecast(uint16(numel(data_payload)), 'uint8')';
            pkt = [obj.HEADER; cmd_bytes; len_bytes; uint8(data_payload(:)); obj.FOOTER];
            ok = false;

            obj.flush_rx(u);
            if strcmp(obj.socket_backend, 'udpport')
                try
                    write(u, uint8(pkt(:)'), "uint8", obj.ip, obj.port);
                    deadline = tic;
                    while toc(deadline) < obj.timeout_sec
                        if u.NumDatagramsAvailable >= 1
                            dg = read(u, 1, "uint8");
                            if obj.parse_ack(uint8(dg.Data(:)), cmd_code)
                                ok = true;
                                return;
                            end
                        else
                            pause(0.002);
                        end
                    end
                catch ME
                    fprintf(2, '[DCA1000] Cmd 0x%04X error: %s\n', cmd_code, ME.message);
                end
            elseif strcmp(obj.socket_backend, 'dsp')
                try
                    step(u.tx, uint8(pkt(:)'));
                    deadline = tic;
                    while toc(deadline) < obj.timeout_sec
                        raw = step(u.rx);
                        if ~isempty(raw)
                            if obj.parse_ack(uint8(raw(:)), cmd_code)
                                ok = true;
                                return;
                            end
                        else
                            pause(0.002);
                        end
                    end
                catch ME
                    fprintf(2, '[DCA1000] Cmd 0x%04X error: %s\n', cmd_code, ME.message);
                end
            end
        end

        function ok = parse_ack(obj, resp, expected_cmd)
            ok = false;
            h_idx = strfind(resp', obj.HEADER');
            if isempty(h_idx)
                return;
            end
            s = h_idx(1);
            if numel(resp) >= s + 7 && isequal(resp(s+6:s+7), obj.FOOTER)
                resp_cmd = typecast(resp(s+2:s+3), 'uint16');
                status = typecast(resp(s+4:s+5), 'uint16');
                ok = (status == 0) && (resp_cmd == expected_cmd);
            end
        end

        function u = create_udp_socket(obj, port, timeout_sec)
            obj.timeout_sec = timeout_sec;
            u = [];
            if exist('udpport', 'file') == 2 || exist('udpport', 'class') == 8
                try
                    u = udpport("datagram", "IPV4", "LocalPort", port, "EnablePortSharing", true);
                    u.Timeout = timeout_sec;
                    obj.socket_backend = 'udpport';
                    return;
                catch
                    try
                        stale = udpportfind("LocalPort", port);
                        if ~isempty(stale), delete(stale); pause(0.05); end
                        u = udpport("datagram", "IPV4", "LocalPort", port, "EnablePortSharing", true);
                        u.Timeout = timeout_sec;
                        obj.socket_backend = 'udpport';
                        return;
                    catch
                    end
                end
            end
            if (exist('dsp.UDPReceiver', 'class') == 8 || exist('dsp.UDPReceiver', 'file') == 6) && ...
               (exist('dsp.UDPSender', 'class') == 8 || exist('dsp.UDPSender', 'file') == 6)
                rx = [];
                try
                    rx = dsp.UDPReceiver('LocalIPPort', port, 'MaximumMessageLength', 1024, 'MessageDataType', 'uint8');
                    setup(rx);
                    tx = dsp.UDPSender('RemoteIPAddress', obj.ip, 'RemoteIPPort', port);
                    u = struct('rx', rx, 'tx', tx);
                    obj.socket_backend = 'dsp';
                catch
                    try
                        if ~isempty(rx), release(rx); end
                    catch
                    end
                    u = [];
                end
            end
        end

        function close_udp_socket(obj, u)
            if isempty(u), return; end
            try
                if strcmp(obj.socket_backend, 'udpport')
                    delete(u);
                elseif strcmp(obj.socket_backend, 'dsp')
                    if isfield(u, 'tx'), release(u.tx); end
                    if isfield(u, 'rx'), release(u.rx); end
                end
            catch
            end
        end
    end
end
