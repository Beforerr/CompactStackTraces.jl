# CompactStackTraces.jl

Opt-in stacktrace filtering and compact error formatting for Julia.

## Usage

```julia
using CompactStackTraces

check(x) = x < 0 ? throw(ArgumentError("expected x ≥ 0")) : x
process(xs) = check.(xs)

@compact process([1, -1])
```

Output (instead of ~20 `Base.Broadcast` frames):

```text
ArgumentError: expected x ≥ 0
Stacktrace:
  [1] check(x::Int64) @ Main none:4 [inlined]
  [2] process(xs::Vector) @ Main none:5
  … (18 frames hidden)
```

Other entry points:

```julia
using CompactStackTraces

# Capture as a CompactError value (keeps .exception and .backtrace)
res = try_compact(() -> process([1, -1]))

# Inspect current_exceptions() or REPL `err`
compact_err()

# Structured filtering and formatting
try
    process([1, -1])
catch e
    bt = catch_backtrace()
    frames = filter_stacktrace(bt; max_frames = 8)
    format_error(stderr, e, bt; signatures = :short, max_error_lines = 15, max_width = 160)
end

# Compact test output (works with @testset and TestItemRunner.run_tests(path; testset = CompactTestSet))
using Test
@testset CompactTestSet "suite" begin
    @test 1 + 1 == 2
end

# Already-rendered traces (logs, subprocess stderr, Test.Error strings)
compact_text(sprint(show, MIME"text/plain"(), res); max_frames = 6)
```

## Comparison

| Package | Mechanism | Scope | Tradeoffs |
| :--- | :--- | :--- | :--- |
| **CompactStackTraces.jl** | Opt-in functions, `@compact`, `CompactTestSet` | Frame filtering, path contraction, short signatures, line/width caps, text compaction | Does not alter uncaught exceptions unless caller/runner opts in |
| **AbbreviatedStackTraces.jl** | Overrides REPL / `Base` display | Automatic concise REPL stacktraces | Experimental, unregistered; brittle across Julia minor releases and IDE runners |
| **TruncatedStacktraces.jl** | Type-printing overrides via Preferences | Shortens large parametric types | Mostly superseded by Julia 1.10+ native limits; no frame or path filtering |
| **Julia `Base` (1.10+)** | Built-in `show_backtrace` | Full diagnostics | Keeps `Base`/stdlib/harness frames and full depot paths; no public filter hook |
