#!/bin/bash
# Put the Swift libraries that <app>'s executable needs from its own bundle
# into Contents/Frameworks, and give the executable an rpath to them. Run it
# before signing.
#
# Libraries that came with a later macOS than the deployment target are linked
# as @rpath/libswift....dylib. libswiftCompatibilitySpan.dylib is one: macOS 26
# has its code in libswiftCore, so without a bundled copy the app only starts
# there. swift-stdlib-tool (what Xcode uses) finds and copies them from the
# selected Xcode's toolchain; only the arm64 part is kept, like the executable.
#
# The new rpath goes last, after /usr/lib/swift: a macOS that has the library
# uses its own, and only an older one loads the bundled copy.
# Usage: embed_swift_libs.sh <VoiceInput.app>
set -euo pipefail
APP="$(cd "${1:?usage: embed_swift_libs.sh <VoiceInput.app>}" && pwd)"
EXECUTABLE="$APP/Contents/MacOS/VoiceInput"
FRAMEWORKS="$APP/Contents/Frameworks"
RPATH=@executable_path/../Frameworks

# Weak dependencies may be missing at run time. The first line is the file.
NEEDED="$(otool -L "$EXECUTABLE" | sed 1d | grep -v ', weak)' | sed -n 's|^[[:space:]]*@rpath/\([^ ]*\) .*|\1|p')"
if test -z "$NEEDED"; then echo "no Swift libraries to embed"; exit 0; fi

mkdir -p "${FRAMEWORKS:?}"
xcrun swift-stdlib-tool --copy --platform macosx --scan-executable "$EXECUTABLE" --destination "${FRAMEWORKS:?}"
while IFS= read -r name; do
    library="$FRAMEWORKS/$name"
    if ! test -f "$library"; then
        echo "the executable needs @rpath/$name, but the Swift toolchain ($(xcrun --find swift)) has no copy to embed" >&2
        exit 1
    fi
    if test "$(lipo -archs "$library")" != arm64; then
        lipo "$library" -thin arm64 -output "${library:?}"
    fi
    echo "embedded $name"
done <<< "$NEEDED"
install_name_tool -add_rpath "$RPATH" "$EXECUTABLE"
