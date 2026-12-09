module CompactStackTraces

using Test

export DEFAULT_DROP_MODULES,
    CompactError,
    CompactTestSet,
    compact_err,
    compact_text,
    filter_stacktrace,
    format_error,
    format_stacktrace,
    try_compact,
    @compact

include("paths.jl")
include("filter.jl")
include("format.jl")
include("text.jl")
include("testset.jl")

end
