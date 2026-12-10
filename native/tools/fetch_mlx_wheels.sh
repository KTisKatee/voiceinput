#!/bin/bash
# Download the macOS 14 MLX wheels that the standalone bundle ships (instead of
# the .venv's MLX, which may require a newer macOS) into vendor/wheels-macos14/.
# Hashes are the sha256 values PyPI publishes for these files.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEST="$REPO_DIR/vendor/wheels-macos14"
mkdir -p "${DEST:?}"

fetch() {
    local name="$1" sha="$2" url="$3"
    if test -f "$DEST/$name" && echo "$sha  $DEST/$name" | shasum -a 256 -c - >/dev/null 2>&1; then
        echo "ok (cached): $name"
        return
    fi
    curl -fsSL --retry 3 -o "$DEST/$name.download" "$url"
    echo "$sha  $DEST/$name.download" | shasum -a 256 -c - >/dev/null
    mv "$DEST/$name.download" "$DEST/$name"
    echo "ok: $name"
}

fetch mlx-0.32.4-cp312-cp312-macosx_14_0_arm64.whl \
    ff1d7be54758ea3a875b8fe54eff13bed17ad9566505e301f5d7851bf869680f \
    https://files.pythonhosted.org/packages/69/b0/e726ce51e1b445e4ed08c2d0e036a01c7532f4d1a856328da546a6f883bd/mlx-0.32.4-cp312-cp312-macosx_14_0_arm64.whl
fetch mlx_metal-0.32.4-py3-none-macosx_14_0_arm64.whl \
    8019b2db622599267d66cc168b2f0dbf5af929790a6c3b3913e00eabc42a7947 \
    https://files.pythonhosted.org/packages/77/24/7e5b7ed5d28abacab4577c7a8dd1fca6e9058504f5f95ae4333c09420e2e/mlx_metal-0.32.4-py3-none-macosx_14_0_arm64.whl
