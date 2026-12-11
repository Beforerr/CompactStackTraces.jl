function _truncate_line(s::AbstractString, max_width)
    max_width <= 0 && return String(s)
    length(s) <= max_width && return String(s)
    return max_width == 1 ? "…" : string(first(s, Int(max_width) - 1), "…")
end

function _validate_signatures(signatures)
    if signatures !== :none && signatures !== :short && signatures !== :full
        throw(ArgumentError("signatures must be :none, :short, or :full, got $(repr(signatures))"))
    end
    return signatures
end

function _validate_options(@nospecialize(opts::NamedTuple), caller::String)
    for k in keys(opts)
        k in _OPTION_KEYS || throw(ArgumentError("unknown option :$k for $caller"))
    end
    haskey(opts, :signatures) && _validate_signatures(opts.signatures)
    for k in (:max_frames, :max_error_lines, :max_width)
        if haskey(opts, k) && (!(opts[k] isa Integer) || opts[k] isa Bool)
            throw(ArgumentError("$k must be an Integer for $caller, got $(repr(opts[k]))"))
        end
    end
    if haskey(opts, :root) && !(opts.root isa AbstractString)
        throw(ArgumentError("root must be an AbstractString for $caller, got $(repr(opts.root))"))
    end
    haskey(opts, :drop_modules) && _norm_modules(opts.drop_modules)
    haskey(opts, :keep_modules) && _norm_modules(opts.keep_modules)
    return opts
end

"""
    format_signature(frame::StackTraces.StackFrame; signatures=:short) -> String

Format a `StackFrame`'s call signature:
- `:none`: function name only (`_evaluate`)
- `:short`: call signature with parametric type arguments stripped (`_evaluate(m::SphericalHarmonicModel, v::FrameVector)`)
- `:full`: Julia's full `show_spec_linfo` signature
"""
function format_signature(frame::StackTraces.StackFrame; signatures = :short)
    _validate_signatures(signatures)
    fname = string(frame.func)
    signatures === :none && return fname

    try
        full = sprint(io -> Base.StackTraces.show_spec_linfo(IOContext(io, :compact => true), frame))
        return signatures === :full ? full : _strip_type_params(full)
    catch e
        e isa InterruptException && rethrow()
        return fname
    end
end

"""
    format_stacktrace([io::IO], bt; kwargs...)

Print (or return as `String` when `io` is omitted) a compact, filtered stacktrace.

# Keyword Arguments
- `max_frames = 8`: maximum frames to show (`< 0` for unlimited).
- `signatures = :short`: `:none`, `:short`, or `:full`.
- `max_width = 160`: per-line character cap (`<= 0` for unlimited).
- `root`, `drop_modules`, `keep_modules`: forwarded to `filter_stacktrace`.
"""
function format_stacktrace(
    io::IO,
    bt;
    max_frames = 8,
    signatures = :short,
    max_width = 160,
    root = pwd(),
    drop_modules = DEFAULT_DROP_MODULES,
    keep_modules = (),
)
    _validate_signatures(signatures)
    cfg = _norm_path_config(root, homedir())
    kept, n_hidden = _filter_frames(
        bt;
        max_frames,
        cfg,
        drop_modules,
        keep_modules,
    )

    for (idx, (frame, cnt)) in enumerate(kept)
        sig = format_signature(frame; signatures)
        m = Base.parentmodule(frame)
        mod_str = m === nothing ? "" : string(m, " ")
        loc = _compact_path(string(frame.file), cfg)
        line_str = frame.line > 0 ? string(loc, ":", frame.line) : loc
        inlined_str = frame.inlined ? " [inlined]" : ""
        rep_str = cnt > 1 ? string(" (×", cnt, ")") : ""
        entry = string("  [", idx, "] ", sig, " @ ", mod_str, line_str, inlined_str, rep_str)
        println(io, _truncate_line(entry, max_width))
    end

    if n_hidden > 0
        noun = n_hidden == 1 ? "frame" : "frames"
        println(io, _truncate_line(string("  … (", n_hidden, " ", noun, " hidden)"), max_width))
    end
    return nothing
end

function format_stacktrace(bt; kwargs...)
    return sprint(io -> format_stacktrace(io, bt; kwargs...))
end

"""
    format_error([io::IO], ex, bt=nothing; max_error_lines=15, max_width=160, kwargs...)
    format_error([io::IO], exstack::Base.ExceptionStack; kwargs...)
    format_error([io::IO], ce::CompactError; kwargs...)

Print (or return as `String` when `io` is omitted) a compact exception message followed by
a filtered stacktrace. Embedded stacktraces inside `showerror` output (such as
`TaskFailedException` or `CompositeException`) are compacted with the same filtering options.
"""
function format_error(
    io::IO,
    @nospecialize(ex),
    bt = nothing;
    max_frames = 8,
    signatures = :short,
    max_error_lines = 15,
    max_width = 160,
    root = pwd(),
    drop_modules = DEFAULT_DROP_MODULES,
    keep_modules = (),
)
    _validate_signatures(signatures)
    msg = sprint() do buf
        ctx = IOContext(buf, :compact => true, :limit => true, :displaysize => (24, max_width > 0 ? max_width : 160))
        showerror(ctx, ex)
    end
    compacted = compact_text(
        msg;
        max_frames,
        max_error_lines,
        max_width,
        root,
        drop_modules,
        keep_modules,
        signatures,
    )
    println(io, chomp(compacted))

    if bt !== nothing
        println(io, "Stacktrace:")
        format_stacktrace(
            io,
            bt;
            max_frames,
            signatures,
            max_width,
            root,
            drop_modules,
            keep_modules,
        )
    end
    return nothing
end

function format_error(io::IO, exstack::Base.ExceptionStack; kwargs...)
    _validate_options(NamedTuple(kwargs), "format_error")
    isempty(exstack) && return nothing
    for idx in length(exstack):-1:1
        entry = exstack[idx]
        idx < length(exstack) && println(io, "\ncaused by:")
        format_error(io, entry.exception, entry.backtrace; kwargs...)
    end
    return nothing
end

function format_error(exstack::Base.ExceptionStack; kwargs...)
    return sprint(io -> format_error(io, exstack; kwargs...))
end

function format_error(@nospecialize(ex), bt = nothing; kwargs...)
    return sprint(io -> format_error(io, ex, bt; kwargs...))
end

"""
    CompactError(exception, backtrace; kwargs...)

Wrapper holding a caught exception and backtrace whose `text/plain` `Base.show` prints via
`format_error`. Returned by `try_compact` and `@compact` so callers can inspect `.exception`
and `.backtrace` without flooding terminal or agent output.
"""
struct CompactError{E, BT, KW <: NamedTuple}
    exception::E
    backtrace::BT
    options::KW
    exstack::Union{Base.ExceptionStack, Nothing}
end

function CompactError(ex, bt; kwargs...)
    opts = _validate_options(NamedTuple(kwargs), "CompactError")
    return CompactError(ex, bt, opts, nothing)
end

function format_error(io::IO, ce::CompactError; kwargs...)
    if ce.exstack !== nothing && length(ce.exstack) > 1
        return format_error(io, ce.exstack; ce.options..., kwargs...)
    end
    return format_error(io, ce.exception, ce.backtrace; ce.options..., kwargs...)
end

format_error(ce::CompactError; kwargs...) = sprint(io -> format_error(io, ce; kwargs...))

function Base.show(io::IO, ce::CompactError)
    print(io, "CompactError(")
    show(IOContext(io, :compact => true, :limit => true), ce.exception)
    print(io, ")")
end

function Base.show(io::IO, ::MIME"text/plain", ce::CompactError)
    print(io, chomp(format_error(ce)))
end

"""
    compact_err([io::IO=stderr], [exstack_or_ce]; index=nothing, kwargs...)

Print a compact error from `exstack_or_ce` (a `Base.ExceptionStack` or `CompactError`;
default: `Base.current_exceptions()`, falling back to REPL `Main.err`). Prints the full
`caused by:` chain by default; pass `index=1` (most recent) or higher to print a single entry.
"""
function compact_err(io::IO, exstack::Base.ExceptionStack; index = nothing, kwargs...)
    _validate_options(NamedTuple(kwargs), "compact_err")
    isempty(exstack) && (println(io, "No exception recorded."); return nothing)
    if isnothing(index)
        format_error(io, exstack; kwargs...)
    else
        pos = clamp(length(exstack) - index + 1, 1, length(exstack))
        entry = exstack[pos]
        format_error(io, entry.exception, entry.backtrace; kwargs...)
    end
    return nothing
end

function compact_err(io::IO, ce::CompactError; index = nothing, kwargs...)
    if !isnothing(index) && ce.exstack !== nothing
        return compact_err(io, ce.exstack; ce.options..., index, kwargs...)
    end
    return format_error(io, ce; kwargs...)
end

compact_err(exstack::Base.ExceptionStack; kwargs...) = compact_err(stderr, exstack; kwargs...)
compact_err(ce::CompactError; kwargs...) = compact_err(stderr, ce; kwargs...)

function compact_err(io::IO = stderr; index = nothing, kwargs...)
    exstack = Base.current_exceptions()
    if isempty(exstack) && isdefined(Main, :err)
        maybe = getfield(Main, :err)
        if maybe isa Base.ExceptionStack
            exstack = maybe
        end
    end
    return compact_err(io, exstack; index, kwargs...)
end

function _capture_compact_error(e, opts::NamedTuple)
    exstack = Base.current_exceptions()
    bt = isempty(exstack) ? nothing : exstack[end].backtrace
    chain = length(exstack) > 1 ? exstack : nothing
    return CompactError(e, bt, opts, chain)
end

"""
    try_compact(f; kwargs...)

Execute `f()`. On exception, return a `CompactError` instead of propagating an unfiltered trace.
"""
function try_compact(f; kwargs...)
    opts = _validate_options(NamedTuple(kwargs), "try_compact")
    try
        return f()
    catch e
        e isa InterruptException && rethrow()
        return _capture_compact_error(e, opts)
    end
end

"""
    @compact [kw=val ...] expr

Evaluate `expr`; if it throws, return a `CompactError` (like `try_compact(() -> expr; ...)`
without wrapping in a closure). Displays compactly in REPL / `repld` while keeping
`.exception` and `.backtrace` inspectable.
"""
macro compact(args...)
    isempty(args) && throw(ArgumentError("@compact requires an expression"))
    expr = args[end]
    kws = Expr[]
    for a in args[1:(end - 1)]
        if !(a isa Expr && a.head === :(=) && length(a.args) == 2 && a.args[1] isa Symbol)
            throw(ArgumentError("@compact options must be `key=value` pairs, got $(repr(a))"))
        end
        k = a.args[1]
        k in _OPTION_KEYS || throw(ArgumentError("unknown option :$k for @compact"))
        push!(kws, Expr(:(=), k, esc(a.args[2])))
    end
    if isempty(kws)
        return quote
            try
                $(esc(expr))
            catch err
                err isa Base.InterruptException && Base.rethrow()
                $_capture_compact_error(err, $(NamedTuple()))
            end
        end
    end
    return quote
        let opts = $_validate_options($(Expr(:tuple, kws...)), "@compact")
            try
                $(esc(expr))
            catch err
                err isa Base.InterruptException && Base.rethrow()
                $_capture_compact_error(err, opts)
            end
        end
    end
end
