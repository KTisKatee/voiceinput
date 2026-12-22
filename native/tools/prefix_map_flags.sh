#!/bin/bash
# Print the swift build flags that map the native/ directory to "." in every
# path compiled into the binaries: Swift's #file and C/C++'s __FILE__ (MLX's
# error messages), and debug info. One flag per line, so a path with spaces
# stays one argument; read them into an array (tools/swift_build.sh does).
# The build scripts and the tests use the same flags, so they share one build
# (other flags rebuild MLX, ~10 minutes). Fails (non-zero, nothing printed)
# when the path cannot be passed this way.
set -euo pipefail
NATIVE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
case "$NATIVE_DIR" in
    *$'\n'*|*=*) echo "prefix_map_flags.sh: unusable path for a prefix map: $NATIVE_DIR" >&2; exit 1 ;;
esac
printf '%s\n' -Xswiftc -file-prefix-map -Xswiftc "$NATIVE_DIR=." \
    -Xcc "-ffile-prefix-map=$NATIVE_DIR=." -Xcxx "-ffile-prefix-map=$NATIVE_DIR=."
