module CompactStackTraces

Base.Experimental.@optlevel 1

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

@static if VERSION >= v"1.11"
    eval(Meta.parse("public compact_path, compact_paths_in_text, format_signature"))
end

include("paths.jl")
include("filter.jl")
include("format.jl")
include("text.jl")
include("testset.jl")

end
