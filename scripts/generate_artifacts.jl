#!/usr/bin/env julia
# Generate Artifacts.toml for prebuilt libjemach_native tarballs using only Julia stdlibs.
#
# Usage:
#   julia --startup-file=no scripts/generate_artifacts.jl \
#       --tag v0.2.0 \
#       [--repo kitajusSus/jEMach.jl] \
#       [--dist-dir dist] \
#       [--output Artifacts.toml] \
#       [--base-url https://github.com/OWNER/REPO/releases/download/TAG]

import Pkg
import Base.BinaryPlatforms
import SHA
import Tar

const PLATFORMS = Dict{String, BinaryPlatforms.Platform}(
    "x86_64-linux-gnu" => BinaryPlatforms.Platform("x86_64", "linux"; libc = "glibc"),
    "aarch64-linux-gnu" => BinaryPlatforms.Platform("aarch64", "linux"; libc = "glibc"),
    "x86_64-linux-musl" => BinaryPlatforms.Platform("x86_64", "linux"; libc = "musl"),
    "aarch64-linux-musl" => BinaryPlatforms.Platform("aarch64", "linux"; libc = "musl"),
    "x86_64-macos" => BinaryPlatforms.Platform("x86_64", "macos"),
    "aarch64-macos" => BinaryPlatforms.Platform("aarch64", "macos"),
)

const PLATFORM_ORDER = [
    "x86_64-linux-gnu",
    "aarch64-linux-gnu",
    "x86_64-linux-musl",
    "aarch64-linux-musl",
    "x86_64-macos",
    "aarch64-macos",
]

function parse_args(args::Vector{String})
    tag = ""
    repo = "kitajusSus/jEMach.jl"
    dist_dir = "dist"
    output = "Artifacts.toml"
    base_url = ""

    i = 1
    while i <= length(args)
        flag = args[i]
        if flag == "--help" || flag == "-h"
            println("Usage: generate_artifacts.jl --tag TAG [--repo OWNER/REPO] [--dist-dir DIR] [--output PATH] [--base-url URL]")
            exit(0)
        elseif flag in ("--tag", "--repo", "--dist-dir", "--output", "--base-url")
            i == length(args) && error("Missing value for $(flag)")
            i += 1
            val = args[i]
            if flag == "--tag"
                tag = val
            elseif flag == "--repo"
                repo = val
            elseif flag == "--dist-dir"
                dist_dir = val
            elseif flag == "--output"
                output = val
            elseif flag == "--base-url"
                base_url = rstrip(val, '/')
            end
        else
            error("Unknown argument: $(flag)")
        end
        i += 1
    end

    isempty(tag) && error("Missing required argument: --tag TAG")
    isempty(base_url) && (base_url = "https://github.com/$(repo)/releases/download/$(tag)")
    return (; tag, repo, dist_dir, output, base_url)
end

function compute_tar_gz_tree_hash(tarball::String)::String
    gzip = Sys.which("gzip")
    isnothing(gzip) && error("gzip executable not found in PATH (required to decompress $(tarball))")
    return open(io -> Tar.tree_hash(io), `$gzip -dc $tarball`)
end

function main(args::Vector{String})
    opts = parse_args(args)
    isdir(opts.dist_dir) || error("Distribution directory does not exist: $(opts.dist_dir)")

    out_dir = dirname(abspath(opts.output))
    !isdir(out_dir) && mkpath(out_dir)

    bound = 0
    for triple in PLATFORM_ORDER
        fname = "jemach_native-$(opts.tag)-$(triple).tar.gz"
        tarball = joinpath(opts.dist_dir, fname)
        isfile(tarball) || continue

        plat = PLATFORMS[triple]
        tree_hash = compute_tar_gz_tree_hash(tarball)
        sha256_hex = SHA.bytes2hex(open(SHA.sha256, tarball))
        url = "$(opts.base_url)/$(fname)"

        Pkg.Artifacts.bind_artifact!(
            opts.output,
            "jemach_native",
            Base.SHA1(tree_hash);
            platform = plat,
            download_info = [(url, sha256_hex)],
            lazy = false,
            force = true,
        )
        println("Bound $(triple): tree=$(tree_hash) sha256=$(sha256_hex)")
        bound += 1
    end

    if bound == 0
        error("No matching jemach_native-$(opts.tag)-<triple>.tar.gz tarballs found in $(opts.dist_dir)")
    end

    println("Wrote $(bound) platform entries to $(opts.output)")
end

main(ARGS)
