"""
    DEFAULT_DROP_MODULES::Vector{Symbol}

Mutable list of module names excluded by default from filtered stacktraces.
"""
const DEFAULT_DROP_MODULES = Symbol[
    :Core,
    :Compiler,
    :Base,
    :Test,
    :TestItemRunner,
    :TestRunner,
    :REPL,
    :Pkg,
    :VSCodeServer,
    :CompactStackTraces,
]

const _OPTION_KEYS = (
    :max_frames,
    :signatures,
    :root,
    :drop_modules,
    :keep_modules,
)

function _norm_modules(mods)
    mods isa Module && return (nameof(mods),)
    mods isa Symbol && return (mods,)
    all(x -> x isa Symbol, mods) && return mods
    out = Symbol[]
    for m in mods
        if m isa Module
            push!(out, nameof(m))
        elseif m isa Symbol
            push!(out, m)
        else
            throw(ArgumentError("module entry must be Symbol or Module, got $(repr(m))"))
        end
    end
    return out
end

function _to_stacktrace(bt)
    if isnothing(bt)
        return StackTraces.StackFrame[]
    elseif bt isa AbstractVector{StackTraces.StackFrame}
        return StackTraces.StackFrame[f for f in bt if !f.from_c]
    elseif bt isa Base.ExceptionStack
        isempty(bt) && return StackTraces.StackFrame[]
        return _to_stacktrace(bt[end].backtrace)
    else
        return StackTraces.stacktrace(bt, false)
    end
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
    mod_name,
    root_mod,
    has_path_sep,
    drop_modules,
    keep_modules,
)
    in_keep = !isempty(keep_modules) && (
        (mod_name !== nothing && mod_name in keep_modules) ||
        (root_mod !== nothing && root_mod in keep_modules)
    )
    in_keep && return true

    if (mod_name !== nothing && mod_name in drop_modules) ||
       (root_mod !== nothing && root_mod in drop_modules)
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
)
    is_under_root = _is_under_root(frame.file, cfg)
    m = Base.parentmodule(frame)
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
        mod_name,
        root_mod,
        has_path_sep,
        drop_modules,
        keep_modules,
    )
end

function _filter_frames(
    bt;
    max_frames = 8,
    root = pwd(),
    cfg = _norm_path_config(root, homedir()),
    drop_modules = DEFAULT_DROP_MODULES,
    keep_modules = (),
)
    st = _to_stacktrace(bt)
    drop_mods = _norm_modules(drop_modules)
    keep_mods = _norm_modules(keep_modules)
    kept = Tuple{StackTraces.StackFrame, Int}[]
    n_hidden = 0

    for (idx, frame) in enumerate(st)
        is_kept = idx == 1 || _keep_frame(
            frame;
            cfg,
            drop_modules = drop_mods,
            keep_modules = keep_mods,
        )
        if !is_kept
            n_hidden += 1
            continue
        end
        if !isempty(kept) && _same_frame(kept[end][1], frame)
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
relevant to user code, dropping C frames and collapsing consecutive identical frames.

# Keyword Arguments
- `max_frames = 8`: maximum frames to retain (`< 0` for unlimited).
- `root = pwd()`: files under `root` are kept unless excluded by `drop_modules`.
- `drop_modules = DEFAULT_DROP_MODULES`: module names (`Symbol` or `Module`) to exclude (matches root or leaf module).
- `keep_modules = ()`: if non-empty, only keep frames under `root` or these modules (`Symbol` or `Module`).
"""
function filter_stacktrace(bt; kwargs...)
    kept, _ = _filter_frames(bt; kwargs...)
    return [f for (f, _) in kept]
end
