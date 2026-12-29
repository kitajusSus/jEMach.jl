# BinaryBuilder.jl recipe template for submitting jEMach_jll to JuliaPackaging/Yggdrasil.
# Place at `J/jEMach/build_tarballs.jl` in a Yggdrasil fork after replacing `<COMMIT_SHA>`.

using BinaryBuilder, Pkg

name = "jEMach"
version = v"0.2.1"

sources = [
    GitSource(
        "https://github.com/kitajusSus/jEMach.jl.git",
        "46b6dd9c51c83cbe948f4f47fde10eb0cda273e7", # Commit SHA of release tag v0.2.1
    ),
]

script = raw"""
cd ${WORKSPACE}/srcdir/jEMach/zig

case "${target}" in
    x86_64-linux-gnu)      ZIG_TARGET="x86_64-linux-gnu" ;;
    aarch64-linux-gnu)     ZIG_TARGET="aarch64-linux-gnu" ;;
    x86_64-linux-musl)     ZIG_TARGET="x86_64-linux-musl" ;;
    aarch64-linux-musl)    ZIG_TARGET="aarch64-linux-musl" ;;
    x86_64-apple-darwin*)  ZIG_TARGET="x86_64-macos" ;;
    aarch64-apple-darwin*) ZIG_TARGET="aarch64-macos" ;;
    *)
        echo "Unsupported target: ${target}" >&2
        exit 1
        ;;
esac

zig build native -Doptimize=ReleaseFast -Dtarget="${ZIG_TARGET}" --prefix "${prefix}"
install_license ../LICENSE
"""

platforms = filter(supported_platforms()) do p
    (Sys.islinux(p) || Sys.isapple(p)) && arch(p) in ("x86_64", "aarch64")
end

products = [
    LibraryProduct("libjemach_native", :libjemach_native),
]

dependencies = [
    HostBuildDependency("zig_jll"),
]

build_tarballs(
    ARGS,
    name,
    version,
    sources,
    script,
    platforms,
    products,
    dependencies;
    julia_compat = "1.10",
)
