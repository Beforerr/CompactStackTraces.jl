"""Module names excluded by default. Mutate (`push!`/`delete!`) to change session defaults, or pass `drop_modules` per call."""
const DEFAULT_DROP_MODULES = Set{Symbol}([
    :Core,
    :Compiler,
    :Base,
    :Test,
    :TestItemRunner,
    :TestRunner,
    :REPL,
    :Pkg,
    :VSCodeServer,
])

const _EMPTY_MODULES = Set{Symbol}()

function _norm_modules(@nospecialize(mods))
    mods isa Module && return Set{Symbol}((nameof(mods),))
    mods isa Symbol && return Set{Symbol}((mods,))
    out = Set{Symbol}()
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
    drop_modules::Set{Symbol}
    keep_modules::Set{Symbol}
end

const _OPTION_KEYS = (fieldnames(_Options)..., :root)

# Nested testsets inherit only explicit overrides.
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
    if haskey(opts, :drop_modules) && !(opts.drop_modules isa Set{Symbol})
        opts = merge(opts, (; drop_modules = _norm_modules(opts.drop_modules)))
    end
    if haskey(opts, :keep_modules) && !(opts.keep_modules isa Set{Symbol})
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
        get(kw, :keep_modules, _EMPTY_MODULES),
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

function _should_keep_frame(file, mod, is_project, cfg, opts)
    if mod isa Module
        mod_name = nameof(mod)
        root_mod = nameof(Base.moduleroot(mod))
    elseif mod === nothing
        mod_name = nothing
        loc = _compact_path(file, cfg)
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
function _cap_kept_frames!(kept, priority, max_frames)
    n = length(kept)
    (isnothing(max_frames) || n <= max_frames) && return
    if max_frames == 0
        empty!(kept)
        return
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

    keepat!(kept, selected)
end

struct _FrameRun{T}
    frame::T
    num::Int
    count::Int
    # A member of a repeated multi-frame cycle spans the entire cycle.
    end_num::Int
end

_is_cycle(run) = run.end_num != run.num + run.count - 1
_frame_module(frame::StackTraces.StackFrame) = Base.parentmodule(frame)

function _filter_frames(st::Vector{StackTraces.StackFrame}, cfg, opts)
    runs = _FrameRun{StackTraces.StackFrame}[]
    total = 0
    for entry in Base.process_backtrace(Base.scrub_repl_backtrace(st))
        frame, count = entry::Tuple{StackTraces.StackFrame, Int}
        push!(runs, _FrameRun(frame, total + 1, count, total + count))
        total += count
    end
    return _select_frames(runs, cfg, opts), total
end

function _select_frames(runs, cfg, opts)
    kept = similar(runs, 0)
    priorities = _FramePriority[]
    for run in runs
        file = string(run.frame.file)
        priority = _frame_priority(file, cfg)
        if !isempty(kept)
            _should_keep_frame(file, _frame_module(run.frame), priority == _Project, cfg, opts) || continue
            prev = kept[end]
            if prev.end_num + 1 == run.num && !_is_cycle(prev) && !_is_cycle(run) &&
                    _same_frame(prev.frame, run.frame)
                kept[end] = _FrameRun(prev.frame, prev.num, prev.count + run.count, run.end_num)
                continue
            end
        end
        push!(kept, run)
        push!(priorities, priority)
    end
    _cap_kept_frames!(kept, priorities, opts.max_frames)
    return kept
end

function filter_stacktrace(@nospecialize(bt); kwargs...)
    haskey(kwargs, :signatures) && throw(ArgumentError("unknown option :signatures for filter_stacktrace"))
    opts, root = _options(kwargs, "filter_stacktrace")
    cfg = _norm_path_config(root, homedir())
    kept, _ = _filter_frames(_to_stacktrace(bt), cfg, opts)
    return [run.frame for run in kept]
end
