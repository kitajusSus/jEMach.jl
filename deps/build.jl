import Artifacts

let env_val = strip(get(ENV, "JEMACH_NATIVE_LIB", ""))
    if !isempty(env_val) && (lowercase(env_val) in ("0", "none", "off", "false") || isfile(env_val))
        @info "jEMach: using JEMACH_NATIVE_LIB=$(env_val); skipping local Zig build."
    else
        toml = Artifacts.find_artifacts_toml(joinpath(@__DIR__, "..", "src"))
        has_artifact = !isnothing(toml) && isfile(toml) && !isnothing(Artifacts.artifact_meta("jemach_native", toml))
        if has_artifact
            @info "jEMach: prebuilt jemach_native artifact available; skipping local Zig build."
        else
            zig_dir = normpath(joinpath(@__DIR__, "..", "zig"))
            zig_exe = Sys.which("zig")
            if !isnothing(zig_exe) && isfile(joinpath(zig_dir, "build.zig"))
                try
                    run(Cmd(`$zig_exe build native -Doptimize=ReleaseFast`; dir = zig_dir))
                    @info "Built jEMach Zig native accelerator in $(joinpath(zig_dir, "zig-out", "lib"))."
                catch e
                    @warn "jEMach: Zig build failed; using pure-Julia fallbacks." exception = e
                end
            else
                @info "jEMach: no prebuilt native artifact or local zig compiler found; using pure-Julia implementations."
            end
        end
    end
end
