"""
    CompactTestSet(desc; verbose=false, showtiming=true, failfast=false, kwargs...) <: Test.AbstractTestSet

Drop-in `Test.AbstractTestSet` that wraps `Test.DefaultTestSet` and prints compact, filtered failure/error blocks.
"""
struct CompactTestSet <: Test.AbstractTestSet
    inner::Test.DefaultTestSet
    results::Vector{Any}
    options::NamedTuple
end

function CompactTestSet(
    desc::AbstractString;
    verbose = false,
    showtiming = true,
    failfast = false,
    kwargs...,
)
    inner = Test.DefaultTestSet(desc; verbose, showtiming, failfast)
    parent = Test.get_testset()
    opts = parent isa CompactTestSet ? merge(parent.options, NamedTuple(kwargs)) : NamedTuple(kwargs)
    return CompactTestSet(inner, inner.results, opts)
end

Test.record(ts::CompactTestSet, t::Test.Pass) = Test.record(ts.inner, t)
Test.record(ts::CompactTestSet, t::Test.Broken) = Test.record(ts.inner, t)
Test.record(ts::CompactTestSet, t::Test.AbstractTestSet) = Test.record(ts.inner, t)
Test.record(ts::CompactTestSet, t::Test.LogTestFailure) = Test.record(ts.inner, t)

function Test.record(
    ts::CompactTestSet,
    t::Union{Test.Fail, Test.Error};
    print_result = Test.TESTSET_PRINT_ENABLE[],
)
    if print_result && (!(t isa Test.Error) || t.test_type !== :test_interrupted)
        println()
        print(ts.inner.description, ": ")
        println(compact_text(string(t); ts.options...))
    end
    return Test.record(ts.inner, t; print_result = false)
end

Test.finish(ts::CompactTestSet; kwargs...) = Test.finish(ts.inner; kwargs...)
