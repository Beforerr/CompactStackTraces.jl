"""
    CompactTestSet(desc; kwargs...) <: Test.AbstractTestSet

Drop-in `Test.AbstractTestSet` that wraps `Test.DefaultTestSet` and prints compact, filtered failure/error blocks.

Nested compact testsets inherit [`compact_text`](@ref) options and `failfast` unless overridden.
Other keywords are passed through to `Test.DefaultTestSet`.
"""
struct CompactTestSet <: Test.AbstractTestSet
    inner::Test.DefaultTestSet
    results::Vector{Any}
    options::NamedTuple
end

function CompactTestSet(desc::AbstractString; failfast = nothing, kwargs...)
    kw = NamedTuple(kwargs)
    opts = _validate_options(kw[filter(in(_OPTION_KEYS), keys(kw))], "CompactTestSet")
    test_opts = Base.structdiff(kw, opts)

    parent = Test.get_testset()
    if parent isa CompactTestSet
        opts = merge(parent.options, opts)
        # DefaultTestSet only inherits failfast from a DefaultTestSet parent.
        isnothing(failfast) && (failfast = parent.inner.failfast)
    end
    inner = Test.DefaultTestSet(desc; failfast, test_opts...)
    return CompactTestSet(inner, inner.results, opts)
end

Test.record(ts::CompactTestSet, t) = Test.record(ts.inner, t)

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
