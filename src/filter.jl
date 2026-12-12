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
    max_frames::Union{Int, Nothing}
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
    cap = get(opts, :max_frames, nothing)
    if !isnothing(cap) && (!(cap isa Integer) || cap isa Bool || cap < 0)
        throw(ArgumentError("max_frames must be a non-negative Integer or nothing for $caller, got $(repr(cap))"))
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

function _same_frame(a::StackTraces.StackFrame, b::StackTraces.StackFrame)
    return a.func === b.func && a.file === b.file && a.line == b.line
end

const _INTERACTIVE_FILE_RE = r"^(?:REPL|In)\[\d+\]$"

# Declaration order determines which frames survive a cap.
@enum _FramePriority::UInt8 _ThrowSite _Project _Dev _Boundary _Other

_is_interactive_file(s) = occursin(_INTERACTIVE_FILE_RE, s)

function _frame_priority(file, cfg)
    s = replace(file, '\\' => '/')
    expanded = _expand_tilde(s, cfg)
    (_is_interactive_file(s) || _is_under_root(s, expanded, cfg)) && return _Project
    _is_depot_dev_path(expanded, cfg) && return _Dev
    return _Other
end

function _should_keep_frame(file, mod, is_project, cfg, opts, loc = nothing)
    if mod isa Module
        mod_name = nameof(mod)
        root_mod = nameof(Base.moduleroot(mod))
    elseif mod === nothing
        mod_name = nothing
        loc === nothing && (loc = _compact_path(file, cfg))
        root_mod = _infer_root_mod_from_path(loc, file, cfg)
    else
        parts = split(mod, '.')
        mod_name = Symbol(last(parts))
        root_mod = Symbol(first(parts))
    end

    (mod_name in opts.keep_modules || root_mod in opts.keep_modules) && return true
    (mod_name in opts.drop_modules || root_mod in opts.drop_modules) && return false
    is_project && return true
    isempty(opts.keep_modules) || return false

    # Bare runtime filenames such as broadcast.jl have no module or path prefix.
    return root_mod !== nothing || occursin('/', file) || occursin('\\', file)
end

# Rank the call immediately above a user frame ahead of other dependencies.
# Select by tier, then compact in call order.
function _cap_kept_frames!(kept, priority, max_frames, count_fn)
    n = length(kept)
    (isnothing(max_frames) || n <= max_frames) && return 0
    if max_frames == 0
        hidden = sum(count_fn, kept; init = 0)
        empty!(kept)
        return hidden
    end

    priority[1] = _ThrowSite
    for i in 2:n
        if priority[i] in (_Project, _Dev) && priority[i - 1] == _Other
            priority[i - 1] = _Boundary
        end
    end
    selected = falses(n)
    remaining = max_frames
    for tier in instances(_FramePriority)
        remaining == 0 && break
        for i in eachindex(priority)
            remaining == 0 && break
            priority[i] == tier || continue
            selected[i] = true
            remaining -= 1
        end
    end

    hidden = sum(count_fn(kept[i]) for i in 1:n if !selected[i]; init = 0)
    keepat!(kept, selected)
    return hidden
end

function _filter_frames(st::Vector{StackTraces.StackFrame}, cfg::_PathConfig, opts::_Options)
    kept = Tuple{StackTraces.StackFrame, Int}[]
    kept_prio = _FramePriority[]
    n_hidden = 0

    for (idx, frame) in enumerate(st)
        file = string(frame.file)
        priority = _frame_priority(file, cfg)
        if idx > 1 && !_should_keep_frame(file, Base.parentmodule(frame), priority == _Project, cfg, opts)
            n_hidden += 1
            continue
        end
        if !isempty(kept) && _same_frame(kept[end][1], frame)
            kept[end] = (kept[end][1], kept[end][2] + 1)
        else
            push!(kept, (frame, 1))
            push!(kept_prio, priority)
        end
    end

    n_hidden += _cap_kept_frames!(kept, kept_prio, opts.max_frames, last)
    return kept, n_hidden
end

"""
    filter_stacktrace(bt; kwargs...) -> Vector{StackTraces.StackFrame}

Filter a raw `backtrace()`, `StackTrace`, or `Base.ExceptionStack` to the frames most
relevant to user code, dropping C frames and collapsing consecutive identical frames.

# Keyword Arguments
- `max_frames = 8`: maximum frames to retain (`nothing` for unlimited); capping prioritizes
  the throw site, project/interactive files, depot `dev/` packages, and dependency boundary frames.
- `root = pwd()`: files under `root` are kept unless excluded by `drop_modules`.
- `drop_modules = DEFAULT_DROP_MODULES`: module names (`Symbol` or `Module`) to exclude (matches root or leaf module).
- `keep_modules = ()`: if non-empty, restrict callers to project files, interactive
  inputs and the listed modules (`Symbol` or `Module`). Listed modules override `drop_modules`.
"""
function filter_stacktrace(@nospecialize(bt); kwargs...)
    haskey(kwargs, :signatures) && throw(ArgumentError("unknown option :signatures for filter_stacktrace"))
    opts, root = _options(kwargs, "filter_stacktrace")
    cfg = _norm_path_config(root, homedir())
    kept, _ = _filter_frames(_to_stacktrace(bt), cfg, opts)
    return [f for (f, _) in kept]
end
