# Path resolution and optional Zig native accelerator loading.

const STATE_FILE = Ref{String}("")
const SOCKET_PATH = Ref{String}("")
const UPDATE_INTERVAL = 0.5  # seconds between state refreshes

function _get_project_dir()::String
    proj_path = try
        Base.active_project()
    catch
        nothing
    end
    if !isnothing(proj_path) && isfile(proj_path) && !occursin(".julia/environments", proj_path)
        return dirname(proj_path)
    end
    return pwd()
end

_history_path()::String = get(ENV, "JULIA_HISTORY", joinpath(homedir(), ".julia", "logs", "repl_history.jl"))

# Portable native Zig accelerator resolution:
#   1. ENV["JEMACH_NATIVE_LIB"] (path to library, or 0/none/off/false to disable)
#   2. Artifacts.toml ("jemach_native" prebuilt artifact)
#   3. Local build in zig/zig-out/lib (built via deps/build.jl or `zig build`)
#   4. Pure-Julia fallback
const _zig_lib_handle = Ref{Ptr{Nothing}}(C_NULL)
const _zig_lib_source = Ref{Symbol}(:none)
const _zig_lib_path = Ref{String}("")
const _zig_parse_history_ptr = Ref{Ptr{Nothing}}(C_NULL)
const _zig_escape_json_ptr = Ref{Ptr{Nothing}}(C_NULL)
const _zig_proc_scan_ptr = Ref{Ptr{Nothing}}(C_NULL)

struct _ZigProcScanResult
    content_hash::UInt64
    body_start::UInt32
    body_end::UInt32
    func_line::UInt32
    has_doc::UInt8
    has_imports::UInt8
end

function _find_artifact_native_lib(lib_name::String)::Union{String, Nothing}
    toml = Artifacts.find_artifacts_toml(@__DIR__)
    (isnothing(toml) || !isfile(toml)) && return nothing
    meta = Artifacts.artifact_meta("jemach_native", toml)
    isnothing(meta) && return nothing
    sha = get(meta, "git-tree-sha1", nothing)
    !(sha isa AbstractString) && return nothing
    return try
        hash = Base.SHA1(sha)
        Artifacts.artifact_exists(hash) || return nothing
        dir = Artifacts.artifact_path(hash)
        for candidate in (joinpath(dir, "lib", lib_name), joinpath(dir, lib_name))
            isfile(candidate) && return candidate
        end
        nothing
    catch e
        @debug "jEMach: failed to resolve jemach_native artifact" exception = e
        nothing
    end
end

function _resolve_zig_native_candidate()::Tuple{Symbol, String}
    lib_name = "libjemach_native." * Base.Libc.Libdl.dlext
    env_val = strip(get(ENV, "JEMACH_NATIVE_LIB", ""))
    if !isempty(env_val)
        lowercase(env_val) in ("0", "none", "off", "false") && return (:disabled, "")
        isfile(env_val) && return (:env, normpath(env_val))
    end
    art_path = _find_artifact_native_lib(lib_name)
    !isnothing(art_path) && return (:artifact, normpath(art_path))
    local_path = normpath(joinpath(@__DIR__, "..", "zig", "zig-out", "lib", lib_name))
    isfile(local_path) && return (:local, local_path)
    return (:none, "")
end

function _native_accelerator_info()::NamedTuple{(:loaded, :source, :path), Tuple{Bool, Symbol, String}}
    return (
        loaded = _zig_lib_handle[] != C_NULL,
        source = _zig_lib_source[],
        path = _zig_lib_path[],
    )
end

function _load_zig_native!()::Bool
    _zig_lib_handle[] != C_NULL && return true
    src, lib_path = _resolve_zig_native_candidate()
    if src in (:none, :disabled) || isempty(lib_path)
        _zig_lib_source[] = src
        _zig_lib_path[] = ""
        return false
    end
    return try
        h = Base.Libc.Libdl.dlopen(lib_path)
        p_hist = Base.Libc.Libdl.dlsym(h, :jemach_parse_history_buf; throw_error = false)
        p_json = Base.Libc.Libdl.dlsym(h, :jemach_escape_json_str; throw_error = false)
        p_scan = Base.Libc.Libdl.dlsym(h, :jemach_proc_scan_source; throw_error = false)
        _zig_lib_handle[] = h
        _zig_lib_source[] = src
        _zig_lib_path[] = lib_path
        _zig_parse_history_ptr[] = isnothing(p_hist) ? C_NULL : p_hist
        _zig_escape_json_ptr[] = isnothing(p_json) ? C_NULL : p_json
        _zig_proc_scan_ptr[] = isnothing(p_scan) ? C_NULL : p_scan
        true
    catch
        _zig_lib_source[] = :none
        _zig_lib_path[] = ""
        false
    end
end
