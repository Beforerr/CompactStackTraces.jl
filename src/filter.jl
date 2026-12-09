const DEFAULT_DROP_MODULES = (
    :Core,
    :Base,
    :Test,
    :TestItemRunner,
    :TestRunner,
    :REPL,
    :Pkg,
    :VSCodeServer,
    :CompactStackTraces,
)

function _to_stacktrace(bt, drop_c::Bool)
    if bt isa Vector{StackTraces.StackFrame}
        return drop_c ? filter(f -> !f.from_c, bt) : bt
    elseif bt isa Base.ExceptionStack
        isempty(bt) && return StackTraces.StackFrame[]
        return _to_stacktrace(bt[end].backtrace, drop_c)
    else
        return StackTraces.stacktrace(bt, !drop_c)
    end
end

function _frame_module(frame::StackTraces.StackFrame)
    linfo = frame.linfo
    if linfo isa Core.MethodInstance
        def = linfo.def
        return def isa Module ? def : def.module
    elseif linfo isa Method
        return linfo.module
    end
    return nothing
end

function _root_module_name(m::Union{Module, Nothing})
    m === nothing && return nothing
    return nameof(Base.moduleroot(m))
end

function _same_frame(a::StackTraces.StackFrame, b::StackTraces.StackFrame)
    return a.func === b.func && a.file === b.file && a.line == b.line
end

function _should_keep_frame(;
    is_under_root,
    inlined,
    mod_name,
    root_mod,
    has_path_sep,
    drop_modules,
    keep_modules,
    drop_inlined,
)
    drop_inlined && inlined && return false

    in_keep = !isempty(keep_modules) && (
        (mod_name !== nothing && mod_name in keep_modules) ||
        (root_mod !== nothing && root_mod in keep_modules)
    )
    in_keep && return true

    if root_mod !== nothing && root_mod in drop_modules
        return false
    end

    if !isempty(keep_modules)
        return is_under_root
    end

    is_under_root && return true
    root_mod !== nothing && return true

    # Frames without module info from bare Base/runtime filenames (e.g. broadcast.jl, simdloop.jl, none).
    return has_path_sep
end

function _keep_frame(
    frame::StackTraces.StackFrame;
    cfg::_PathConfig,
    drop_modules,
    keep_modules,
    drop_inlined,
)
    is_under_root = _is_under_root(frame.file, cfg)
    m = _frame_module(frame)
    mod_name = m === nothing ? nothing : nameof(m)
    root_mod = _root_module_name(m)
    fstr = string(frame.file)
    if root_mod === nothing
        loc = _compact_path(fstr, cfg)
        root_mod = _infer_root_mod_from_path(loc, fstr, cfg)
    end
    has_path_sep = occursin('/', fstr) || occursin('\\', fstr)
    return _should_keep_frame(;
        is_under_root,
        inlined = frame.inlined,
        mod_name,
        root_mod,
        has_path_sep,
        drop_modules,
        keep_modules,
        drop_inlined,
    )
end

function _filter_frames(
    bt;
    max_frames = 8,
    root = pwd(),
    home = homedir(),
    cfg = _norm_path_config(root, home),
    drop_modules = DEFAULT_DROP_MODULES,
    keep_modules = (),
    keep_boundary = true,
    drop_inlined = false,
    drop_c = true,
    collapse_repeats = true,
)
    st = _to_stacktrace(bt, drop_c)
    kept = Tuple{StackTraces.StackFrame, Int}[]
    n_hidden = 0

    for (idx, frame) in enumerate(st)
        is_kept = (keep_boundary && idx == 1) || _keep_frame(
            frame;
            cfg,
            drop_modules,
            keep_modules,
            drop_inlined,
        )
        if !is_kept
            n_hidden += 1
            continue
        end
        if collapse_repeats && !isempty(kept) && _same_frame(kept[end][1], frame)
            kept[end] = (kept[end][1], kept[end][2] + 1)
        else
            push!(kept, (frame, 1))
        end
    end

    if max_frames >= 0 && length(kept) > max_frames
        for (_, cnt) in kept[(max_frames + 1):end]
            n_hidden += cnt
        end
        resize!(kept, max_frames)
    end

    return kept, n_hidden
end

"""
    filter_stacktrace(bt; kwargs...) -> Vector{StackTraces.StackFrame}

Filter a raw `backtrace()`, `StackTrace`, or `Base.ExceptionStack` to the frames most
relevant to user code.

# Keyword Arguments
- `max_frames = 8`: maximum frames to retain (`< 0` for unlimited).
- `root = pwd()`: files under `root` are always kept.
- `home = homedir()`: home directory used to expand leading `~` in paths.
- `drop_modules = DEFAULT_DROP_MODULES`: root module names (`Symbol`) to exclude.
- `keep_modules = ()`: if non-empty, only keep frames under `root` or these modules.
- `keep_boundary = true`: always retain the first non-C frame (the throw site).
- `drop_inlined = false`: omit inlined frames.
- `drop_c = true`: omit C frames.
- `collapse_repeats = true`: collapse consecutive identical frames (recursion).
"""
function filter_stacktrace(bt; kwargs...)
    kept, _ = _filter_frames(bt; kwargs...)
    return [f for (f, _) in kept]
end
