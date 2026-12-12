module CompactStackTraces

Base.Experimental.@optlevel 1

using Test

export CompactTestSet, compact_err, format_error

@static if VERSION >= v"1.11"
    eval(Meta.parse("public DEFAULT_DROP_MODULES, compact_text, format_stacktrace"))
end

include("paths.jl")
include("filter.jl")
include("format.jl")
include("text.jl")
include("testset.jl")

end
