function [frame_bytes_cell, loss_flags, state] = core_decode_lvds(packet_bytes, frame_bytes, state)
% Reassemble DCA1000 UDP packets into exact byte-offset aligned raw frames.
% Tracks byte-range gaps so multi-frame zero-fill spills taint every affected frame.

    if nargin < 3 || isempty(state)
        state = init_state();
    end
    state.epoch_reset = false;
    frame_bytes_cell = {};
    loss_flags = logical([]);

    if isempty(packet_bytes)
        return;
    end
    pkt = uint8(packet_bytes(:));
    HEADER_BYTES = 10;
    if numel(pkt) <= HEADER_BYTES
        return;
    end

    seq_num = typecast(pkt(1:4), 'uint32');
    byte_offset = typecast([pkt(5:10); uint8([0; 0])], 'uint64');
    payload = pkt(HEADER_BYTES + 1 : end);
    state.packets_received = state.packets_received + 1;

    max_zero_fill = max(uint64(131072), uint64(2) * uint64(frame_bytes));

    if state.initialized
        if byte_offset == 0 && seq_num <= 2 && state.expected_offset > 0
            state = reset_stream(state, true);
        elseif byte_offset < state.expected_offset
            % Ignore late or duplicate packets to preserve frame phase.
            state.packets_out_of_order = state.packets_out_of_order + 1;
            return;
        elseif byte_offset > state.expected_offset
            % Unsigned modular sequence delta avoids uint32 saturation at 2^32 - 1.
            seq_delta = mod(double(seq_num) - double(state.expected_seq), 4294967296.0);
            diff_bytes = byte_offset - state.expected_offset;
            state.packets_dropped = state.packets_dropped + max(1, round(seq_delta));
            state.discontinuities = state.discontinuities + 1;

            if state.aligned && diff_bytes <= max_zero_fill
                gap_start = state.expected_offset;
                gap_end = byte_offset;
                state.byte_buffer = [state.byte_buffer; zeros(double(diff_bytes), 1, 'uint8')];
                state.gap_ranges(end + 1, :) = [gap_start, gap_end]; %#ok<AGROW>
            elseif state.aligned
                % Realign on a fresh epoch when a drop exceeds the zero-fill window.
                state = reset_stream(state, true);
            else
                state.byte_buffer = uint8([]);
                state.gap_ranges = uint64(zeros(0, 2));
            end
        end
    else
        state.initialized = true;
    end

    state.expected_seq = uint32(mod(double(seq_num) + 1.0, 4294967296.0));
    state.expected_offset = byte_offset + uint64(numel(payload));

    if ~state.aligned
        rem_b = mod(byte_offset, uint64(frame_bytes));
        if rem_b == 0
            skip_b = uint64(0);
        else
            skip_b = uint64(frame_bytes) - rem_b;
        end
        if skip_b == 0
            state.aligned = true;
            state.buf_start_offset = byte_offset;
        elseif skip_b < uint64(numel(payload))
            payload = payload(double(skip_b) + 1 : end);
            state.aligned = true;
            state.buf_start_offset = byte_offset + skip_b;
        else
            return;
        end
    end

    state.byte_buffer = [state.byte_buffer; payload];
    n_frames = floor(numel(state.byte_buffer) / frame_bytes);
    if n_frames == 0
        return;
    end

    frame_bytes_cell = cell(1, n_frames);
    loss_flags = false(1, n_frames);
    fb_u64 = uint64(frame_bytes);
    for k = 1:n_frames
        i0 = (k - 1) * frame_bytes + 1;
        i1 = k * frame_bytes;
        frame_bytes_cell{k} = state.byte_buffer(i0:i1);

        f_start = state.buf_start_offset + uint64((k - 1) * frame_bytes);
        f_end = f_start + fb_u64;
        if ~isempty(state.gap_ranges)
            overlaps = any(state.gap_ranges(:, 1) < f_end & state.gap_ranges(:, 2) > f_start);
            loss_flags(k) = overlaps;
        end
    end

    consumed = n_frames * frame_bytes;
    if consumed == numel(state.byte_buffer)
        state.byte_buffer = uint8([]);
    else
        state.byte_buffer = state.byte_buffer(consumed + 1 : end);
    end
    state.buf_start_offset = state.buf_start_offset + uint64(n_frames) * fb_u64;

    if ~isempty(state.gap_ranges)
        keep = state.gap_ranges(:, 2) > state.buf_start_offset;
        state.gap_ranges = state.gap_ranges(keep, :);
    end
end

function st = init_state()
    st = struct( ...
        'byte_buffer', uint8([]), ...
        'gap_ranges', uint64(zeros(0, 2)), ...
        'buf_start_offset', uint64(0), ...
        'expected_seq', uint32(0), ...
        'expected_offset', uint64(0), ...
        'packets_received', 0, ...
        'packets_dropped', 0, ...
        'packets_out_of_order', 0, ...
        'discontinuities', 0, ...
        'frame_resyncs', 0, ...
        'epoch_reset', false, ...
        'initialized', false, ...
        'aligned', false);
end

function st = reset_stream(st, count_resync)
    st.byte_buffer = uint8([]);
    st.gap_ranges = uint64(zeros(0, 2));
    st.buf_start_offset = uint64(0);
    st.aligned = false;
    if count_resync
        st.frame_resyncs = st.frame_resyncs + 1;
        st.epoch_reset = true;
    end
end
