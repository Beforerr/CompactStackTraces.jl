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

struct _ParsedFrame
    sig::String
    mod::Union{String, Nothing}
    file::String
    line_suffix::String
    inlined::Bool
end

_frame_module(frame::_ParsedFrame) = frame.mod
_same_frame(a::_ParsedFrame, b::_ParsedFrame) =
    a.sig == b.sig && a.mod == b.mod && a.file == b.file && a.line_suffix == b.line_suffix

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

    file = String(loc)
    line_suffix = ""
    lm = match(r"^(.*?)((?::\d+){1,2})$", loc)
    if lm !== nothing && !isempty(lm.captures[1])
        file = String(lm.captures[1])
        line_suffix = String(lm.captures[2])
    end

    return (; mod, file, line_suffix, inlined, count)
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

function _repeat_cycle!(frames, start, repeats; additional = false)
    checkbounds(Bool, frames, start) || return
    first = frames[start]
    total = additional ? first.count + repeats : repeats
    cycle_end = first.num + (length(frames) - start + 1) * total - 1
    for k in start:length(frames)
        run = frames[k]
        count = additional ? run.count + repeats : max(run.count, repeats)
        frames[k] = _FrameRun(run.frame, run.num, count, max(run.end_num, cycle_end))
    end
end

function _parse_trace_block(lines, i::Int)
    n = length(lines)
    frames = _FrameRun{_ParsedFrame}[]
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
                    if parsed === nothing || isempty(parsed.file)
                        parsed = _parse_loc_part(lm.captures[1])
                    end
                    i += 1
                end
            end
            if parsed === nothing
                frame = _ParsedFrame(sig, nothing, "", "", false)
            else
                parsed.count > 1 && (count = parsed.count)
                frame = _ParsedFrame(sig, parsed.mod, parsed.file, parsed.line_suffix, parsed.inlined)
            end
            push!(frames, _FrameRun(frame, num, count, num + count - 1))
            continue
        end

        rm = match(_FRAME_REPEAT_RE, l)
        if rm !== nothing
            start = 1 <= cycle_start <= length(frames) ? cycle_start : length(frames)
            _repeat_cycle!(frames, start, parse(Int, rm.captures[1]))
            cycle_start = 0
            i += 1
            continue
        end

        old = match(_FRAME_OLD_REPEAT_RE, l)
        if old !== nothing
            len = parse(Int, something(old.captures[1], "1"))
            start = max(1, length(frames) - len + 1)
            _repeat_cycle!(frames, start, parse(Int, old.captures[2]); additional = true)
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

    total = trailing_hidden + (isempty(frames) ? 0 : frames[end].end_num)
    return frames, total, i
end

function _frame_parts(frame::_ParsedFrame, cfg, signatures)
    sig = if signatures === :none
        _strip_signature_args(frame.sig)
    elseif signatures === :short
        _strip_type_params(frame.sig)
    else
        frame.sig
    end
    return sig, something(frame.mod, ""), string(_compact_path(frame.file, cfg), frame.line_suffix)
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
            frames, total, i = _parse_trace_block(lines, i + 1)
            kept = _select_frames(frames, cfg, opts)
            _render_trace(line -> push!(out, line), kept, total, indent * "  ", cfg, opts)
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
