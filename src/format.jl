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

function _format_frame_line(prefix, idx, sig, mod_str, loc, inlined, cnt)
    mod_part = isempty(mod_str) ? "" : string(mod_str, " ")
    loc_part = isempty(loc) ? "" : string(" @ ", mod_part, loc)
    inlined_str = inlined ? " [inlined]" : ""
    rep_str = cnt > 1 ? string(" (×", cnt, ")") : ""
    return string(prefix, "[", idx, "] ", sig, loc_part, inlined_str, rep_str)
end

_format_hidden_line(prefix, n_hidden) =
    string(prefix, "… (", n_hidden, n_hidden == 1 ? " frame hidden)" : " frames hidden)")

function _write_stacktrace(@nospecialize(io), st, cfg, opts)
    kept, n_hidden = _filter_frames(st, cfg, opts)

    for (idx, (frame, cnt)) in enumerate(kept)
        sig = format_signature(frame; signatures = opts.signatures)
        m = Base.parentmodule(frame)
        mod_str = m === nothing ? "" : string(m)
        loc = _compact_path(string(frame.file), cfg)
        line_str = frame.line > 0 ? string(loc, ":", frame.line) : loc
        println(io, _format_frame_line("  ", idx, sig, mod_str, line_str, frame.inlined, cnt))
    end

    if n_hidden > 0
        println(io, _format_hidden_line("  ", n_hidden))
    end
    return nothing
end

"""
    format_stacktrace([io::IO], bt; kwargs...)

Print (or return as `String` when `io` is omitted) a compact, filtered stacktrace.

# Keyword Arguments
- `max_frames = 8`: maximum frames to show (`nothing` for unlimited).
- `signatures = :short`: `:none`, `:short`, or `:full`.
- `root`, `drop_modules`, `keep_modules`: forwarded to `filter_stacktrace`.
"""
function format_stacktrace(@nospecialize(io::IO), @nospecialize(bt); kwargs...)
    opts, root = _options(kwargs, "format_stacktrace")
    cfg = _norm_path_config(root, homedir())
    return _write_stacktrace(io, _to_stacktrace(bt), cfg, opts)
end

function format_stacktrace(@nospecialize(bt); kwargs...)
    return sprint(io -> format_stacktrace(io, bt; kwargs...))
end

function _write_error(@nospecialize(io), @nospecialize(ex), @nospecialize(bt), cfg, opts)
    msg = sprint() do buf
        ctx = IOContext(buf, :compact => true, :limit => true, :displaysize => (24, 160))
        showerror(ctx, ex)
    end
    compacted = _compact_text(msg, cfg, opts)

    println(io, chomp(compacted))
    if bt !== nothing
        println(io, "Stacktrace:")
        _write_stacktrace(io, _to_stacktrace(bt), cfg, opts)
    end
    return nothing
end

"""
    format_error([io::IO], ex, bt=nothing; kwargs...)
    format_error([io::IO], exstack::Base.ExceptionStack; kwargs...)
    format_error([io::IO], ce::CompactError; kwargs...)

Print (or return as `String` when `io` is omitted) a compact exception message followed by
a filtered stacktrace. Embedded stacktraces inside `showerror` output (such as
`TaskFailedException` or `CompositeException`) are compacted with the same filtering options.
"""
function format_error(@nospecialize(io::IO), @nospecialize(ex), @nospecialize(bt) = nothing; kwargs...)
    opts, root = _options(kwargs, "format_error")
    return _write_error(io, ex, bt, _norm_path_config(root, homedir()), opts)
end

function format_error(@nospecialize(ex), @nospecialize(bt) = nothing; kwargs...)
    return sprint(io -> format_error(io, ex, bt; kwargs...))
end

function format_error(@nospecialize(io::IO), exstack::Base.ExceptionStack; kwargs...)
    opts, root = _options(kwargs, "format_error")
    isempty(exstack) && return nothing
    return _write_exstack(io, exstack, root, opts)
end

function _write_exstack(@nospecialize(io), exstack, root, opts)
    cfg = _norm_path_config(root, homedir())
    for idx in length(exstack):-1:1
        entry = exstack[idx]
        idx < length(exstack) && println(io, "\ncaused by:")
        _write_error(io, entry.exception, entry.backtrace, cfg, opts)
    end
    return nothing
end

function format_error(exstack::Base.ExceptionStack; kwargs...)
    return sprint(io -> format_error(io, exstack; kwargs...))
end

"""
    CompactError(exception, backtrace; kwargs...)

Wrapper holding a caught exception and backtrace whose `text/plain` `Base.show` prints via
`format_error`. Returned by `try_compact` and `@compact` so callers can inspect `.exception`
and `.backtrace` without flooding terminal or agent output.
"""
struct CompactError
    exception
    backtrace
    options::NamedTuple
    exstack::Union{Base.ExceptionStack, Nothing}
    function CompactError(
        @nospecialize(ex),
        @nospecialize(bt),
        @nospecialize(options::NamedTuple),
        exstack::Union{Base.ExceptionStack, Nothing},
    )
        return new(ex, bt, options, exstack)
    end
end

function CompactError(@nospecialize(ex), @nospecialize(bt); kwargs...)
    opts = _overrides(NamedTuple(kwargs), "CompactError")
    return CompactError(ex, bt, opts, nothing)
end

function format_error(@nospecialize(io::IO), ce::CompactError; kwargs...)
    if ce.exstack !== nothing && length(ce.exstack) > 1
        return format_error(io, ce.exstack; ce.options..., kwargs...)
    end
    return format_error(io, ce.exception, ce.backtrace; ce.options..., kwargs...)
end

format_error(ce::CompactError; kwargs...) = sprint(io -> format_error(io, ce; kwargs...))

function Base.show(@nospecialize(io::IO), ce::CompactError)
    print(io, "CompactError(")
    show(IOContext(io, :compact => true, :limit => true), ce.exception)
    print(io, ")")
end

function Base.show(@nospecialize(io::IO), ::MIME"text/plain", ce::CompactError)
    print(io, chomp(format_error(ce)))
end

"""
    compact_err([io::IO=stderr], [exstack_or_ce]; kwargs...)

Print a compact error from `exstack_or_ce` (a `Base.ExceptionStack` or `CompactError`;
default: `Base.current_exceptions()`, falling back to REPL `Main.err`). Prints the full
`caused by:` chain.
"""
function compact_err(@nospecialize(io::IO), exstack::Base.ExceptionStack; kwargs...)
    opts, root = _options(kwargs, "compact_err")
    isempty(exstack) && (println(io, "No exception recorded."); return nothing)
    return _write_exstack(io, exstack, root, opts)
end

function compact_err(@nospecialize(io::IO), ce::CompactError; kwargs...)
    return format_error(io, ce; kwargs...)
end

compact_err(exstack::Base.ExceptionStack; kwargs...) = compact_err(stderr, exstack; kwargs...)
compact_err(ce::CompactError; kwargs...) = compact_err(stderr, ce; kwargs...)

function compact_err(@nospecialize(io::IO) = stderr; kwargs...)
    exstack = Base.current_exceptions()
    if isempty(exstack) && isdefined(Main, :err)
        maybe = getfield(Main, :err)
        if maybe isa Base.ExceptionStack
            exstack = maybe
        end
    end
    return compact_err(io, exstack; kwargs...)
end

function _capture_compact_error(@nospecialize(e), @nospecialize(opts::NamedTuple))
    exstack = Base.current_exceptions()
    bt = isempty(exstack) ? nothing : exstack[end].backtrace
    chain = length(exstack) > 1 ? exstack : nothing
    return CompactError(e, bt, opts, chain)
end

"""
    try_compact(f; kwargs...)

Execute `f()`. On exception, return a `CompactError` instead of propagating an unfiltered trace.
"""
function try_compact(@nospecialize(f); kwargs...)
    opts = _overrides(NamedTuple(kwargs), "try_compact")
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
        let opts = $_overrides($(Expr(:tuple, kws...)), "@compact")
            try
                $(esc(expr))
            catch err
                err isa Base.InterruptException && Base.rethrow()
                $_capture_compact_error(err, opts)
            end
        end
    end
end
