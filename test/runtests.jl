using Test
using CompactStackTraces
using CompactStackTraces: compact_path, compact_paths_in_text, compact_text,
    filter_stacktrace, format_stacktrace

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

_def_throw(x::Int, y::Int = 1, z::Int = 2) = throw(ArgumentError("def bad: $(x + y + z)"))

struct _MyFunctor{A, B}
    bias::A
end
(f::_MyFunctor)(y::Float64) = throw(ArgumentError("functor: $(f.bias + y)"))

function _capture_stdout(f)
    mktemp() do _, io
        redirect_stdout(f, io)
        flush(io)
        seekstart(io)
        read(io, String)
    end
end

@testset "CompactStackTraces" begin
    @testset "compact_path & compact_paths_in_text" begin
        root = "/Users/dev/MyPkg.jl"
        home = homedir()

        @test compact_path("~/MyPkg.jl/test/runtests.jl"; root = joinpath(home, "MyPkg.jl")) == "test/runtests.jl"
        @test compact_path("~/.julia/packages/TestItemRunner/uGBn3/src/TestItemRunner.jl"; root) ==
            "TestItemRunner/src/TestItemRunner.jl"
        @test compact_path(
            "/Users/dev/.julia/juliaup/julia-1.14/share/julia/stdlib/v1.14/Test/src/Test.jl";
            root,
        ) == "stdlib/Test/src/Test.jl"
        @test compact_path("/opt/julia/share/julia/base/loading.jl"; root) == "base/loading.jl"
        @test compact_path("../usr/share/julia/JuliaLowering/src/eval.jl"; root) == "JuliaLowering/src/eval.jl"
        @test compact_path(joinpath(home, "other", "script.jl"); root) == "~/other/script.jl"
        @test compact_path(Symbol("broadcast.jl"); root) == "broadcast.jl"

        # Non-ASCII root and home paths (UTF-8 safe).
        u_home = "/Users/üser/日本語"
        u_root = "/Users/üser/日本語/MyPkg.jl"
        u_cfg = CompactStackTraces._norm_path_config(u_root, u_home)
        @test compact_path("/Users/üser/日本語/MyPkg.jl/src/a.jl"; root = u_root) == "src/a.jl"
        @test CompactStackTraces._compact_paths_in_text(
            "at ~/MyPkg.jl/src/a.jl and /Users/üser/日本語/other/b.jl",
            u_cfg,
        ) == "at src/a.jl and ~/other/b.jl"

        # Custom depot paths (generic 5-char slug and Base.DEPOT_PATH).
        @test compact_path("/opt/custom_depot/packages/Foo/uGBn3/src/Foo.jl"; root) == "Foo/src/Foo.jl"
        push!(Base.DEPOT_PATH, "/srv/special-depot")
        try
            @test compact_path("/srv/special-depot/packages/Bar/customslug/src/Bar.jl"; root) == "Bar/src/Bar.jl"
            @test compact_paths_in_text("at (/srv/special-depot/packages/Bar/customslug/src/Bar.jl:7)"; root) ==
                "at (Bar/src/Bar.jl:7)"
        finally
            pop!(Base.DEPOT_PATH)
        end

        # Delimiters before paths are preserved in compact_paths_in_text.
        txt = "Error at (/Users/dev/.julia/packages/Foo/abc12/src/Foo.jl:3), file=[/Users/dev/MyPkg.jl/test/a.jl:10]"
        out = compact_paths_in_text(txt; root)
        @test out == "Error at (Foo/src/Foo.jl:3), file=[test/a.jl:10]"

        # Left-boundary anchoring prevents corrupting substring matches, URLs, and relative project paths.
        @test compact_paths_in_text("/var/app/foo.jl"; root = "/app") == "/var/app/foo.jl"
        @test compact_paths_in_text("/backup$home/a.jl"; root) == "/backup$home/a.jl"
        @test compact_paths_in_text("https://host/packages/Foo/A1234/src/Foo.jl"; root) ==
            "https://host/packages/Foo/A1234/src/Foo.jl"
        @test compact_paths_in_text("/project/pkg/packages/Foo/A1234/src/f.jl"; root = "/project") ==
            "pkg/packages/Foo/A1234/src/f.jl"

        # Windows backslash paths in text (LoadError, depot, stdlib, home) without touching non-path escapes.
        w_root = "D:\\a\\MyPkg.jl\\MyPkg.jl"
        w_home = "C:\\Users\\runner"
        w_cfg = CompactStackTraces._norm_path_config(w_root, w_home)
        @test CompactStackTraces._compact_paths_in_text(
            "in expression starting at D:\\a\\MyPkg.jl\\MyPkg.jl\\test\\runtests.jl:42 and C:\\Users\\runner\\.julia\\packages\\Foo\\AbC12\\src\\bar.jl:5 and C:\\julia\\share\\julia\\stdlib\\v1.11\\Test\\src\\Test.jl:9 and C:\\Users\\runner\\other\\x.jl:1 (r\"\\d+\")",
            w_cfg,
        ) == "in expression starting at test/runtests.jl:42 and Foo/src/bar.jl:5 and stdlib/Test/src/Test.jl:9 and ~/other/x.jl:1 (r\"\\d+\")"

        # Symlink mismatch & relative path under root.
        mktempdir() do dir
            sub = joinpath(dir, "real_proj")
            mkpath(joinpath(sub, "src"))
            f = joinpath(sub, "src", "mod.jl")
            write(f, "# empty\n")
            link = joinpath(dir, "link_proj")
            symlink(sub, link)
            @test compact_path(joinpath(link, "src", "mod.jl"); root = sub) == "src/mod.jl"
            @test compact_path(f; root = link) == "src/mod.jl"
        end
    end

    @testset "filter_stacktrace & format_stacktrace" begin
        bt = try
            _recurse_throw(5)
        catch
            catch_backtrace()
        end

        st = filter_stacktrace(bt; root = dirname(@__DIR__), max_frames = 10)
        @test st[1].func === :_recurse_throw
        # Boundary frame (throw line) + recursive frames (call line) collapsed into one.
        @test count(f -> f.func === :_recurse_throw, st) == 2
        # The runtime's real driver frames are cut
        if VERSION >= v"1.14.0-"
            @test !any(f -> f.func === :_start, filter_stacktrace(bt; drop_modules = (), max_frames = nothing))
        end

        rendered = format_stacktrace(bt; root = dirname(@__DIR__), max_frames = 5)
        @test occursin("_recurse_throw(n::Int64)", rendered)
        @test occursin("(×5)", rendered)
        @test occursin("test/runtests.jl", rendered)

        # Boundary frame in Base is preserved even though Base is in drop_modules; keep_modules keeps more.
        bt_base = try
            getindex([1, 2], 10)
        catch
            catch_backtrace()
        end
        st_base = filter_stacktrace(bt_base; root = dirname(@__DIR__))
        @test occursin("Base", format_stacktrace(bt_base; root = dirname(@__DIR__)))
        @test length(filter_stacktrace(bt_base; root = dirname(@__DIR__), keep_modules = (Base,), max_frames = nothing)) > length(st_base)

        # Module-less frames from stdlib, Compiler, depot/dev'd dropped packages are filtered by path.
        synth = [
            StackTraces.StackFrame(:check, Symbol("/proj/src/a.jl"), 10, nothing, false, true, 0),
            StackTraces.StackFrame(Symbol("macro expansion"), Symbol("/opt/julia/share/julia/stdlib/v1.14/REPL/src/REPL.jl"), 366, nothing, false, true, 0),
            StackTraces.StackFrame(Symbol("macro expansion"), Symbol("~/.julia/packages/TestItemRunner/uGBn3/src/TestItemRunner.jl"), 258, nothing, false, true, 0),
            StackTraces.StackFrame(:infer, Symbol("/opt/julia/share/julia/Compiler/src/typeinfer.jl"), 10, nothing, false, false, 0),
            StackTraces.StackFrame(Symbol("macro expansion"), Symbol("~/dev/TestItemRunner.jl/src/TestItemRunner.jl"), 258, nothing, false, true, 0),
        ]
        filtered = filter_stacktrace(@view(synth[1:end]); root = "/proj")
        @test length(filtered) == 1 && filtered[1].func === :check

        bt_bcast = try
            (x -> throw(ArgumentError("b"))).([1])
        catch
            catch_backtrace()
        end
        @test occursin("Base.Broadcast", format_stacktrace(bt_bcast; root = dirname(@__DIR__), drop_modules = (), max_frames = nothing))
        @test !occursin("Base.Broadcast", format_stacktrace(bt_bcast; root = dirname(@__DIR__), drop_modules = Base.Broadcast, max_frames = nothing))
        @test !occursin("Base.Broadcast", format_stacktrace(bt_bcast; root = dirname(@__DIR__), drop_modules = :Broadcast, max_frames = nothing))
        @test !occursin("Base", format_stacktrace(bt_bcast; root = dirname(@__DIR__), drop_modules = (Base, Core, Test), max_frames = nothing))

        # ExceptionStack input (non-empty, empty, and nothing backtrace).
        exst = try
            _recurse_throw(1)
        catch
            Base.current_exceptions()
        end
        @test filter_stacktrace(exst; root = dirname(@__DIR__))[1].func === :_recurse_throw
        @test isempty(filter_stacktrace(Base.current_exceptions()))

        # Priority capping: throw site > project/interactive > depot dev/ > dep boundary > other dep.
        sf = StackTraces.StackFrame
        st_prio = [
            sf(:dep_throw, Symbol("/u/.julia/packages/DepPkg/AbC12/src/a.jl"), 1),
            sf(:dep_mid, Symbol("/u/.julia/packages/DepPkg/AbC12/src/b.jl"), 2),
            sf(:dep_entry, Symbol("/u/.julia/packages/DepPkg/AbC12/src/c.jl"), 3),
            sf(:dev_call, Symbol("~/.julia/dev/DevPkg/src/dev.jl"), 4),
            sf(:proj_call, Symbol("/proj/src/user.jl"), 5),
            sf(:repl_top, Symbol("REPL[1]"), 6),
            sf(:nb_top, Symbol("In[1]"), 7),
        ]
        names(k; kw...) = [f.func for f in filter_stacktrace(st_prio; root = "/proj", max_frames = k, kw...)]
        @test isempty(names(0))
        @test names(3) == [:dep_throw, :proj_call, :repl_top]
        @test names(4) == [:dep_throw, :proj_call, :repl_top, :nb_top]
        @test names(5) == [:dep_throw, :dev_call, :proj_call, :repl_top, :nb_top]
        @test names(6) == [:dep_throw, :dep_entry, :dev_call, :proj_call, :repl_top, :nb_top]
        @test names(nothing; keep_modules = :DepPkg) == [:dep_throw, :dep_mid, :dep_entry, :proj_call, :repl_top, :nb_top]

        c_frame = StackTraces.StackFrame(:jl_apply, Symbol("c.c"), 1, nothing, true, false, 0)
        st_gap = [
            c_frame,
            sf(:a, Symbol("src/a.jl"), 1),
            sf(:dropped, Symbol("/opt/julia/share/julia/base/broadcast.jl"), 2),
            sf(:a, Symbol("src/a.jl"), 1),
            (sf(:pad, Symbol("/opt/julia/share/julia/base/broadcast.jl"), i) for i in 1:6)...,
            sf(:bottom, Symbol("src/b.jl"), 10),
        ]
        gap_out = format_stacktrace(st_gap; max_frames = nothing)
        @test gap_out == "   [1] a @ src/a.jl:1\n   [3] a @ src/a.jl:1\n  [10] bottom @ src/b.jl:10\n"
        @test format_stacktrace(st_gap; max_frames = 2) ==
            "  [1] a @ src/a.jl:1\n  [3] a @ src/a.jl:1\n  … (7 frames hidden)\n"

        # cut frames at and below the REPL eval entry
        st_repl = [
            sf(:error, Symbol("error.jl"), 56),
            sf(Symbol("top-level scope"), Symbol("REPL[1]"), 2),
            sf(:eval, Symbol("boot.jl"), 489),
            sf(:__repl_entry_client_eval, Symbol("client.jl"), 179),
            sf(:eval_user_input, Symbol("/opt/julia/share/julia/stdlib/v1.14/REPL/src/REPL.jl"), 150),
        ]
        @test [f.func for f in filter_stacktrace(st_repl; drop_modules = ())] == [:error, Symbol("top-level scope")]

        @test isempty(filter_stacktrace(Base.ExceptionStack(Any[(exception = ErrorException("x"), backtrace = nothing)])))
    end

    @testset "format_signature & format_error" begin
        empty_stack = Base.current_exceptions()
        @test_throws ArgumentError format_error(empty_stack; max_frames = -1)
        @test_throws ArgumentError format_error(empty_stack; root = 42)
        @test_throws ArgumentError format_error(empty_stack; bogus = true)
        @test_throws ArgumentError compact_err(devnull, empty_stack; max_frames = true)

        ex, bt = try
            _param_throw(_BigParam{Int, Float64, String}(42))
        catch e
            e, catch_backtrace()
        end
        s_short = format_error(ex, bt; root = dirname(@__DIR__))
        @test sprint(io -> format_error(io, ex, bt; root = dirname(@__DIR__))) == s_short
        @test occursin("DomainError", s_short)
        @test occursin("_param_throw(v::_BigParam)", s_short)
        @test !occursin("Float64, String", s_short)

        # Keyword function and callable struct (functor) demangling in :short mode.
        bt_kw = try _kw_throw(3; scale = 2.0) catch; catch_backtrace() end
        s_kw = format_stacktrace(bt_kw; root = dirname(@__DIR__), signatures = :short)
        @test occursin("_kw_throw(x::Int64; scale::Float64)", s_kw)
        @test !occursin("#_kw_throw#", s_kw)
        @test count("_kw_throw", s_kw) == 1  # kwcall sorter frame dropped
        bt_def = try _def_throw(1) catch; catch_backtrace() end
        @test !occursin("(×2)", format_stacktrace(bt_def; root = dirname(@__DIR__)))

        bt_fn = try _MyFunctor{Int, String}(1)(2.5) catch; catch_backtrace() end
        s_fn = format_stacktrace(bt_fn; root = dirname(@__DIR__), signatures = :short)
        @test occursin("(::_MyFunctor)(y::Float64)", s_fn)
        @test !occursin("Int64, String", s_fn)

        s_full = format_stacktrace(bt; root = dirname(@__DIR__), signatures = :full)
        @test occursin("_param_throw", s_full)
        @test occursin("Float64, String", s_full)
        @test !occursin("MethodInstance for ", s_full)

        s_none = format_stacktrace(bt; root = dirname(@__DIR__), signatures = :none)
        @test occursin("[1] _param_throw @", s_none)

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

        @test compact_text(s_short; root = dirname(@__DIR__)) == s_short
    end

    @testset "compact_err" begin
        stack = try
            try
                error("inner boom")
            catch
                error("outer boom")
            end
        catch
            current_exceptions()
        end
        chain = format_error(stack)
        @test occursin(r"^outer boom.*caused by:.*inner boom"s, chain)
        @test sprint(compact_err, stack) == "ERROR: " * chain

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
        @test occursin("[1] foo(x::MyType) @ MyPkg src/foo.jl:12:5\n  [3] top-level scope @ test/runtests.jl:44\n  … (2 frames hidden)", out)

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
        @test occursin("  [3] caller(::Int64) @ MyPkg src/b.jl:12", filtered_sl)
        @test !occursin("hidden)", filtered_sl)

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
        @test occursin("[8] g(n::Int64) @ Main src/rec.jl:5 (×3)", rep_out)
        @test occursin("[11] h(n::Int64) @ Main src/rec.jl:8 (×4)", rep_out)
        @test compact_text(rep_out) == rep_out

        # UTF-8 characters immediately before [inlined] or (×N) don't cause StringIndexError.
        utf8_trace = "Stacktrace:\n  [1] α @ Main Σ [inlined] (×2)\n"
        utf8_out = compact_text(utf8_trace)
        @test occursin("α @ Main Σ [inlined] (×2)", utf8_out)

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
        @test occursin("… (10 frames hidden)", compact_text(old_rep; root = proj_root, max_frames = 0))

        # Multi-frame box-drawn cycle spans cycle_len * rep_n frames for trailing hidden counts and doesn't merge across dropped cycle members.
        cycle_raw = """
        Stacktrace:
          [1] error(s::String)
            @ Base error.jl:56
        ┌ [2] f(n::Int64)
        │   @ Main ~/proj/src/rec.jl:2
        ├ [3] g(n::Int64)
        │   @ Base base/essentials.jl:10
        ╰──── repeated 60 times
          [122] f(n::Int64)
            @ Main ~/proj/src/rec.jl:2
          [123] top-level scope
            @ ~/proj/test/runtests.jl:4
        """
        @test compact_text(cycle_raw; root = proj_root, max_frames = 2) ==
            "Stacktrace:\n  [1] error(s::String) @ Base error.jl:56\n  [2] f(n::Int64) @ Main src/rec.jl:2 (×60)\n  … (2 frames hidden)\n"
        @test compact_text(cycle_raw; root = proj_root, max_frames = nothing) ==
            "Stacktrace:\n    [1] error(s::String) @ Base error.jl:56\n    [2] f(n::Int64) @ Main src/rec.jl:2 (×60)\n  [122] f(n::Int64) @ Main src/rec.jl:2\n  [123] top-level scope @ test/runtests.jl:4\n"

        # OSC 8 terminal hyperlinks and singular legacy repeat lines.
        osc_rep = "ErrorException: link\nStacktrace:\n  [1] f(x::Int)\n    @ MyPkg \e]8;;file:///Users/u/proj/src/a.jl\e\\~/proj/src/a.jl:12\e]8;;\e\\\n--- the last line is repeated 1 more time ---\n"
        osc_out = compact_text(osc_rep; root = proj_root)
        @test !occursin('\e', osc_out) && occursin("[1] f(x::Int) @ MyPkg src/a.jl:12 (×2)", osc_out)

        # Priority capping
        deep_dep = """
        ErrorException: deep
        Stacktrace:
          [1] dep_throw() @ DepPkg ~/.julia/packages/DepPkg/AbC12/src/a.jl:1
          [2] dep_mid() @ DepPkg ~/.julia/packages/DepPkg/AbC12/src/b.jl:2
          [3] dep_entry() @ DepPkg ~/.julia/packages/DepPkg/AbC12/src/c.jl:3
          [4] user_call() @ MyPkg ~/proj/src/user.jl:10
        """
        deep_out = compact_text(deep_dep; root = proj_root, max_frames = 3)
        @test occursin("[1] dep_throw() @ DepPkg DepPkg/src/a.jl:1\n  [3] dep_entry() @ DepPkg DepPkg/src/c.jl:3\n  [4] user_call() @ MyPkg src/user.jl:10", deep_out)
        @test occursin("Stacktrace:\n  … (4 frames hidden)", compact_text(deep_out; max_frames = 0))

        # Re-compacting a trace with relative project paths preserves project priority.
        repo_root = dirname(@__DIR__)
        repo_out = compact_text(replace(deep_dep, "~/proj/src/user.jl" => joinpath(repo_root, "src", "filter.jl")); root = repo_root, max_frames = 3)
        @test occursin("[1] dep_throw() @ DepPkg DepPkg/src/a.jl:1\n  [4] user_call() @ MyPkg src/filter.jl:10", compact_text(repo_out; root = repo_root, max_frames = 2))

        # Non-adjacent identical frames are not collapsed; sparse numbers round-trip and drive trailing hidden counts.
        cross_gap = "Stacktrace:\n  [1] step() @ MyPkg src/a.jl:1\n  [2] invoke() @ Base base/essentials.jl:10\n  [3] step() @ MyPkg src/a.jl:1\n"
        @test compact_text(cross_gap) == "Stacktrace:\n  [1] step() @ MyPkg src/a.jl:1\n  [3] step() @ MyPkg src/a.jl:1\n"
        sparse = "Stacktrace:\n  [1] step() @ MyPkg src/a.jl:1\n  [9] step() @ MyPkg src/a.jl:1\n"
        @test compact_text(sparse) == sparse
        @test compact_text(sparse; max_frames = 1) == "Stacktrace:\n  [1] step() @ MyPkg src/a.jl:1\n  … (8 frames hidden)\n"
    end

    @testset "CompactTestSet" begin
        # Compatibility fields for TestItemRunner.has_failure and print_result kwarg.
        raw_ts = CompactTestSet("probe")
        failure = Test.Fail(:test, "1 == 2", "1 == 2", false, LineNumberNode(1))
        silent_out = _capture_stdout() do
            Test.record(raw_ts, failure; print_result = false)
        end
        @test isempty(silent_out)
        @test only(raw_ts.results) === failure

        ts = @testset CompactTestSet max_frames=3 signatures=:none failfast=true "outer" begin
            @testset CompactTestSet max_frames=5 "child" begin
                child = Test.get_testset()
                @test child.options.max_frames == 5
                @test child.options.signatures === :none
                @test child.inner.failfast
            end
            @test CompactTestSet("default"; failfast = nothing).inner.failfast
            @test !CompactTestSet("override"; failfast = false).inner.failfast
        end
        @test ts isa Test.DefaultTestSet

        @test_throws ArgumentError CompactTestSet("bad"; signatures = :bogus)
        @test_throws MethodError CompactTestSet("bad"; bogus_opt = 1)
    end
end

# Top-level CompactTestSet test (outside outer @testset so get_testset_depth() == 0).
let
    out = _capture_stdout() do
        @test_throws Test.TestSetException @testset CompactTestSet signatures=:none "outer" begin
            @test 1 == 2
            @testset "inherited" begin
                @test _recurse_throw(2) == 0
            end
            @testset CompactTestSet signatures=:short "overridden" begin
                @test _recurse_throw(2) == 0
            end
        end
    end
    @assert occursin("outer:", out)
    inherited, overridden = split(out, "overridden:"; limit = 2)
    @assert occursin("inherited:", inherited)
    @assert occursin("[1] _recurse_throw @", inherited)
    @assert occursin("_recurse_throw(n::Int64)", overridden)
    @assert occursin("Test Summary:", out)
    @assert !occursin("stdlib/Test/src/Test.jl", out)
end
