struct _PathConfig
    root::String
    root_real::String
    home::String
    home_real::String
    depots::Vector{String}
    root_res::Vector{Regex}
    depot_res::Vector{Regex}
    home_res::Vector{Regex}
end

_norm_dir(p::AbstractString) = rstrip(replace(String(p), '\\' => '/'), '/')

_escape_regex(s::AbstractString) = replace(s, r"([\\^$.|?*+()\[\]{}])" => s"\\\1")
_escape_path_regex(p::AbstractString) = replace(_escape_regex(p), '/' => raw"[/\\]")

const _PATH_SEG = raw"[^\s@\"'()\[\]{}=,;<>`:]"
const _PATH_TAIL = "(" * _PATH_SEG * "*)"
const _LEFT_BOUNDARY = raw"(?<![^\s@\"'()\[\]{}=,;<>`:])"
const _TEXT_PATH_PREFIX = raw"(?:~(?:[/\\]" * _PATH_SEG * raw"*)?|[A-Za-z]:[/\\]" * _PATH_SEG * raw"*|(?:(?<!:)/|/(?!/)|\.\.[/\\])" * _PATH_SEG * raw"*)"
const _TEXT_DOTJULIA_PKG_RE = Regex(_LEFT_BOUNDARY * _TEXT_PATH_PREFIX * raw"[/\\]\.julia[/\\]packages[/\\]([^/\\\s]+)[/\\][^/\\\s]+[/\\]" * _PATH_TAIL)
const _TEXT_GENERIC_PKG_RE = Regex(_LEFT_BOUNDARY * _TEXT_PATH_PREFIX * raw"[/\\]packages[/\\]([^/\\\s]+)[/\\](?=[A-Za-z0-9]*[A-Z0-9])[A-Za-z0-9]{5}[/\\]" * _PATH_TAIL)
const _TEXT_STDLIB_RE = Regex(_LEFT_BOUNDARY * raw"(?:" * _TEXT_PATH_PREFIX * raw"[/\\])?share[/\\]julia[/\\]stdlib[/\\]v[0-9.]+[/\\]" * _PATH_TAIL)
const _TEXT_BASE_RE = Regex(_LEFT_BOUNDARY * raw"(?:" * _TEXT_PATH_PREFIX * raw"[/\\])?share[/\\]julia[/\\]base[/\\]" * _PATH_TAIL)
const _TEXT_COMPILER_RE = Regex(_LEFT_BOUNDARY * raw"(?:" * _TEXT_PATH_PREFIX * raw"[/\\])?share[/\\]julia[/\\](Compiler|JuliaLowering)[/\\]" * _PATH_TAIL)

function _norm_path_config(root::AbstractString, home::AbstractString)
    r = _norm_dir(root)
    h = _norm_dir(home)

    r_real = (!isempty(r) && isdir(r)) ? _norm_dir(realpath(r)) : ""
    r_real == r && (r_real = "")

    h_real = (!isempty(h) && isdir(h)) ? _norm_dir(realpath(h)) : ""
    h_real == h && (h_real = "")

    depots = String[]
    for d in Base.DEPOT_PATH
        dn = _norm_dir(d)
        isempty(dn) && continue
        dn in depots || push!(depots, dn)
        if isdir(dn)
            dr = _norm_dir(realpath(dn))
            (!isempty(dr) && !(dr in depots)) && push!(depots, dr)
        end
    end

    root_res = Regex[]
    if !isempty(r)
        push!(root_res, Regex(_LEFT_BOUNDARY * _escape_path_regex(r) * raw"[/\\]" * _PATH_TAIL))
        if !isempty(h) && startswith(r, h * "/")
            rtilde = string("~/", chopprefix(r, h * "/"))
            push!(root_res, Regex(_LEFT_BOUNDARY * _escape_path_regex(rtilde) * raw"[/\\]" * _PATH_TAIL))
        end
    end
    if !isempty(r_real)
        push!(root_res, Regex(_LEFT_BOUNDARY * _escape_path_regex(r_real) * raw"[/\\]" * _PATH_TAIL))
        if !isempty(h_real) && startswith(r_real, h_real * "/")
            rtilde = string("~/", chopprefix(r_real, h_real * "/"))
            push!(root_res, Regex(_LEFT_BOUNDARY * _escape_path_regex(rtilde) * raw"[/\\]" * _PATH_TAIL))
        end
    end

    depot_res = [Regex(_LEFT_BOUNDARY * _escape_path_regex(d) * raw"[/\\]packages[/\\]([^/\\\s]+)[/\\][^/\\\s]+[/\\]" * _PATH_TAIL) for d in depots]

    home_res = Regex[]
    !isempty(h) && push!(home_res, Regex(_LEFT_BOUNDARY * _escape_path_regex(h) * raw"[/\\]" * _PATH_TAIL))
    !isempty(h_real) && push!(home_res, Regex(_LEFT_BOUNDARY * _escape_path_regex(h_real) * raw"[/\\]" * _PATH_TAIL))

    return _PathConfig(r, r_real, h, h_real, depots, root_res, depot_res, home_res)
end

function _expand_tilde(s::AbstractString, cfg::_PathConfig)
    if startswith(s, "~/") && !isempty(cfg.home)
        return string(cfg.home, "/", chopprefix(s, "~/"))
    end
    return String(s)
end

function _compact_path(path::AbstractString, cfg::_PathConfig)
    s = replace(String(path), '\\' => '/')
    expanded = _expand_tilde(s, cfg)

    if !isempty(cfg.root) && startswith(expanded, cfg.root * "/")
        return String(chopprefix(expanded, cfg.root * "/"))
    end
    if !isempty(cfg.root_real) && startswith(expanded, cfg.root_real * "/")
        return String(chopprefix(expanded, cfg.root_real * "/"))
    end

    root_canon = isempty(cfg.root_real) ? cfg.root : cfg.root_real
    if !isempty(root_canon) && (startswith(expanded, "/") || occursin(r"^[A-Za-z]:/", expanded)) && ispath(expanded)
        exp_real = replace(realpath(expanded), '\\' => '/')
        if startswith(exp_real, root_canon * "/")
            return String(chopprefix(exp_real, root_canon * "/"))
        end
    end

    for d in cfg.depots
        prefix = d * "/packages/"
        if startswith(expanded, prefix)
            rest = chopprefix(expanded, prefix)
            m = match(r"^([^/]+)/[^/]+/(.+)$", rest)
            m !== nothing && return string(m.captures[1], "/", m.captures[2])
        end
    end

    m = match(r"(?:^|/)\.julia/packages/([^/]+)/[^/]+/(.+)$", expanded)
    m !== nothing && return string(m.captures[1], "/", m.captures[2])

    m = match(r"(?:^|/)packages/([^/]+)/(?=[A-Za-z0-9]*[A-Z0-9])[A-Za-z0-9]{5}/(.+)$", expanded)
    m !== nothing && return string(m.captures[1], "/", m.captures[2])

    m = match(r"(?:^|/)share/julia/stdlib/v[0-9.]+/(.+)$", expanded)
    m !== nothing && return string("stdlib/", m.captures[1])

    m = match(r"(?:^|/)share/julia/base/(.+)$", expanded)
    m !== nothing && return string("base/", m.captures[1])

    m = match(r"(?:^|/)share/julia/((?:Compiler|JuliaLowering)/.+)$", expanded)
    m !== nothing && return String(m.captures[1])

    if !isempty(cfg.home) && startswith(expanded, cfg.home * "/")
        return string("~/", chopprefix(expanded, cfg.home * "/"))
    end
    if !isempty(cfg.home_real) && startswith(expanded, cfg.home_real * "/")
        return string("~/", chopprefix(expanded, cfg.home_real * "/"))
    end

    return s
end

"""
    compact_path(path; root=pwd(), home=homedir()) -> String

Shorten a file path:
- paths under `root` become repo-relative (`src/foo.jl`)
- depot package paths (`~/.julia/packages/<Pkg>/<slug>/...` or custom depots) become `<Pkg>/...`
- `.../share/julia/stdlib/vX.Y/...` becomes `stdlib/...`
- `.../share/julia/base/...` becomes `base/...`
- other paths under `home` become `~/...`
"""
function compact_path(path::AbstractString; root = pwd(), home = homedir())
    return _compact_path(path, _norm_path_config(root, home))
end

compact_path(path::Symbol; kwargs...) = compact_path(string(path); kwargs...)

function _replace_path_matches(s::String, re::Regex, prefix::Union{String, Nothing}, has_bs::Bool)
    io = nothing
    last_idx = firstindex(s)
    for m in eachmatch(re, s)
        isnothing(io) && (io = IOBuffer())
        write(io, SubString(s, last_idx, prevind(s, m.offset)))
        if isnothing(prefix)
            write(io, m.captures[1], "/")
        elseif !isempty(prefix)
            write(io, prefix)
        end
        tail = m.captures[end]
        if has_bs && occursin('\\', tail)
            for b in codeunits(tail)
                write(io, b == UInt8('\\') ? UInt8('/') : b)
            end
        else
            write(io, tail)
        end
        last_idx = m.offset + ncodeunits(m.match)
    end
    isnothing(io) && return s
    last_idx <= ncodeunits(s) && write(io, SubString(s, last_idx))
    return String(take!(io))
end

function _compact_paths_in_text(str::AbstractString, cfg::_PathConfig)
    s = String(str)
    has_bs = occursin('\\', s)

    for re in cfg.root_res
        s = _replace_path_matches(s, re, "", has_bs)
    end

    for re in cfg.depot_res
        s = _replace_path_matches(s, re, nothing, has_bs)
    end

    s = _replace_path_matches(s, _TEXT_DOTJULIA_PKG_RE, nothing, has_bs)
    s = _replace_path_matches(s, _TEXT_GENERIC_PKG_RE, nothing, has_bs)
    s = _replace_path_matches(s, _TEXT_STDLIB_RE, "stdlib/", has_bs)
    s = _replace_path_matches(s, _TEXT_BASE_RE, "base/", has_bs)
    s = _replace_path_matches(s, _TEXT_COMPILER_RE, nothing, has_bs)

    for re in cfg.home_res
        s = _replace_path_matches(s, re, "~/", has_bs)
    end
    return s
end

"""
    compact_paths_in_text(str; root=pwd(), home=homedir()) -> String

Contract Julia package, stdlib, base, and project paths embedded inside rendered error text.
"""
function compact_paths_in_text(str::AbstractString; root = pwd(), home = homedir())
    return _compact_paths_in_text(str, _norm_path_config(root, home))
end

function _is_under_root(file::Union{Symbol, AbstractString}, cfg::_PathConfig)
    isempty(cfg.root) && return false
    s = replace(string(file), '\\' => '/')
    isempty(s) && return false
    expanded = _expand_tilde(s, cfg)

    startswith(expanded, cfg.root * "/") && return true
    !isempty(cfg.root_real) && startswith(expanded, cfg.root_real * "/") && return true

    root_canon = isempty(cfg.root_real) ? cfg.root : cfg.root_real
    if startswith(expanded, "/") || occursin(r"^[A-Za-z]:/", expanded)
        if !isempty(root_canon) && ispath(expanded)
            exp_real = replace(realpath(expanded), '\\' => '/')
            return startswith(exp_real, root_canon * "/")
        end
        return false
    end

    cand = joinpath(cfg.root, s)
    if isfile(cand)
        cand_real = replace(realpath(cand), '\\' => '/')
        return startswith(cand_real, root_canon * "/")
    end
    return false
end

const _SELF_SRC_DIR = let d = normpath(joinpath(@__DIR__))
    _norm_dir(d)
end
const _SELF_SRC_DIR_REAL = isdir(_SELF_SRC_DIR) ? _norm_dir(realpath(_SELF_SRC_DIR)) : ""

function _infer_root_mod_from_path(loc::AbstractString, raw_file::AbstractString = "", cfg::Union{_PathConfig, Nothing} = nothing)
    startswith(loc, "base/") && return :Base
    startswith(loc, "Compiler/") && return :Compiler
    startswith(loc, "JuliaLowering/") && return :Base
    m = match(r"^stdlib/([^/]+)/", loc)
    m !== nothing && return Symbol(m.captures[1])
    m = match(r"^([^/]+)/src/", loc)
    m !== nothing && return Symbol(m.captures[1])

    raw = replace(String(raw_file), '\\' => '/')
    if !isempty(raw)
        if startswith(raw, _SELF_SRC_DIR * "/") || (!isempty(_SELF_SRC_DIR_REAL) && startswith(raw, _SELF_SRC_DIR_REAL * "/"))
            return :CompactStackTraces
        end
        m = match(r"(?:^|/)([^/]+)\.jl/src/", raw)
        m !== nothing && return Symbol(m.captures[1])
        if cfg !== nothing && !isempty(cfg.root) && !startswith(raw, "/") && !startswith(raw, "~/")
            joined = string(cfg.root, "/", raw)
            if startswith(joined, _SELF_SRC_DIR * "/") || (!isempty(_SELF_SRC_DIR_REAL) && startswith(joined, _SELF_SRC_DIR_REAL * "/"))
                return :CompactStackTraces
            end
            m = match(r"(?:^|/)([^/]+)\.jl/src/", joined)
            m !== nothing && return Symbol(m.captures[1])
        end
    end
    return nothing
end
