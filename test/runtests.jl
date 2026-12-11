using Test
using CompactStackTraces
using CompactStackTraces: compact_path, compact_paths_in_text, format_signature

function _recurse_throw(n::Int)
    n <= 0 && throw(ArgumentError("boom"))
    return _recurse_throw(n - 1)
end

struct _BigParam{A, B, C}
    x::A
end

function _param_throw(v::_BigParam)
    throw(DomainError(v.x, "bad value"))
end

function _kw_throw(x::Int; scale::Float64 = 1.0)
    throw(ArgumentError("kw bad: $(x * scale)"))
end

struct _MyFunctor{A, B}
    bias::A
end
(f::_MyFunctor)(y::Float64) = throw(ArgumentError("functor: $(f.bias + y)"))

@testset "CompactStackTraces" begin
    @testset "compact_path & compact_paths_in_text" begin
        root = "/Users/dev/MyPkg.jl"
        home = "/Users/dev"

        @test compact_path("/Users/dev/MyPkg.jl/src/core.jl"; root, home) == "src/core.jl"
        @test compact_path("~/MyPkg.jl/test/runtests.jl"; root, home) == "test/runtests.jl"
        @test compact_path("~/.julia/packages/TestItemRunner/uGBn3/src/TestItemRunner.jl"; root, home) ==
            "TestItemRunner/src/TestItemRunner.jl"
        @test compact_path(
            "/Users/dev/.julia/juliaup/julia-1.14/share/julia/stdlib/v1.14/Test/src/Test.jl";
            root,
            home,
        ) == "stdlib/Test/src/Test.jl"
        @test compact_path("/opt/julia/share/julia/base/loading.jl"; root, home) == "base/loading.jl"
        @test compact_path("../usr/share/julia/JuliaLowering/src/eval.jl"; root, home) == "JuliaLowering/src/eval.jl"
        @test compact_path("/Users/dev/other/script.jl"; root, home) == "~/other/script.jl"
        @test compact_path(Symbol("broadcast.jl"); root, home) == "broadcast.jl"

        # Non-ASCII root and home paths (UTF-8 safe).
        u_home = "/Users/üser/日本語"
        u_root = "/Users/üser/日本語/MyPkg.jl"
        @test compact_path("/Users/üser/日本語/MyPkg.jl/src/a.jl"; root = u_root, home = u_home) == "src/a.jl"
        @test compact_path("/Users/üser/日本語/other/b.jl"; root = u_root, home = u_home) == "~/other/b.jl"
        @test compact_paths_in_text(
            "at ~/MyPkg.jl/src/a.jl and /Users/üser/日本語/other/b.jl";
            root = u_root,
            home = u_home,
        ) == "at src/a.jl and ~/other/b.jl"

        # Custom depot paths (generic 5-char slug and Base.DEPOT_PATH).
        @test compact_path("/opt/custom_depot/packages/Foo/uGBn3/src/Foo.jl"; root, home) == "Foo/src/Foo.jl"
        push!(Base.DEPOT_PATH, "/srv/special-depot")
        try
            @test compact_path("/srv/special-depot/packages/Bar/customslug/src/Bar.jl"; root, home) == "Bar/src/Bar.jl"
            @test compact_paths_in_text("at (/srv/special-depot/packages/Bar/customslug/src/Bar.jl:7)"; root, home) ==
                "at (Bar/src/Bar.jl:7)"
        finally
            pop!(Base.DEPOT_PATH)
        end

        # Delimiters before paths are preserved in compact_paths_in_text.
        txt = "Error at (/Users/dev/.julia/packages/Foo/abc12/src/Foo.jl:3), file=[/Users/dev/MyPkg.jl/test/a.jl:10]"
        out = compact_paths_in_text(txt; root, home)
        @test out == "Error at (Foo/src/Foo.jl:3), file=[test/a.jl:10]"

        # Left-boundary anchoring prevents corrupting substring matches, URLs, and relative project paths.
        @test compact_paths_in_text("/var/app/foo.jl"; root = "/app", home) == "/var/app/foo.jl"
        @test compact_paths_in_text("/app/foo.jl"; root = "/app", home) == "foo.jl"
        @test compact_paths_in_text("/backup/Users/dev/a.jl"; root, home) == "/backup/Users/dev/a.jl"
        @test compact_paths_in_text("/Users/dev/a.jl"; root, home) == "~/a.jl"
        @test compact_paths_in_text("https://host/packages/Foo/A1234/src/Foo.jl"; root, home) ==
            "https://host/packages/Foo/A1234/src/Foo.jl"
        @test compact_paths_in_text("/project/pkg/packages/Foo/A1234/src/f.jl"; root = "/project", home) ==
            "pkg/packages/Foo/A1234/src/f.jl"

        # Windows backslash paths in text (LoadError, depot, stdlib, home) without touching non-path escapes.
        w_root = "D:\\a\\MyPkg.jl\\MyPkg.jl"
        w_home = "C:\\Users\\runner"
        @test compact_paths_in_text(
            "in expression starting at D:\\a\\MyPkg.jl\\MyPkg.jl\\test\\runtests.jl:42 and C:\\Users\\runner\\.julia\\packages\\Foo\\AbC12\\src\\bar.jl:5 and C:\\julia\\share\\julia\\stdlib\\v1.11\\Test\\src\\Test.jl:9 and C:\\Users\\runner\\other\\x.jl:1 (r\"\\d+\")";
            root = w_root,
            home = w_home,
        ) == "in expression starting at test/runtests.jl:42 and Foo/src/bar.jl:5 and stdlib/Test/src/Test.jl:9 and ~/other/x.jl:1 (r\"\\d+\")"

        # Symlink mismatch & relative path under root.
        mktempdir() do dir
            sub = joinpath(dir, "real_proj")
            mkpath(joinpath(sub, "src"))
            f = joinpath(sub, "src", "mod.jl")
            write(f, "# empty\n")
            link = joinpath(dir, "link_proj")
            symlink(sub, link)
            @test compact_path(joinpath(link, "src", "mod.jl"); root = sub, home) == "src/mod.jl"
            @test compact_path(f; root = link, home) == "src/mod.jl"
            cfg = CompactStackTraces._norm_path_config(sub, home)
            @test CompactStackTraces._is_under_root(Symbol("src/mod.jl"), cfg)
            @test !CompactStackTraces._is_under_root(Symbol("broadcast.jl"), cfg)
        end
    end

    @testset "filter_stacktrace & format_stacktrace" begin
        bt = try
            _recurse_throw(5)
        catch
            catch_backtrace()
        end

        st = filter_stacktrace(bt; root = dirname(@__DIR__), max_frames = 10)
        @test !isempty(st)
        # Boundary frame [1] (_recurse_throw line 5) + collapsed recursive frames (line 6 ×5).
        @test st[1].func === :_recurse_throw
        @test count(f -> f.func === :_recurse_throw, st) == 2

        rendered = format_stacktrace(bt; root = dirname(@__DIR__), max_frames = 5)
        @test occursin("_recurse_throw(n::Int64)", rendered)
        @test occursin("(×5)", rendered)
        @test occursin("test/runtests.jl", rendered)
        @test occursin("hidden)", rendered)

        # Boundary frame in Base is preserved even though Base is in drop_modules.
        bt_base = try
            getindex([1, 2], 10)
        catch
            catch_backtrace()
        end
        st_base = filter_stacktrace(bt_base; root = dirname(@__DIR__))
        @test !isempty(st_base)
        @test occursin("Base", format_stacktrace(bt_base; root = dirname(@__DIR__)))

        # Module-less macro expansion / Compiler frames from stdlib or dropped packages are filtered by path; views work.
        synth = [
            StackTraces.StackFrame(:check, Symbol("/proj/src/a.jl"), 10, nothing, false, true, 0),
            StackTraces.StackFrame(
                Symbol("macro expansion"),
                Symbol("/opt/julia/share/julia/stdlib/v1.14/REPL/src/REPL.jl"),
                366,
                nothing,
                false,
                true,
                0,
            ),
            StackTraces.StackFrame(
                Symbol("macro expansion"),
                Symbol("~/.julia/packages/TestItemRunner/uGBn3/src/TestItemRunner.jl"),
                258,
                nothing,
                false,
                true,
                0,
            ),
            StackTraces.StackFrame(:infer, Symbol("/opt/julia/share/julia/Compiler/src/typeinfer.jl"), 10, nothing, false, false, 0),
        ]
        filtered = filter_stacktrace(@view(synth[1:end]); root = "/proj")
        @test length(filtered) == 1 && filtered[1].func === :check
        @test length(filter_stacktrace(bt_base; root = dirname(@__DIR__), keep_modules = (Base,), max_frames = -1)) > length(st_base)

        bt_bcast = try
            (x -> throw(ArgumentError("b"))).([1])
        catch
            catch_backtrace()
        end
        @test occursin("Base.Broadcast", format_stacktrace(bt_bcast; root = dirname(@__DIR__), drop_modules = (), max_frames = -1))
        @test !occursin("Base.Broadcast", format_stacktrace(bt_bcast; root = dirname(@__DIR__), drop_modules = Base.Broadcast, max_frames = -1))
        @test !occursin("Base.Broadcast", format_stacktrace(bt_bcast; root = dirname(@__DIR__), drop_modules = :Broadcast, max_frames = -1))
        @test !occursin("Base", format_stacktrace(bt_bcast; root = dirname(@__DIR__), drop_modules = (Base, Core, Test), max_frames = -1))

        # ExceptionStack input (non-empty, empty, and nothing backtrace).
        exst = try
            _recurse_throw(1)
        catch
            Base.current_exceptions()
        end
        @test filter_stacktrace(exst; root = dirname(@__DIR__))[1].func === :_recurse_throw
        @test isempty(filter_stacktrace(Base.current_exceptions()))
        @test isempty(filter_stacktrace(Base.ExceptionStack(Any[(exception = ErrorException("x"), backtrace = nothing)])))
    end

    @testset "format_signature, format_error & CompactError" begin
        ce = try_compact(() -> _param_throw(_BigParam{Int, Float64, String}(42)); root = dirname(@__DIR__))
        @test ce isa CompactError
        @test ce.exception isa DomainError

        # 2-arg show is concise single-line; 3-arg text/plain is full compact error.
        s_2arg = sprint(show, ce)
        @test startswith(s_2arg, "CompactError(")
        @test !occursin('\n', s_2arg)
        s_plain = sprint(show, MIME"text/plain"(), ce)
        @test occursin("DomainError", s_plain)
        @test occursin("Stacktrace:", s_plain)
        @test !endswith(s_plain, '\n')
        @test chomp(format_error(ce)) == s_plain

        s_short = format_error(ce.exception, ce.backtrace; root = dirname(@__DIR__), signatures = :short)
        @test occursin("DomainError", s_short)
        @test occursin("_param_throw(v::_BigParam)", s_short)
        @test !occursin("Float64, String", s_short)

        # Keyword function and callable struct (functor) demangling in :short mode.
        ce_kw = try_compact(() -> _kw_throw(3; scale = 2.0); root = dirname(@__DIR__))
        s_kw = format_stacktrace(ce_kw.backtrace; root = dirname(@__DIR__), signatures = :short)
        @test occursin("_kw_throw(x::Int64; scale::Float64)", s_kw)
        @test !occursin("#_kw_throw#", s_kw)

        ce_fn = try_compact(() -> _MyFunctor{Int, String}(1)(2.5); root = dirname(@__DIR__))
        s_fn = format_stacktrace(ce_fn.backtrace; root = dirname(@__DIR__), signatures = :short)
        @test occursin("(::_MyFunctor)(y::Float64)", s_fn)
        @test !occursin("Int64, String", s_fn)

        s_full = format_stacktrace(ce.backtrace; root = dirname(@__DIR__), signatures = :full)
        @test occursin("_param_throw", s_full)
        @test occursin("Float64, String", s_full)
        @test !occursin("MethodInstance for ", s_full)

        s_none = format_stacktrace(ce.backtrace; root = dirname(@__DIR__), signatures = :none)
        @test occursin("[1] _param_throw @", s_none)

        @test_throws ArgumentError format_signature(stacktrace(ce.backtrace)[1]; signatures = :bogus)
        @test_throws ArgumentError format_stacktrace(ce.backtrace; signatures = :bogus)
        @test_throws ArgumentError format_error(ce.exception, ce.backtrace; signatures = :bogus)

        # Line-count and width capping (UTF-8 safe, including omission summary lines).
        long_ex = ErrorException(join(["line $i " * "α"^50 for i in 1:25], '\n'))
        capped = format_error(long_ex; max_error_lines = 4, max_width = 30)
        @test occursin("error lines omitted)", capped)
        @test all(l -> length(l) <= 30, split(chomp(capped), '\n'))
        tiny_cap = format_error(ErrorException("x\ny\nz"); max_error_lines = 1, max_width = 3)
        @test all(l -> length(l) <= 3, split(chomp(tiny_cap), '\n'))

        # TaskFailedException embedded stacktrace filtering.
        t = @async _recurse_throw(4)
        tex = try
            fetch(t)
        catch e
            e
        end
        t_out = format_error(tex; root = dirname(@__DIR__), max_frames = 4)
        @test occursin("TaskFailedException", t_out)
        @test occursin("nested task error:", t_out)
        @test occursin("_recurse_throw", t_out)
        @test occursin("(×4)", t_out)

        # LoadError embedded path contraction and nested TaskFailedException filtering.
        le = LoadError(joinpath(dirname(@__DIR__), "test", "runtests.jl"), 42, tex)
        le_out = format_error(le; root = dirname(@__DIR__))
        @test occursin("LoadError:", le_out)
        @test occursin("test/runtests.jl:42", le_out)
        @test occursin("_recurse_throw", le_out)

        # CompositeException embedded stacktrace filtering.
        cex = CompositeException([tex, ArgumentError("second")])
        cex_out = format_error(cex; root = dirname(@__DIR__), max_frames = 4)
        @test occursin("TaskFailedException", cex_out)
        @test occursin("_recurse_throw", cex_out)
        @test occursin("1 more exception", cex_out)

        # Double-compaction idempotence: compact_text(format_error(...)) preserves output.
        once = format_error(ce.exception, ce.backtrace; root = dirname(@__DIR__))
        twice = compact_text(once; root = dirname(@__DIR__))
        @test twice == once

        # Chained ExceptionStack formatting.
        exstack = try
            try
                error("root cause")
            catch
                error("wrapper error")
            end
        catch
            Base.current_exceptions()
        end
        chain_out = format_error(exstack; root = dirname(@__DIR__))
        @test occursin("wrapper error", chain_out)
        @test occursin("caused by:", chain_out)
        @test occursin("root cause", chain_out)
    end

    @testset "@compact & compact_err" begin
        @test (@compact 1 + 2) == 3

        # @compact returns a CompactError with forwarded options (no silent nothing return).
        ce = @compact max_frames=Int32(3) max_width=Int32(120) error("compact fail")
        @test ce isa CompactError
        @test ce.exception isa ErrorException
        @test ce.options.max_frames == 3
        rendered = sprint(show, MIME"text/plain"(), ce)
        @test occursin("compact fail", rendered)
        @test occursin("Stacktrace:", rendered)

        # try_compact / CompactStackTraces frames (including module-less macro expansion in src/format.jl)
        # are dropped even when root is CompactStackTraces.jl itself.
        res_tc = try_compact(() -> _recurse_throw(2); root = dirname(@__DIR__))
        tc_plain = sprint(show, MIME"text/plain"(), res_tc)
        @test occursin("_recurse_throw", tc_plain)
        @test !occursin("try_compact", tc_plain)
        @test !occursin("src/format.jl", tc_plain)

        # Dev'd dropped packages (e.g. ~/dev/TestItemRunner.jl/src/...) are also filtered when module-less.
        synth_dev = [
            StackTraces.StackFrame(:check, Symbol("/proj/src/a.jl"), 10, nothing, false, true, 0),
            StackTraces.StackFrame(Symbol("macro expansion"), Symbol("~/dev/TestItemRunner.jl/src/TestItemRunner.jl"), 258, nothing, false, true, 0),
        ]
        @test length(filter_stacktrace(synth_dev; root = "/proj")) == 1

        # InterruptException is rethrown by both try_compact and @compact.
        @test_throws InterruptException try_compact(() -> throw(InterruptException()))
        @test_throws InterruptException (@compact throw(InterruptException()))

        # Chained exceptions caught by @compact preserve `caused by:` and honor `index`.
        ce_chain = @compact root=dirname(@__DIR__) begin
            try
                error("inner boom")
            catch
                error("outer boom")
            end
        end
        idx_buf = IOBuffer()
        compact_err(idx_buf, ce_chain)
        idx_full = String(take!(idx_buf))
        @test occursin("outer boom", idx_full) && occursin("caused by:", idx_full) && occursin("inner boom", idx_full)
        compact_err(idx_buf, ce_chain; index = 1)
        idx_top = String(take!(idx_buf))
        @test occursin("outer boom", idx_top) && !occursin("inner boom", idx_top)

        # format_error(ce; ...) unwraps CompactError and overrides options while preserving existing ones.
        ce_override = format_error(res_tc; max_frames = 1, signatures = :none)
        @test !occursin("CompactError(", ce_override) && occursin("[1] _recurse_throw @", ce_override) && occursin("hidden)", ce_override)

        # Eager option validation
        @test_throws ArgumentError macroexpand(@__MODULE__, :(@compact bad_arg error("x")))
        @test_throws ArgumentError macroexpand(@__MODULE__, :(@compact bogus_opt=1 1 + 1))
        @test_throws ArgumentError (@compact signatures=:bogus 1 + 1)

        buf = IOBuffer()
        try
            error("inside catch")
        catch
            compact_err(buf; root = dirname(@__DIR__))
        end
        s = String(take!(buf))
        @test occursin("inside catch", s)
        @test occursin("Stacktrace:", s)
    end

    @testset "compact_text" begin
        raw = """
        MethodError: no method matching foo(::MyType{A, B, C})
        Closest candidates are:
          foo(::Int)
           @ Base int.jl:1
        Stacktrace:
          [1] foo(x::MyType{A, B, C})
            @ MyPkg ~/proj/src/foo.jl:12:5
          [2] _broadcast_getindex(bc::Base.Broadcast.Broadcasted{Int, Tuple{Int}})
            @ Base.Broadcast broadcast.jl:677 [inlined]
          [3] top-level scope
            @ ~/proj/test/runtests.jl:44
        ┌ [4] run_node!(node::TestItemRunner.TestItemTree)
        │   @ TestItemRunner ~/.julia/packages/TestItemRunner/uGBn3/src/TestItemRunner.jl:703
        └ [5] run_tests()
            @ TestItemRunner ~/.julia/packages/TestItemRunner/uGBn3/src/TestItemRunner.jl:736
        """
        proj_root = joinpath(homedir(), "proj")
        out = compact_text(raw; root = proj_root)
        @test occursin("[1] foo(x::MyType) @ MyPkg src/foo.jl:12:5", out)
        @test occursin("[2] top-level scope @ test/runtests.jl:44", out)
        @test !occursin("Base.Broadcast", out)
        @test !occursin("TestItemRunner", out)
        @test occursin("3 frames hidden", out)

        # Single-line format_error output is parsed and filtered by drop_modules.
        single_line = """
        ArgumentError: bad
        Stacktrace:
          [1] check(::Int64) @ Main src/a.jl:4 [inlined]
          [2] helper(::Int64) @ NoisyMod ~/.julia/packages/NoisyMod/abc12/src/NoisyMod.jl:9
          [3] caller(::Int64) @ MyPkg ~/proj/src/b.jl:12
        """
        filtered_sl = compact_text(
            single_line;
            root = proj_root,
            drop_modules = (:NoisyMod,),
        )
        @test occursin("[1] check(::Int64) @ Main src/a.jl:4 [inlined]", filtered_sl)
        @test !occursin("NoisyMod", filtered_sl)
        @test occursin("[2] caller(::Int64) @ MyPkg src/b.jl:12", filtered_sl)
        @test occursin("1 frame hidden", filtered_sl)

        # keep_modules works identically in compact_text.
        kept_mod = compact_text(
            single_line;
            root = "/other/root",
            keep_modules = (:NoisyMod,),
        )
        @test occursin("NoisyMod", kept_mod)
        @test !occursin("caller(::Int64)", kept_mod)

        # Box-drawn repetition lines preserve (×N) for both Julia 1.14 ("repeated") and 1.10-1.13 ("repeats").
        rep_raw = """
        ErrorException: boom
        Stacktrace:
          [1] error(s::String)
            @ Base error.jl:56
        ┌ [2] f(n::Int64)
        │   @ Main ~/proj/src/rec.jl:2
        ╰──── repeated 6 times
        ┌ [8] g(n::Int64)
        │   @ Main ~/proj/src/rec.jl:5
        ╰──── repeats 3 times
          [11] h(n::Int64) (repeats 4 times)
            @ Main ~/proj/src/rec.jl:8
          [15] top-level scope
            @ ~/proj/test/runtests.jl:10
        """
        rep_out = compact_text(rep_raw; root = proj_root)
        @test occursin("[2] f(n::Int64) @ Main src/rec.jl:2 (×6)", rep_out)
        @test occursin("[3] g(n::Int64) @ Main src/rec.jl:5 (×3)", rep_out)
        @test occursin("[4] h(n::Int64) @ Main src/rec.jl:8 (×4)", rep_out)

        # UTF-8 characters immediately before [inlined] or (×N) don't cause StringIndexError.
        utf8_trace = "Stacktrace:\n  [1] α @ Main Σ [inlined] (×2)\n"
        utf8_out = compact_text(utf8_trace)
        @test occursin("α @ Main Σ [inlined] (×2)", utf8_out)

        # Multi-paragraph error respects max_error_lines (blank lines don't reset counter).
        multi_para = "para 1 line 1\npara 1 line 2\n\npara 2 line 1\npara 2 line 2\n\npara 3 line 1"
        mp_out = compact_text(multi_para; max_error_lines = 3)
        @test occursin("para 1 line 1", mp_out)
        @test !occursin("para 2 line 1", mp_out)
        @test occursin("4 error lines omitted)", mp_out)

        # ANSI-colored stacktraces, CRLF endings, where-clause stripping, signatures (:none/:short/:full), and legacy repeats.
        bt_color = try
            _recurse_throw(2)
        catch
            catch_backtrace()
        end
        raw_ansi = sprint(io -> Base.show_backtrace(IOContext(io, :color => true), bt_color))
        ansi_out = compact_text(raw_ansi; root = dirname(@__DIR__))
        @test !occursin('\e', ansi_out)
        @test occursin("[1] _recurse_throw(n::Int64)", ansi_out)
        @test occursin("hidden)", ansi_out)

        old_rep = "ErrorException: boom\r\nStacktrace:\r\n  [1] f(x::T) where {T<:Real}\r\n    @ MyPkg ~/proj/src/a.jl:1\r\n  [2] (::_MyFunctor{Int, String})(y::Float64)\r\n    @ MyPkg ~/proj/src/a.jl:2\r\n--- the last 2 lines are repeated 4 more times ---\r\n"
        old_short = compact_text(old_rep; root = proj_root)
        @test !occursin('\r', old_short)
        @test occursin("[1] f(x::T) @ MyPkg src/a.jl:1 (×5)", old_short)
        @test !occursin("where", old_short)
        @test occursin("[2] (::_MyFunctor)(y::Float64) @ MyPkg src/a.jl:2 (×5)", old_short)

        old_full = compact_text(old_rep; root = proj_root, signatures = :full)
        @test occursin("where {T<:Real}", old_full)
        @test occursin("_MyFunctor{Int, String}", old_full)

        old_none = compact_text(old_rep; root = proj_root, signatures = :none)
        @test occursin("[1] f @ MyPkg src/a.jl:1 (×5)", old_none)
        @test occursin("[2] (::_MyFunctor) @ MyPkg src/a.jl:2 (×5)", old_none)

        # OSC 8 terminal hyperlinks and singular legacy repeat lines.
        osc_rep = "ErrorException: link\nStacktrace:\n  [1] f(x::Int)\n    @ MyPkg \e]8;;file:///Users/u/proj/src/a.jl\e\\~/proj/src/a.jl:12\e]8;;\e\\\n--- the last line is repeated 1 more time ---\n"
        osc_out = compact_text(osc_rep; root = proj_root)
        @test !occursin('\e', osc_out) && occursin("[1] f(x::Int) @ MyPkg src/a.jl:12 (×2)", osc_out)
    end

    @testset "CompactTestSet" begin
        # Compatibility fields for TestItemRunner.has_failure and print_result kwarg.
        @test :results in fieldnames(CompactTestSet)
        raw_ts = CompactTestSet("probe")
        @test raw_ts.results === raw_ts.inner.results
        silent_out = mktemp() do _, io
            redirect_stdout(io) do
                Test.record(raw_ts, Test.Fail(:test, "1 == 2", "1 == 2", false, nothing, LineNumberNode(1), false); print_result = false)
            end
            flush(io)
            seekstart(io)
            read(io, String)
        end
        @test isempty(silent_out)
        @test length(raw_ts.results) == 1

        # Passing testset (including nested) and option inheritance.
        inherited_opts = Ref{NamedTuple}()
        overridden_opts = Ref{NamedTuple}()
        ts = @testset CompactTestSet max_frames=3 max_width=80 "outer" begin
            @test 1 + 1 == 2
            @testset "child_inherit" begin
                inherited_opts[] = Test.get_testset().options
                @test true
            end
            @testset CompactTestSet max_frames=5 "child_override" begin
                overridden_opts[] = Test.get_testset().options
                @test true
            end
        end
        @test ts isa Test.DefaultTestSet
        @test inherited_opts[].max_frames == 3
        @test inherited_opts[].max_width == 80
        @test overridden_opts[].max_frames == 5
        @test overridden_opts[].max_width == 80
    end
end

# Top-level CompactTestSet test (outside outer @testset so get_testset_depth() == 0).
let
    threw = false
    out = mktemp() do _, io
        redirect_stdout(io) do
            try
                @testset CompactTestSet max_frames=3 "failing" begin
                    @test 1 == 2
                    @testset "nested_failing" begin
                        @test _recurse_throw(2) == 0
                    end
                end
            catch e
                threw = e isa Test.TestSetException
            end
        end
        flush(io)
        seekstart(io)
        read(io, String)
    end
    @assert threw "Expected top-level CompactTestSet to throw TestSetException"
    @assert occursin("failing:", out)
    @assert occursin("nested_failing:", out)
    @assert occursin("_recurse_throw", out)
    @assert occursin("Test Summary:", out)
    @assert !occursin("stdlib/Test/src/Test.jl", out)
end
