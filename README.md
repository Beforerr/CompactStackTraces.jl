# CompactStackTraces.jl

Julia stacktraces are often buried in runtime frames, long paths, and verbose type parameters.
CompactStackTraces provides concise error output focused on your code.

```julia
using CompactStackTraces

check(x) = x < 0 ? throw(ArgumentError("expected x ≥ 0")) : x
process(xs) = check.(xs)

try
    process([1, -1])
catch
    compact_err()
end
```

Output (instead of ~20 `Base.Broadcast` frames):

```text
ERROR: ArgumentError: expected x ≥ 0
Stacktrace:
  [1] check(x::Int64) @ Main none:4 [inlined]
  [2] process(xs::Vector) @ Main none:5
  … (18 frames hidden)
```

## Inspect errors

`compact_err()` prints the exception chain to `stderr`, using
`current_exceptions()` inside `catch` or the REPL’s last `err` otherwise.

```julia
compact_err()
compact_err(max_frames = 3, signatures = :none)
```

## Shorten test failures

```julia
using Test, CompactStackTraces

@testset CompactTestSet max_frames=4 "suite" begin
    @test 1 + 1 == 2
end
```

With TestItemRunner, pass `testset = CompactTestSet` to `run_tests`.

## Format programmatically

```julia
format_error(ex, bt)                    # single exception -> String
format_error(current_exceptions())      # full cause chain -> String
```

See `?format_error` for filtering options (`max_frames`, `signatures`, `root`,
`drop_modules`, `keep_modules`). For already-rendered logs, use
`CompactStackTraces.compact_text(text)`.
