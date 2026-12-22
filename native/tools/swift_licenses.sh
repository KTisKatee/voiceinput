#!/bin/bash
# Copy the license and notice files of every resolved Swift package (and of the
# libraries mlx-swift vendors) into <dest>/<package>/, for the app bundle.
# Fails if a package has no license file, so a new dependency is not shipped
# without one. Usage: swift_licenses.sh <.build/checkouts> <dest>
set -euo pipefail
CHECKOUTS="${1:?checkouts dir}"
DEST="${2:?destination dir}"
mkdir -p "${DEST:?}"
copy_licenses() {  # source dir, target name
    local found=0 file
    mkdir -p "${DEST:?}/$2"
    for file in "$1"/LICENSE* "$1"/LICENCE* "$1"/COPYING* "$1"/NOTICE*; do
        test -f "$file" || continue
        cp "$file" "${DEST:?}/$2/"
        found=1
    done
    if test "$found" != 1; then echo "no license file in $1" >&2; exit 1; fi
}
for package in "$CHECKOUTS"/*/; do
    copy_licenses "${package%/}" "$(basename "$package")"
done
CMLX="$CHECKOUTS/mlx-swift/Source/Cmlx"
copy_licenses "$CMLX/mlx" mlx-swift-vendored-mlx
copy_licenses "$CMLX/mlx-c" mlx-swift-vendored-mlx-c
copy_licenses "$CMLX/fmt" mlx-swift-vendored-fmt
copy_licenses "$CMLX/metal-cpp" mlx-swift-vendored-metal-cpp
copy_licenses "$CMLX/json" mlx-swift-vendored-json
ls "${DEST:?}"
