function [full_chirp, avg_slice, valid] = core_unpack_frame(frame_bytes, cfg, layout_override)
% Unpack one aligned raw DCA1000 frame into [n_adc, n_rx, n_tx, n_loops] complex single.
% Supports:
%   'non_interleaved_qi' : TI xWR18xx SDK 3.x default (adcbufCfg -1 0 1 1 1, Q then I per RX block)
%   'non_interleaved_iq' : Non-interleaved with SampleSwap=0 (I then Q per RX block)
%   'interleaved_legacy' : TI xWR12/14xx 2-lane sample-interleaved [RX0_I,RX1_I,RX0_Q,RX1_Q,RX2_I,RX3_I,RX2_Q,RX3_Q]

    n_adc = cfg.n_adc;
    n_rx = cfg.n_rx;
    n_tx = cfg.n_tx;
    n_loops = cfg.n_loops;
    layout = cfg.lvds_layout;
    if nargin >= 3 && ~isempty(layout_override)
        layout = lower(strtrim(char(layout_override)));
    end

    full_chirp = complex(zeros(n_adc, n_rx, n_tx, n_loops, 'single'));
    avg_slice = complex(zeros(n_tx * n_rx, n_adc));
    valid = false;

    expected_bytes = n_adc * n_rx * n_tx * n_loops * 4;
    if isempty(frame_bytes)
        return;
    end
    if isa(frame_bytes, 'uint8')
        if numel(frame_bytes) ~= expected_bytes
            return;
        end
        words = typecast(frame_bytes(:), 'int16');
    elseif isa(frame_bytes, 'int16')
        if numel(frame_bytes) ~= expected_bytes / 2
            return;
        end
        words = frame_bytes(:);
    else
        error('core_unpack_frame:BadType', 'Expected uint8 frame bytes or int16 words.');
    end

    w = double(words);
    switch layout
        case 'non_interleaved_qi'
            % Per chirp (tx, loop): RX0 block [Q0,I0,...], RX1 block, RX2 block, RX3 block.
            blk = reshape(w, [2, n_adc, n_rx, n_tx, n_loops]);
            full_chirp = single(complex(squeeze(blk(2, :, :, :, :)), squeeze(blk(1, :, :, :, :))));
        case 'non_interleaved_iq'
            blk = reshape(w, [2, n_adc, n_rx, n_tx, n_loops]);
            full_chirp = single(complex(squeeze(blk(1, :, :, :, :)), squeeze(blk(2, :, :, :, :))));
        case 'interleaved_legacy'
            if n_rx ~= 4
                error('core_unpack_frame:UnsupportedRx', 'interleaved_legacy requires n_rx=4.');
            end
            n_samp = n_adc * n_tx * n_loops;
            w_mat = reshape(w, 8, n_samp);
            rf = complex(zeros(n_samp, 4));
            rf(:, 1) = complex(w_mat(1, :), w_mat(3, :)).';
            rf(:, 2) = complex(w_mat(2, :), w_mat(4, :)).';
            rf(:, 3) = complex(w_mat(5, :), w_mat(7, :)).';
            rf(:, 4) = complex(w_mat(6, :), w_mat(8, :)).';
            full_chirp = single(permute(reshape(rf, [n_adc, n_tx, n_loops, n_rx]), [1, 4, 2, 3]));
        otherwise
            error('core_unpack_frame:InvalidLayout', 'Unknown layout "%s".', layout);
    end

    if ~all(isfinite(full_chirp(:))) || max(abs(full_chirp(:))) <= 0
        full_chirp(:) = 0;
        return;
    end
    rx_flat = reshape(full_chirp, n_adc, []);
    if all(max(abs(diff(rx_flat, 1, 1)), [], 1) == 0)
        full_chirp(:) = 0;
        return;
    end

    % Virtual-array chirp average ordered TX1 (RX1..4) then TX3 (RX1..4).
    avg_mat = mean(double(full_chirp), 4);
    for ti = 1:n_tx
        r0 = (ti - 1) * n_rx + 1;
        avg_slice(r0 : r0 + n_rx - 1, :) = avg_mat(:, :, ti).';
    end
    valid = true;
end
