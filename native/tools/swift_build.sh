#!/bin/bash
# swift build of native/ as the build scripts and the slow tests do it:
# SwiftPM's default build system (named, so every Swift version uses the same),
# release, 4 jobs, and the prefix-map flags of prefix_map_flags.sh. It needs
# Xcode's Metal Toolchain: it also compiles MLX's kernels into a resource
# bundle, which is not used; the app gets build_metallib.sh's mlx.metallib.
# Extra arguments go to swift build, e.g.
#   bash tools/swift_build.sh --product VoiceInput
# The build fails if the flags cannot be made: it never runs without them.
set -euo pipefail
NATIVE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# A plain assignment: set -e stops here if the script fails.
FLAG_TEXT="$(bash "$NATIVE_DIR/tools/prefix_map_flags.sh")"
FLAGS=()
while IFS= read -r flag; do
    if test -n "$flag"; then FLAGS+=("$flag"); fi
done <<< "$FLAG_TEXT"
if test "${#FLAGS[@]}" -ne 8; then
    echo "swift_build.sh: expected 8 prefix-map flags, got ${#FLAGS[@]}" >&2
    exit 1
fi
cd "$NATIVE_DIR"
CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$NATIVE_DIR/.build/clang-module-cache}" \
    exec swift build --build-system swiftbuild -c release -j 4 "${FLAGS[@]}" "$@"
