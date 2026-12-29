# Packaging & Native Accelerator Builds

`jEMach` follows a minimal **Option A** architecture:

- **Julia engine (`src/`)**: Uses only Julia standard libraries (`Artifacts`, `Dates`, `InteractiveUtils`, `Pkg`, `REPL`, `Sockets`).
- **Terminal UI (`scripts/jl_tui.lua`, `scripts/tui/`)**: Standalone LuaJIT application requiring no Neovim or compiler toolchain.
- **Optional native Zig accelerator (`libjemach_native`)**: Speeds up JSON string escaping, history block parsing, and procedure source scanning, with pure-Julia fallbacks when unavailable.

## Native Library Resolution Order

When `jEMach` initializes, `_load_zig_native!()` checks sources in this order:

1. `ENV["JEMACH_NATIVE_LIB"]` — explicit path to a shared library, or `0`/`none`/`off`/`false` to disable loading and force the pure-Julia fallback.
2. `Artifacts.toml` — a matching `"jemach_native"` entry for the host platform managed by Julia's `Artifacts` stdlib.
3. Local build — `zig/zig-out/lib/libjemach_native.<dlext>` (built by `Pkg.build("jEMach")` when no artifact or override is present and `zig` is installed, or manually via `zig build native -Doptimize=ReleaseFast`).
4. Pure-Julia fallback — no native library required.

Inspect the active loader status with `jEMach.terminal_info()[:native_accelerator]` or run `status` in `jemach>` mode.

## Building Locally

From `zig/`:

```bash
zig build native -Doptimize=ReleaseFast   # Default: builds libjemach_native only
zig build test                            # Runs module + native tests (plus broker tests on Linux)
zig build broker                          # Optional: builds the experimental Linux-only jemach-broker
```

Passing `-Dbroker=true` includes `jemach-broker` in the default install step.

## Automated Release Artifacts

The [`.github/workflows/release-native.yml`](https://github.com/kitajusSus/jEMach.jl/blob/master/.github/workflows/release-native.yml) workflow cross-compiles `libjemach_native` on `ubuntu-latest` for six POSIX targets:

- `x86_64-linux-gnu`
- `aarch64-linux-gnu`
- `x86_64-linux-musl`
- `aarch64-linux-musl`
- `x86_64-macos`
- `aarch64-macos`

It generates `Artifacts.toml` with the stdlib-only helper `scripts/generate_artifacts.jl` and uploads the tarballs plus `Artifacts.toml` to the GitHub Release for any `v*` tag. To publish prebuilt artifacts for `Pkg.add` users, commit the generated `Artifacts.toml` at the repository root (or release it alongside your tag).

To regenerate `Artifacts.toml` manually from a directory of tarballs:

```bash
julia --startup-file=no scripts/generate_artifacts.jl \
    --tag v0.2.1 \
    --repo kitajusSus/jEMach.jl \
    --dist-dir dist \
    --output Artifacts.toml
```

## BinaryBuilder / Yggdrasil (`jEMach_jll`)

A ready-to-submit recipe template lives at `packaging/yggdrasil/J/jEMach/build_tarballs.jl`.

To submit `jEMach_jll` to `JuliaPackaging/Yggdrasil`:

1. Copy `packaging/yggdrasil/J/jEMach/build_tarballs.jl` to `J/jEMach/build_tarballs.jl` in a fork of Yggdrasil.
2. Replace `<COMMIT_SHA>` with the full commit hash of the release tag.
3. Open a pull request against `JuliaPackaging/Yggdrasil`.
