const _ANSI_ESCAPE_RE = r"\e(?:\[[0-9;?]*[ -/]*[@-~]|\][^\a\e]*(?:\a|\e\\))"
const _STACKTRACE_HEADER_RE = r"^(\s*)Stacktrace:\s*$"
const _FRAME_HEADER_RE = r"^\s*(?:([┌├└│╭╰])\s*)?\[(\d+)\]\s*(.*)$"
const _FRAME_LOC_RE = r"^\s*(?:[│└╰]\s*)?@\s*(.+)$"
const _FRAME_INLINE_SPLIT_RE = r"^(.*?)\s+@\s+(.+)$"
const _FRAME_MOD_LOC_RE = r"^(?:([A-Za-z_][A-Za-z0-9_.#]*)\s+)?(\S.*)$"
const _FRAME_REPEAT_RE = r"^\s*[│└╰]\s*[─-]*\s*repeat(?:ed|s)\s+(\d+)\s+times?\s*$"
const _FRAME_SIG_REPEAT_RE = r"\s+\(repeat(?:s|ed)\s+(\d+)\s+times?\)\s*$"
const _FRAME_OLD_REPEAT_RE = r"^\s*---\s*the last (?:(\d+) lines are|line is) repeated (\d+) more times?\s*---\s*$"
const _FRAME_HIDDEN_RE = r"^\s*…\s*\((\d+)\s+frames?\s+hidden\)\s*$"

mutable struct _ParsedFrame
    num::Int
    sig::String
    mod::Union{String, Nothing}
    raw_file::String
    line_suffix::String
    inlined::Bool
    count::Int
    end_num::Int
end

function _parse_loc_part(rhs::AbstractString)
    s = strip(rhs)
    count = 1
    rep_m = match(r"\s+\([×x](\d+)\)\s*$", s)
    if rep_m !== nothing
        count = parse(Int, rep_m.captures[1])
        s = strip(s[1:prevind(s, rep_m.offset)])
    end

    inlined = false
    inl_m = match(r"\s+\[inlined\]\s*$", s)
    if inl_m !== nothing
        inlined = true
        s = strip(s[1:prevind(s, inl_m.offset)])
    end

    mod = nothing
    loc = s
    ml = match(_FRAME_MOD_LOC_RE, s)
    if ml !== nothing
        mod = ml.captures[1] === nothing ? nothing : String(ml.captures[1])
        loc = strip(String(ml.captures[2]))
    end

    raw_file = String(loc)
    line_suffix = ""
    lm = match(r"^(.*?)((?::\d+){1,2})$", loc)
    if lm !== nothing && !isempty(lm.captures[1])
        raw_file = String(lm.captures[1])
        line_suffix = String(lm.captures[2])
    end

    return (; mod, raw_file, line_suffix, inlined, count)
end

function _strip_sig_repeat(sig::AbstractString)
    m = match(_FRAME_SIG_REPEAT_RE, sig)
    isnothing(m) && return String(sig), 1
    return String(strip(sig[1:prevind(sig, m.offset)])), parse(Int, m.captures[1])
end

function _strip_type_params(sig::AbstractString)
    out = IOBuffer()
    depth = 0
    for c in sig
        if c == '{'
            depth += 1
        elseif c == '}'
            depth = max(0, depth - 1)
        elseif depth == 0
            write(out, c)
        end
    end
    return replace(String(take!(out)), r"(?:\s+where\s*)+$" => "")
end

function _strip_signature_args(sig::AbstractString)
    s = _strip_type_params(sig)
    if startswith(s, '(')
        depth = 0
        for (i, c) in pairs(s)
            if c == '('
                depth += 1
            elseif c == ')'
                depth -= 1
                if depth == 0
                    return s[1:i]
                end
            end
        end
        return s
    end
    idx = findfirst('(', s)
    return idx === nothing ? s : s[1:prevind(s, idx)]
end

function _parse_trace_block(lines, i::Int)
    n = length(lines)
    frames = _ParsedFrame[]
    cycle_start = 0
    trailing_hidden = 0

    while i <= n
        l = lines[i]
        isempty(strip(l)) && break
        hm = match(_FRAME_HEADER_RE, l)
        if hm !== nothing
            box = hm.captures[1]
            num = parse(Int, hm.captures[2])
            rest = strip(String(hm.captures[3]))
            if box == "┌" || box == "╭"
                cycle_start = length(frames) + 1
            elseif box === nothing || box == "└" || box == "╰"
                cycle_start = 0
            end

            # Support single-line frames (`[1] sig @ Mod loc [inlined] (×N)`).
            im = match(_FRAME_INLINE_SPLIT_RE, rest)
            i += 1
            if im !== nothing
                sig, count = _strip_sig_repeat(strip(String(im.captures[1])))
                parsed = _parse_loc_part(im.captures[2])
            else
                sig, count = _strip_sig_repeat(rest)
                parsed = nothing
                while i <= n
                    lm = match(_FRAME_LOC_RE, lines[i])
                    lm === nothing && break
                    if parsed === nothing || isempty(parsed.raw_file)
                        parsed = _parse_loc_part(lm.captures[1])
                    end
                    i += 1
                end
            end
            if parsed === nothing
                push!(frames, _ParsedFrame(num, sig, nothing, "", "", false, count, num + count - 1))
            else
                frame_count = parsed.count > 1 ? parsed.count : count
                push!(
                    frames,
                    _ParsedFrame(
                        num, sig, parsed.mod, parsed.raw_file, parsed.line_suffix,
                        parsed.inlined, frame_count, num + frame_count - 1,
                    ),
                )
            end
            continue
        end

        rm = match(_FRAME_REPEAT_RE, l)
        if rm !== nothing
            rep_n = parse(Int, rm.captures[1])
            if !isempty(frames)
                start_idx = (cycle_start > 0 && cycle_start <= length(frames)) ? cycle_start : length(frames)
                cycle_len = length(frames) - start_idx + 1
                cycle_end = frames[start_idx].num + cycle_len * rep_n - 1
                for k in start_idx:length(frames)
                    frames[k].count = max(frames[k].count, rep_n)
                    frames[k].end_num = max(frames[k].end_num, cycle_end)
                end
            end
            cycle_start = 0
            i += 1
            continue
        end

        orm = match(_FRAME_OLD_REPEAT_RE, l)
        if orm !== nothing
            cycle_len = orm.captures[1] === nothing ? 1 : parse(Int, orm.captures[1])
            more_n = parse(Int, orm.captures[2])
            if !isempty(frames)
                start_idx = max(1, length(frames) - cycle_len + 1)
                actual_len = length(frames) - start_idx + 1
                cycle_end = frames[start_idx].num + actual_len * (frames[start_idx].count + more_n) - 1
                for k in start_idx:length(frames)
                    frames[k].count += more_n
                    frames[k].end_num = max(frames[k].end_num, cycle_end)
                end
            end
            cycle_start = 0
            i += 1
            continue
        end

        hd = match(_FRAME_HIDDEN_RE, l)
        if hd !== nothing
            trailing_hidden += parse(Int, hd.captures[1])
            i += 1
            continue
        end

        if occursin(r"^\s*[│└╰╭]", l)
            i += 1
        else
            break
        end
    end

    return frames, trailing_hidden, i
end

function _filter_parsed_frames(frames, trailing_hidden::Int, cfg::_PathConfig, opts::_Options)
    kept = Tuple{_ParsedFrame, String}[]
    kept_prio = _FramePriority[]
    total = trailing_hidden + (isempty(frames) ? 0 : frames[end].end_num)
    for (idx, fr) in enumerate(frames)
        compacted_file = _compact_path(fr.raw_file, cfg)
        priority = _frame_priority(fr.raw_file, cfg)
        if idx > 1 && !_should_keep_frame(fr.raw_file, fr.mod, priority == _Project, cfg, opts, compacted_file)
            continue
        end

        loc = string(compacted_file, fr.line_suffix)
        if !isempty(kept)
            prev_fr, prev_loc = kept[end]
            if prev_fr.end_num == prev_fr.num + prev_fr.count - 1 &&
                    fr.end_num == fr.num + fr.count - 1 &&
                    prev_fr.num + prev_fr.count == fr.num &&
                    prev_fr.sig == fr.sig && prev_fr.mod == fr.mod && prev_loc == loc
                prev_fr.count += fr.count
                prev_fr.end_num = fr.end_num
                continue
            end
        end
        push!(kept, (fr, loc))
        push!(kept_prio, priority)
    end

    _cap_kept_frames!(kept, kept_prio, opts.max_frames)
    return kept, total
end

function _render_parsed_trace!(out, kept, total::Int, indent::String, opts::_Options)
    prefix = string(indent, "  ")
    last_visible = 0
    idx_width = isempty(kept) ? 0 : ndigits(kept[end][1].num) + 2
    for (fr, loc) in kept
        sig = if opts.signatures === :none
            _strip_signature_args(fr.sig)
        elseif opts.signatures === :short
            _strip_type_params(fr.sig)
        else
            fr.sig
        end
        mod_str = fr.mod === nothing ? "" : fr.mod
        push!(out, _format_frame_line(prefix, fr.num, sig, mod_str, loc, fr.inlined, fr.count, idx_width))
        last_visible = fr.end_num
    end
    if total > last_visible
        push!(out, _format_hidden_line(prefix, total - last_visible))
    end
    return nothing
end

function _compact_text(raw_str::String, cfg::_PathConfig, opts::_Options)
    s = replace(replace(raw_str, _ANSI_ESCAPE_RE => ""), "\r\n" => "\n")
    lines = split(s, '\n')
    out = String[]

    i = 1
    n = length(lines)

    while i <= n
        line = lines[i]
        sh = match(_STACKTRACE_HEADER_RE, line)
        if sh !== nothing
            indent = String(sh.captures[1])
            push!(out, line)
            frames, trailing_hidden, i = _parse_trace_block(lines, i + 1)
            kept, total = _filter_parsed_frames(frames, trailing_hidden, cfg, opts)
            _render_parsed_trace!(out, kept, total, indent, opts)
            continue
        end

        push!(out, i == n && isempty(line) ? "" : _compact_paths_in_text(line, cfg))
        i += 1
    end

    return join(out, '\n')
end

"""
    compact_text(str; kwargs...) -> String

Compact already-rendered Julia error and stacktrace text (for example `Test.Error` strings
or captured subprocess output). See [`format_error`](@ref) for keyword options.
"""
function compact_text(str::AbstractString; kwargs...)
    opts, root = _options(kwargs, "compact_text")
    return _compact_text(String(str), _norm_path_config(root, homedir()), opts)
end
