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
    sig::String
    mod::Union{String, Nothing}
    raw_file::String
    line_suffix::String
    inlined::Bool
    count::Int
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

function _flush_omitted!(out::Vector{String}, err_omitted::Int, max_width)
    if err_omitted > 0
        noun = err_omitted == 1 ? "line" : "lines"
        push!(out, _truncate_line(string("  … (", err_omitted, " error ", noun, " omitted)"), max_width))
    end
    return 0
end

"""
    compact_text(str; max_frames=8, max_error_lines=15, max_width=160, signatures=:short,
                 root=pwd(), drop_modules=DEFAULT_DROP_MODULES, keep_modules=()) -> String

Compact rendered Julia error and stacktrace text (for example `Test.Error` strings
or captured subprocess output) using the same path contraction, module filtering, and frame
capping rules as `format_error`.
"""
function compact_text(
    str::AbstractString;
    max_frames = 8,
    max_error_lines = 15,
    max_width = 160,
    signatures = :short,
    root = pwd(),
    drop_modules = DEFAULT_DROP_MODULES,
    keep_modules = (),
)
    _validate_signatures(signatures)
    cfg = _norm_path_config(root, homedir())
    drop_mods = _norm_modules(drop_modules)
    keep_mods = _norm_modules(keep_modules)
    s = replace(replace(String(str), _ANSI_ESCAPE_RE => ""), "\r\n" => "\n")
    lines = split(s, '\n')
    out = String[]

    i = 1
    n = length(lines)
    err_lines = 0
    err_omitted = 0

    while i <= n
        line = lines[i]
        sh = match(_STACKTRACE_HEADER_RE, line)
        if sh !== nothing
            err_omitted = _flush_omitted!(out, err_omitted, max_width)
            indent = String(sh.captures[1])
            push!(out, line)
            i += 1

            frames = _ParsedFrame[]
            cycle_start = 0
            pre_hidden = 0

            while i <= n
                l = lines[i]
                isempty(strip(l)) && break
                hm = match(_FRAME_HEADER_RE, l)
                if hm !== nothing
                    box = hm.captures[1]
                    rest = strip(String(hm.captures[3]))
                    if box == "┌" || box == "╭"
                        cycle_start = length(frames) + 1
                    elseif box === nothing || box == "└" || box == "╰"
                        cycle_start = 0
                    end

                    # Support single-line frames (`[1] sig @ Mod loc [inlined] (×N)`).
                    im = match(_FRAME_INLINE_SPLIT_RE, rest)
                    if im !== nothing
                        sig, sig_count = _strip_sig_repeat(strip(String(im.captures[1])))
                        parsed = _parse_loc_part(im.captures[2])
                        count = parsed.count > 1 ? parsed.count : sig_count
                        push!(
                            frames,
                            _ParsedFrame(sig, parsed.mod, parsed.raw_file, parsed.line_suffix, parsed.inlined, count),
                        )
                        i += 1
                    else
                        sig, count = _strip_sig_repeat(rest)
                        mod = nothing
                        raw_file = ""
                        line_suffix = ""
                        inlined = false
                        i += 1
                        while i <= n
                            lm = match(_FRAME_LOC_RE, lines[i])
                            lm === nothing && break
                            if isempty(raw_file)
                                parsed = _parse_loc_part(lm.captures[1])
                                mod = parsed.mod
                                raw_file = parsed.raw_file
                                line_suffix = parsed.line_suffix
                                inlined = parsed.inlined
                                parsed.count > 1 && (count = parsed.count)
                            end
                            i += 1
                        end
                        push!(frames, _ParsedFrame(sig, mod, raw_file, line_suffix, inlined, count))
                    end
                    continue
                end

                rm = match(_FRAME_REPEAT_RE, l)
                if rm !== nothing
                    rep_n = parse(Int, rm.captures[1])
                    if !isempty(frames)
                        start_idx = (cycle_start > 0 && cycle_start <= length(frames)) ? cycle_start : length(frames)
                        for k in start_idx:length(frames)
                            frames[k].count = max(frames[k].count, rep_n)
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
                        for k in start_idx:length(frames)
                            frames[k].count += more_n
                        end
                    end
                    cycle_start = 0
                    i += 1
                    continue
                end

                hd = match(_FRAME_HIDDEN_RE, l)
                if hd !== nothing
                    pre_hidden += parse(Int, hd.captures[1])
                    i += 1
                    continue
                end

                if occursin(r"^\s*[│└╰╭]", l)
                    i += 1
                else
                    break
                end
            end

            kept = Tuple{_ParsedFrame, String}[]
            hidden = pre_hidden
            for (idx, fr) in enumerate(frames)
                compacted_file = _compact_path(fr.raw_file, cfg)
                is_under_root = _is_under_root(fr.raw_file, cfg)
                mod_name = fr.mod === nothing ? nothing : Symbol(last(split(fr.mod, '.')))
                root_mod = fr.mod === nothing ? _infer_root_mod_from_path(compacted_file, fr.raw_file, cfg) : Symbol(first(split(fr.mod, '.')))
                has_path_sep = occursin('/', fr.raw_file) || occursin('\\', fr.raw_file)

                keep = idx == 1 || _should_keep_frame(;
                    is_under_root,
                    mod_name,
                    root_mod,
                    has_path_sep,
                    drop_modules = drop_mods,
                    keep_modules = keep_mods,
                )
                if !keep
                    hidden += fr.count
                    continue
                end

                loc = string(compacted_file, fr.line_suffix)
                if !isempty(kept)
                    prev_fr, prev_loc = kept[end]
                    if prev_fr.sig == fr.sig && prev_fr.mod == fr.mod && prev_loc == loc
                        prev_fr.count += fr.count
                        continue
                    end
                end
                push!(kept, (fr, loc))
            end

            if max_frames >= 0 && length(kept) > max_frames
                for (fr, _) in kept[(max_frames + 1):end]
                    hidden += fr.count
                end
                resize!(kept, max_frames)
            end

            for (idx, (fr, loc)) in enumerate(kept)
                sig = if signatures === :none
                    _strip_signature_args(fr.sig)
                elseif signatures === :short
                    _strip_type_params(fr.sig)
                else
                    fr.sig
                end
                mod_part = fr.mod === nothing ? "" : string(fr.mod, " ")
                loc_part = isempty(loc) ? "" : string(" @ ", mod_part, loc)
                inlined_str = fr.inlined ? " [inlined]" : ""
                rep_str = fr.count > 1 ? string(" (×", fr.count, ")") : ""
                entry = string(indent, "  [", idx, "] ", sig, loc_part, inlined_str, rep_str)
                push!(out, _truncate_line(entry, max_width))
            end
            if hidden > 0
                noun = hidden == 1 ? "frame" : "frames"
                push!(out, _truncate_line(string(indent, "  … (", hidden, " ", noun, " hidden)"), max_width))
            end
            err_lines = 0
            continue
        end

        if i == n && isempty(line)
            err_omitted = _flush_omitted!(out, err_omitted, max_width)
            push!(out, "")
        else
            err_lines += 1
            if max_error_lines <= 0 || err_lines <= max_error_lines
                push!(out, _truncate_line(_compact_paths_in_text(line, cfg), max_width))
            else
                err_omitted += 1
            end
        end
        i += 1
    end

    _flush_omitted!(out, err_omitted, max_width)
    return join(out, '\n')
end
