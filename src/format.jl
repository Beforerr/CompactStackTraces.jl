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

function _format_frame_line(prefix, idx, sig, mod_str, loc, inlined, cnt, width)
    label = lpad(string("[", idx, "]"), width)
    mod_part = isempty(mod_str) ? "" : string(mod_str, " ")
    loc_part = isempty(loc) ? "" : string(" @ ", mod_part, loc)
    inlined_str = inlined ? " [inlined]" : ""
    rep_str = cnt > 1 ? string(" (×", cnt, ")") : ""
    return string(prefix, label, " ", sig, loc_part, inlined_str, rep_str)
end

_format_hidden_line(prefix, n_hidden) =
    string(prefix, "… (", n_hidden, n_hidden == 1 ? " frame hidden)" : " frames hidden)")

function _frame_parts(frame::StackTraces.StackFrame, cfg, signatures)
    sig = format_signature(frame; signatures)
    mod = Base.parentmodule(frame)
    file = _compact_path(string(frame.file), cfg)
    loc = frame.line > 0 ? string(file, ":", frame.line) : file
    return sig, mod === nothing ? "" : string(mod), loc
end

function _render_trace(emit, runs, total, prefix, cfg, opts)
    width = isempty(runs) ? 0 : ndigits(runs[end].num) + 2
    for run in runs
        sig, mod, loc = _frame_parts(run.frame, cfg, opts.signatures)
        emit(_format_frame_line(prefix, run.num, sig, mod, loc, run.frame.inlined, run.count, width))
    end
    last_visible = isempty(runs) ? 0 : runs[end].end_num
    total > last_visible && emit(_format_hidden_line(prefix, total - last_visible))
    return nothing
end

function _write_stacktrace(@nospecialize(io), st, cfg, opts)
    kept, total = _filter_frames(st, cfg, opts)
    return _render_trace(line -> println(io, line), kept, total, "  ", cfg, opts)
end

"""
    format_stacktrace([io::IO], bt; kwargs...)

Print (or return as `String` when `io` is omitted) a compact, filtered stacktrace.
See [`format_error`](@ref) for keyword options.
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

Print (or return as `String` when `io` is omitted) a compact exception message followed by
a filtered stacktrace.

Embedded stacktraces in `showerror` output (such as `TaskFailedException` or
`CompositeException`) are compacted with the same options.

# Keyword Arguments
- `max_frames = 8`: maximum frames to show (`nothing` for unlimited); capping prioritizes
  the throw site, project/interactive files, depot `dev/` packages, and dependency boundary frames.
- `signatures = :short`: `:none` (name only), `:short` (strip type parameters), or `:full`.
- `root = pwd()`: project root for path shortening; files under `root` are kept unless excluded by `drop_modules`.
- `drop_modules = CompactStackTraces.DEFAULT_DROP_MODULES`: modules (`Symbol` or `Module`) to exclude.
- `keep_modules = ()`: if non-empty, restrict callers to project/interactive files and the listed modules (overrides `drop_modules`).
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
    compact_err([io::IO=stderr], [exstack::Base.ExceptionStack]; kwargs...)

Print the exception chain. With no stack argument, use
`current_exceptions()` inside a `catch` block or the Julia REPL’s last `err`.
See [`format_error`](@ref) for formatting options.
"""
function compact_err(@nospecialize(io::IO), exstack::Base.ExceptionStack; kwargs...)
    opts, root = _options(kwargs, "compact_err")
    isempty(exstack) && (println(io, "No exception recorded."); return nothing)
    printstyled(io, "ERROR: "; bold = true, color = Base.error_color())
    return _write_exstack(io, exstack, root, opts)
end

compact_err(exstack::Base.ExceptionStack; kwargs...) = compact_err(stderr, exstack; kwargs...)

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
