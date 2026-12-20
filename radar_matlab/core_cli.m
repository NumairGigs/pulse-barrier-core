classdef core_cli < handle
    % Serial CLI controller for TI IWR1843BOOST with XDS110 port auto-detection.

    properties
        port = ''
        baudrate = 115200
        device = []
        is_connected = false
    end

    methods
        function obj = core_cli(com_port, baudrate)
            if nargin >= 1 && ~isempty(com_port)
                obj.port = char(strtrim(string(com_port)));
            end
            if nargin >= 2 && ~isempty(baudrate)
                obj.baudrate = double(baudrate);
            end
        end

        function connect(obj)
            if obj.is_connected && ~isempty(obj.device)
                return;
            end
            if isempty(obj.port)
                obj.port = core_cli.resolve_xds110_port();
            end

            try
                existing = serialportfind("Port", obj.port);
                if ~isempty(existing)
                    delete(existing);
                    pause(0.15);
                end
            catch
            end

            try
                s = serialport(obj.port, obj.baudrate, "Timeout", 1.0);
                configureTerminator(s, "LF");
                setRTS(s, true);
                setDTR(s, true);
                flush(s);
                obj.device = s;
                obj.is_connected = true;
                fprintf('[CLI] Connected to %s @ %d baud.\n', obj.port, obj.baudrate);
            catch ME
                obj.is_connected = false;
                avail = core_cli.list_available_ports();
                error('core_cli:OpenFailed', ...
                    'Cannot open %s: %s\nAvailable ports: [%s]', obj.port, ME.message, avail);
            end
        end

        function [resp, got_ack] = send_command(obj, cmd_str)
            if ~obj.is_connected || isempty(obj.device)
                error('core_cli:NotConnected', 'Serial port is not connected.');
            end
            cmd_str = char(strtrim(cmd_str));
            if isempty(cmd_str) || startsWith(cmd_str, '%')
                resp = '';
                got_ack = true;
                return;
            end

            flush(obj.device, "input");
            writeline(obj.device, cmd_str);

            resp = '';
            deadline = tic;
            has_done = false;
            has_error = false;
            while toc(deadline) < 1.2
                if obj.device.NumBytesAvailable > 0
                    chars = char(read(obj.device, obj.device.NumBytesAvailable, "char"));
                    resp = [resp, chars]; %#ok<AGROW>
                    if contains(resp, 'Done')
                        has_done = true;
                        break;
                    end
                    if strcmp(cmd_str, 'sensorStop') && contains(lower(resp), 'ignored')
                        has_done = true;
                        break;
                    end
                    if contains(lower(resp), 'error') || contains(lower(resp), 'not recognized')
                        has_error = true;
                        break;
                    end
                end
                pause(0.01);
            end

            got_ack = has_done;
            if has_error && ~strcmp(cmd_str, 'sensorStop')
                error('core_cli:CommandRejected', 'Radar rejected "%s": %s', cmd_str, strtrim(resp));
            end
        end

        function alive = check_alive(obj)
            [~, ok_stop] = obj.send_command('sensorStop');
            if ok_stop
                alive = true;
                return;
            end
            [~, ok_ver] = obj.send_command('version');
            alive = ok_ver;
        end

        function ok = upload_config(obj, commands)
            if ~obj.check_alive()
                fprintf(2, '[CLI] Radar MCU did not respond on %s. Check 5V radar power.\n', obj.port);
                ok = false;
                return;
            end

            % Include adcbufCfg and lvdsStreamCfg so rejected raw-LVDS commands fail fast.
            critical = {'flushCfg', 'dfeDataOutputMode', 'channelCfg', 'adcCfg', ...
                        'adcbufCfg', 'profileCfg', 'chirpCfg', 'frameCfg', 'lvdsStreamCfg'};
            acks = 0;
            crit_fail = 0;
            for i = 1:numel(commands)
                cmd = strtrim(commands{i});
                if isempty(cmd) || startsWith(cmd, '%')
                    continue;
                end
                tok = strtok(cmd);
                is_crit = any(strcmp(tok, critical));
                try
                    [~, got_ack] = obj.send_command(cmd);
                    if got_ack
                        acks = acks + 1;
                    elseif is_crit
                        crit_fail = crit_fail + 1;
                        fprintf(2, '[CLI] Missing ACK for critical command: %s\n', cmd);
                    else
                        fprintf('[CLI] No Done for optional command: %s\n', cmd);
                    end
                catch ME
                    if is_crit
                        crit_fail = crit_fail + 1;
                        fprintf(2, '[CLI] FAIL %s: %s\n', cmd, strtrim(ME.message));
                    else
                        fprintf('[CLI] WARN %s: %s\n', cmd, strtrim(ME.message));
                    end
                end
                pause(0.02);
            end

            ok = (acks > 0 && crit_fail == 0);
            if ok
                fprintf('[CLI] Config uploaded (%d ACKs).\n', acks);
            else
                fprintf(2, '[CLI] Config upload FAILED (%d ACKs, %d critical errors).\n', acks, crit_fail);
            end
        end

        function start_sensor(obj)
            got_ack = false;
            try
                [~, got_ack] = obj.send_command('sensorStart');
            catch
                [~, got_ack] = obj.send_command('sensorStart 0');
            end
            if ~got_ack
                [~, got_ack] = obj.send_command('sensorStart 0');
            end
            if ~got_ack
                error('core_cli:StartFailed', 'sensorStart was not acknowledged on %s.', obj.port);
            end
            fprintf('[CLI] Sensor streaming started.\n');
        end

        function stop_sensor(obj)
            if obj.is_connected && ~isempty(obj.device)
                try
                    obj.send_command('sensorStop');
                catch
                end
            end
        end

        function close(obj)
            if obj.is_connected && ~isempty(obj.device)
                obj.stop_sensor();
                try
                    delete(obj.device);
                catch
                end
                obj.device = [];
                obj.is_connected = false;
            end
        end

        function delete(obj)
            obj.close();
        end
    end

    methods (Static)
        function port = resolve_xds110_port()
            port = '';
            if ispc
                cmd = ['powershell -NoProfile -Command ', ...
                    '"Get-CimInstance Win32_PnPEntity | ', ...
                    'Where-Object { $_.Name -match ''XDS110.*(Application|User).*UART'' } | ', ...
                    'ForEach-Object { if ($_.Name -match ''(COM\d+)'') { $Matches[1] } }"'];
                [rc, out] = system(cmd);
                if rc == 0
                    lines = strtrim(splitlines(string(out)));
                    lines = lines(strlength(lines) > 0);
                    if numel(lines) == 1
                        port = char(lines(1));
                        fprintf('[CLI] Auto-detected XDS110 User UART: %s\n', port);
                        return;
                    end
                end
            end

            avail_list = core_cli.list_available_ports();
            fprintf('\nAvailable serial ports: [%s]\n', avail_list);
            raw = strtrim(input('Enter XDS110 User UART port (e.g. COM4 or /dev/ttyACM0): ', 's'));
            if isempty(raw)
                error('core_cli:NoPortSelected', 'No serial port provided.');
            end
            port = char(raw);
        end

        function out = list_available_ports()
            out = '';
            try
                pl = serialportlist("available");
                if ~isempty(pl)
                    out = char(strjoin(string(pl), ', '));
                end
            catch
            end
        end
    end
end
