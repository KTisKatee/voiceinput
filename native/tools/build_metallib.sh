#!/bin/bash
# Compile MLX's Metal kernels (mlx.metallib) from the mlx-swift checkout into
# vendor/mlx-metal/. The build scripts run this for every app they pack.
#
# The sources are the ones mlx-swift ships for exactly this use: every .metal
# file under Source/Cmlx/mlx-generated/metal, i.e. MLX's JIT configuration
# (mlx-swift compiles jit_kernels.cpp in; MLX builds the other kernels at run
# time from source strings in the executable). The compiler flags are those of
# MLX's own mlx/backend/metal/kernels/CMakeLists.txt.
#
# Needs Xcode's Metal Toolchain, a separate download; without it this fails.
#
# The same sources and toolchain give the same bytes in any folder (each run
# compiles a copy in a new temporary one), so --check compiles again and
# compares, and a build path cannot be in a file that passes. It also fails
# after an Xcode or Metal Toolchain update: pack again.
#
# Usage: build_metallib.sh            build vendor/mlx-metal/mlx.metallib
#        build_metallib.sh --check F  verify that F is what the resolved
#                                     mlx-swift sources compile to
set -euo pipefail

NATIVE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_DIR="$(cd "$NATIVE_DIR/.." && pwd)"
MACOS_MIN=14.0
CHECKOUT="$NATIVE_DIR/.build/checkouts/mlx-swift"
KERNELS="$CHECKOUT/Source/Cmlx/mlx-generated/metal"
DEST="$REPO_DIR/vendor/mlx-metal"

CHECK=
case "$#:${1:-}" in
    0:) ;;
    2:--check) CHECK="$2" ;;
    *) echo "usage: build_metallib.sh [--check <mlx.metallib>]" >&2; exit 2 ;;
esac
if test -n "$CHECK" && ! test -f "$CHECK"; then
    echo "missing $CHECK" >&2
    exit 1
fi
if test -n "$CHECK"; then CHECK="$(cd "$(dirname "$CHECK")" && pwd)/$(basename "$CHECK")"; fi

if ! METAL_VERSION="$(xcrun -sdk macosx metal --version 2>&1)"; then
    printf '%s\n' "$METAL_VERSION" >&2
    echo "Xcode's Metal Toolchain is needed to compile mlx.metallib. Install it with:" >&2
    echo "    xcodebuild -downloadComponent MetalToolchain" >&2
    exit 1
fi
METAL_VERSION="${METAL_VERSION%%$'\n'*}"

# The checkout must be the mlx-swift revision Package.resolved pins (the one
# compiled into the executable). A build resolves it first if it is not.
PINNED="$(/usr/bin/python3 -c 'import json, sys
print(next(pin["state"]["revision"] for pin in json.load(open(sys.argv[1]))["pins"] if pin["identity"] == "mlx-swift"))' \
    "$NATIVE_DIR/Package.resolved")"
resolved() { test -d "$KERNELS" && test "$(git -C "$CHECKOUT" rev-parse HEAD 2>/dev/null)" = "$PINNED"; }
if ! resolved && test -z "$CHECK"; then
    (cd "$NATIVE_DIR" && swift package resolve)
fi
if ! resolved; then
    echo "$CHECKOUT is not mlx-swift $PINNED (Package.resolved): run swift package resolve in $NATIVE_DIR" >&2
    exit 1
fi

WORK="$(mktemp -d)"
trap '/usr/bin/trash "${WORK:?}" 2>/dev/null || echo "Could not trash temporary folder: $WORK" >&2' EXIT
cp -R "$KERNELS" "${WORK:?}/metal"
cd "${WORK:?}/metal"
AIRS=()
while IFS= read -r source; do
    air="${source%.metal}.air"
    xcrun -sdk macosx metal -x metal -fno-fast-math -Wno-c++17-extensions -Wno-c++20-extensions \
        "-mmacosx-version-min=$MACOS_MIN" -c "$source" -I. -o "$air"
    AIRS+=("$air")
done < <(find . -name '*.metal' | sed 's|^\./||' | LC_ALL=C sort)
if test "${#AIRS[@]}" -eq 0; then echo "no .metal files in $KERNELS" >&2; exit 1; fi
xcrun -sdk macosx metal "-mmacosx-version-min=$MACOS_MIN" "${AIRS[@]}" -o ../mlx.metallib

if test -n "$CHECK"; then
    if ! cmp -s "$CHECK" "$WORK/mlx.metallib"; then
        echo "$CHECK is not what mlx-swift $PINNED compiles to for macOS $MACOS_MIN with $METAL_VERSION" >&2
        exit 1
    fi
    echo "ok: $CHECK (${#AIRS[@]} kernel files, macOS $MACOS_MIN, $METAL_VERSION)"
    exit 0
fi
mkdir -p "${DEST:?}"
mv -f "$WORK/mlx.metallib" "${DEST:?}/mlx.metallib"
echo "ok: $DEST/mlx.metallib (${#AIRS[@]} kernel files, macOS $MACOS_MIN, $METAL_VERSION)"
