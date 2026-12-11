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

const _NO_MODULES = Symbol[]

function _norm_modules(@nospecialize(mods))
    mods isa Module && return Symbol[nameof(mods)]
    mods isa Symbol && return Symbol[mods]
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

function _validate_signatures(signatures)
    if signatures !== :none && signatures !== :short && signatures !== :full
        throw(ArgumentError("signatures must be :none, :short, or :full, got $(repr(signatures))"))
    end
    return signatures
end

struct _Options
    max_frames::Int
    signatures::Symbol
    drop_modules::Vector{Symbol}
    keep_modules::Vector{Symbol}
end

const _OPTION_KEYS = (fieldnames(_Options)..., :root)

# Keep only explicit overrides for deferred rendering and nested testsets.
# Materialize module iterators here so validation cannot exhaust them.
function _overrides(@nospecialize(opts::NamedTuple), caller)
    for k in keys(opts)
        k in _OPTION_KEYS || throw(ArgumentError("unknown option :$k for $caller"))
    end
    haskey(opts, :signatures) && _validate_signatures(opts.signatures)
    if haskey(opts, :max_frames) && (!(opts.max_frames isa Integer) || opts.max_frames isa Bool)
        throw(ArgumentError("max_frames must be an Integer for $caller, got $(repr(opts.max_frames))"))
    end
    if haskey(opts, :root) && !(opts.root isa AbstractString)
        throw(ArgumentError("root must be an AbstractString for $caller, got $(repr(opts.root))"))
    end
    if haskey(opts, :drop_modules) && !(opts.drop_modules isa Vector{Symbol})
        opts = merge(opts, (; drop_modules = _norm_modules(opts.drop_modules)))
    end
    if haskey(opts, :keep_modules) && !(opts.keep_modules isa Vector{Symbol})
        opts = merge(opts, (; keep_modules = _norm_modules(opts.keep_modules)))
    end
    return opts
end

function _options(@nospecialize(kwargs), caller)
    kw = _overrides(NamedTuple(kwargs), caller)
    opts = _Options(
        get(kw, :max_frames, 8),
        get(kw, :signatures, :short),
        get(kw, :drop_modules, DEFAULT_DROP_MODULES),
        get(kw, :keep_modules, _NO_MODULES),
    )
    return opts, haskey(kw, :root) ? kw.root : pwd()
end

function _to_stacktrace(@nospecialize(bt))
    if isnothing(bt)
        return StackTraces.StackFrame[]
    elseif bt isa Vector{StackTraces.StackFrame}
        return filter(f -> !f.from_c, bt)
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

function _should_keep_frame(is_under_root, mod_name, root_mod, has_path_sep, opts)
    in_keep = !isempty(opts.keep_modules) && (
        (mod_name !== nothing && mod_name in opts.keep_modules) ||
        (root_mod !== nothing && root_mod in opts.keep_modules)
    )
    in_keep && return true

    if (mod_name !== nothing && mod_name in opts.drop_modules) ||
       (root_mod !== nothing && root_mod in opts.drop_modules)
        return false
    end

    if !isempty(opts.keep_modules)
        return is_under_root
    end

    is_under_root && return true
    root_mod !== nothing && return true

    # Frames without module info from bare Base/runtime filenames (e.g. broadcast.jl, simdloop.jl, none).
    return has_path_sep
end

function _keep_frame(frame::StackTraces.StackFrame, cfg::_PathConfig, opts::_Options)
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
    return _should_keep_frame(is_under_root, mod_name, root_mod, has_path_sep, opts)
end

function _filter_frames(st::Vector{StackTraces.StackFrame}, cfg::_PathConfig, opts::_Options)
    kept = Tuple{StackTraces.StackFrame, Int}[]
    n_hidden = 0

    for (idx, frame) in enumerate(st)
        is_kept = idx == 1 || _keep_frame(frame, cfg, opts)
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

    if opts.max_frames >= 0 && length(kept) > opts.max_frames
        for (_, cnt) in kept[(opts.max_frames + 1):end]
            n_hidden += cnt
        end
        resize!(kept, opts.max_frames)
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
function filter_stacktrace(@nospecialize(bt); kwargs...)
    haskey(kwargs, :signatures) && throw(ArgumentError("unknown option :signatures for filter_stacktrace"))
    opts, root = _options(kwargs, "filter_stacktrace")
    cfg = _norm_path_config(root, homedir())
    kept, _ = _filter_frames(_to_stacktrace(bt), cfg, opts)
    return [f for (f, _) in kept]
end
