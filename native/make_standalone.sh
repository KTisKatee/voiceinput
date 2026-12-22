#!/bin/bash
# Build $DIST_DIR/$VARIANT/VoiceInput.app and a sibling VoiceInput.app.zip:
# Contents/MacOS/VoiceInput                 Swift menu-bar executable; speech
#                                            recognition runs in it on MLX Swift
# Contents/Frameworks/                      Swift libraries older macOS versions
#                                            lack (tools/embed_swift_libs.sh)
# Contents/Resources/mlx.metallib           MLX's Metal kernels (build_metallib.sh)
# Contents/Resources/models/<MODEL>/        full only; lite downloads on launch
# Contents/Resources/model-manifests/        one file list (hashes, download
#                                            URLs) per selectable model
# Contents/Resources/Licenses/               VoiceInput's MIT license, model
#                                            license and notice, licenses of the
#                                            Swift libraries compiled in
# MODEL is the default model (Info.plist VIModelName) and, in full, the one
# bundled. The other Qwen3-ASR size can be chosen in the app and downloads then.
# Contents/Resources/{start,stop,lock}.m4a and VoiceInput.icns
# Needs Xcode's Metal Toolchain, to compile mlx.metallib (tools/build_metallib.sh).
# Build with SWIFT_BUILD_FLAGS=--disable-sandbox inside a restricted shell.
# SIGN_IDENTITY defaults to "-" (ad-hoc signature, no certificate needed);
# see cert/README.md. HARDENED=1 opts into runtime hardening for a Developer ID build.
set -euo pipefail

NATIVE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$NATIVE_DIR/.." && pwd)"
VARIANT="${VARIANT:-full}"
MODEL="${MODEL:-Qwen3-ASR-1.7B-MLX-8bit}"
DIST_DIR="${DIST_DIR:-dist}"
case "$VARIANT" in full|lite) ;; *) echo "invalid VARIANT: $VARIANT" >&2; exit 2 ;; esac
case "$MODEL" in Qwen3-ASR-1.7B-MLX-8bit|Qwen3-ASR-0.6B-MLX-8bit) ;; *) echo "invalid MODEL: $MODEL" >&2; exit 2 ;; esac
ALL_MODELS=(Qwen3-ASR-0.6B-MLX-8bit Qwen3-ASR-1.7B-MLX-8bit)
case "$DIST_DIR" in /*) DIST_ROOT="$DIST_DIR" ;; *) DIST_ROOT="$REPO_DIR/$DIST_DIR" ;; esac
APP="$DIST_ROOT/$VARIANT/VoiceInput.app"
ZIP="$DIST_ROOT/$VARIANT/VoiceInput.app.zip"
RESOURCES="$APP/Contents/Resources"
# Build helper scripts use only the standard library.
PYTHON="${PYTHON:-/usr/bin/python3}"
METALLIB="$REPO_DIR/vendor/mlx-metal/mlx.metallib"
MLX_LICENSE="$NATIVE_DIR/.build/checkouts/mlx-swift/Source/Cmlx/mlx/LICENSE"
MODEL_SOURCE="$REPO_DIR/models/$MODEL"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"  # "-" = ad-hoc; see cert/README.md
HARDENED="${HARDENED:-0}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
BUNDLE_ID="${BUNDLE_ID:-io.github.ktiskatee.voiceinput}"
if test "$HARDENED" = 1 || test -n "$NOTARY_PROFILE"; then
    case "$SIGN_IDENTITY" in
        "Developer ID Application:"*) ;;
        *) echo "HARDENED=1 and notarization require a Developer ID Application identity; self-signed builds cannot be notarized." >&2; exit 2 ;;
    esac
fi
if test -n "$NOTARY_PROFILE" && test "$HARDENED" != 1; then
    echo "NOTARY_PROFILE requires HARDENED=1." >&2
    exit 2
fi
case "$BUNDLE_ID" in *[!A-Za-z0-9.-]*|"") echo "invalid BUNDLE_ID" >&2; exit 2 ;; esac

if test "$VARIANT" = full; then test -d "$MODEL_SOURCE"; fi
test -f "$REPO_DIR/VoiceInput.icns"
test -f "$NATIVE_DIR/licenses/Qwen3-ASR-LICENSE.txt"
test -f "$REPO_DIR/LICENSE"
test -f "$NATIVE_DIR/sounds/start.m4a"
test -f "$NATIVE_DIR/sounds/stop.m4a"
test -f "$NATIVE_DIR/sounds/lock.m4a"

cd "$NATIVE_DIR"
# Compiled from the mlx-swift sources every time, so it is never a stale one.
# First, so that a missing Metal Toolchain is reported before the long build.
bash "$NATIVE_DIR/tools/build_metallib.sh"
test -f "$MLX_LICENSE"
# See tools/swift_build.sh (build system, prefix maps). Word splitting
# of SWIFT_BUILD_FLAGS is intentional: a list of extra SwiftPM flags.
# shellcheck disable=SC2086
bash "$NATIVE_DIR/tools/swift_build.sh" --product VoiceInput ${SWIFT_BUILD_FLAGS:-}

mkdir -p "${DIST_ROOT:?}/$VARIANT"
if test -e "$APP"; then
    /usr/bin/trash "${APP:?}"
fi
if test -e "$ZIP"; then
    /usr/bin/trash "${ZIP:?}"
fi
mkdir -p "${APP:?}/Contents/MacOS" "${RESOURCES:?}"
cp "$NATIVE_DIR/.build/release/VoiceInput" "${APP:?}/Contents/MacOS/VoiceInput"
# The prefix maps cover source paths compiled in. The linker still records
# absolute SwiftPM object paths in debug symbols, so strip only our
# executable; then make sure no build path is left.
strip -S "${APP:?}/Contents/MacOS/VoiceInput"
"$PYTHON" "$NATIVE_DIR/tools/redact_build_paths.py" --expect 0 "${APP:?}/Contents/MacOS/VoiceInput" "$NATIVE_DIR/.build"
"$PYTHON" "$NATIVE_DIR/tools/scrub_private_paths.py" "${APP:?}"
bash "$NATIVE_DIR/tools/embed_swift_libs.sh" "${APP:?}"

mkdir -p "${RESOURCES:?}/model-manifests"
for name in "${ALL_MODELS[@]}"; do
    "$PYTHON" "$NATIVE_DIR/tools/make_manifest.py" "$REPO_DIR" "$name" "${RESOURCES:?}/model-manifests/$name.json"
done
if test "$VARIANT" = full; then
    "$PYTHON" "$NATIVE_DIR/tools/copy_model.py" "$MODEL_SOURCE" "${RESOURCES:?}/models/$MODEL" "${RESOURCES:?}/model-manifests/$MODEL.json"
fi
mkdir -p "${RESOURCES:?}/Licenses"
# VoiceInput's own MIT license (the repository LICENSE).
cp "$REPO_DIR/LICENSE" "${RESOURCES:?}/Licenses/VoiceInput-LICENSE.txt"
# Apache License 2.0 exactly as published in github.com/QwenLM/Qwen3-ASR (LICENSE).
# Upstream publishes no NOTICE file; NOTICE.txt below is VoiceInput's attribution.
cp "$NATIVE_DIR/licenses/Qwen3-ASR-LICENSE.txt" "${RESOURCES:?}/Licenses/Qwen3-ASR-LICENSE.txt"
# Swift packages compiled into the executable (mlx-swift, mlx-audio-swift,
# swift-transformers, ...) and MLX's license for mlx.metallib.
"$NATIVE_DIR/tools/swift_licenses.sh" "$NATIVE_DIR/.build/checkouts" "${RESOURCES:?}/Licenses/ThirdParty"
cp "$MLX_LICENSE" "${RESOURCES:?}/Licenses/ThirdParty/mlx.metallib-LICENSE.txt"
cat > "${RESOURCES:?}/Licenses/NOTICE.txt" <<'NOTICE'
VoiceInput downloads (or, in the full build, bundles) the Qwen3-ASR speech
recognition models by the Qwen team, Alibaba Cloud:
  Qwen/Qwen3-ASR-0.6B and Qwen/Qwen3-ASR-1.7B
in the 8-bit MLX conversions published by mlx-community:
  mlx-community/Qwen3-ASR-0.6B-8bit and mlx-community/Qwen3-ASR-1.7B-8bit
The models are licensed under the Apache License, Version 2.0; see
Qwen3-ASR-LICENSE.txt. The upstream projects publish no NOTICE file.
VoiceInput has not modified the models.
NOTICE
cp "$NATIVE_DIR/sounds/start.m4a" "$NATIVE_DIR/sounds/stop.m4a" "$NATIVE_DIR/sounds/lock.m4a" "${RESOURCES:?}/"
# QwenTranscriber.useBundledMetallib points MLX at it.
cp "$METALLIB" "${RESOURCES:?}/mlx.metallib"
cp "$REPO_DIR/VoiceInput.icns" "${RESOURCES:?}/VoiceInput.icns"

# Some wheel dylibs carry absolute build-machine install IDs, and Swift
# carry stale build-machine rpaths. Rewrite these before nested signing.
"$PYTHON" "$NATIVE_DIR/tools/rewrite_macho.py" "${APP:?}"
MIN_MACOS="$("$PYTHON" "$NATIVE_DIR/tools/macho_minos.py" "$APP")"

cat > "${APP:?}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleName</key><string>VoiceInput</string>
    <key>CFBundleDisplayName</key><string>VoiceInput</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleVersion</key><string>1.1.0</string>
    <key>CFBundleShortVersionString</key><string>1.1.0</string>
    <key>CFBundleExecutable</key><string>VoiceInput</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>VoiceInput.icns</string>
    <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
    <key>VIModelName</key><string>$MODEL</string>
    <key>VIManifestURL</key><string></string>
    <key>LSUIElement</key><true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>VoiceInput records the mic to transcribe your speech locally.</string>
</dict></plist>
PLIST
mkdir -p "${RESOURCES:?}/en.lproj" "${RESOURCES:?}/zh-Hans.lproj" "${RESOURCES:?}/zh-Hant.lproj" "${RESOURCES:?}/zh.lproj"
cat > "${RESOURCES:?}/en.lproj/InfoPlist.strings" <<'STRINGS'
"NSMicrophoneUsageDescription" = "VoiceInput uses the microphone to transcribe your speech locally.";
STRINGS
cat > "${RESOURCES:?}/zh-Hans.lproj/InfoPlist.strings" <<'STRINGS'
"NSMicrophoneUsageDescription" = "VoiceInput 使用麦克风在本机转写你的语音。";
STRINGS
cp "${RESOURCES:?}/zh-Hans.lproj/InfoPlist.strings" "${RESOURCES:?}/zh-Hant.lproj/InfoPlist.strings"
cp "${RESOURCES:?}/zh-Hans.lproj/InfoPlist.strings" "${RESOURCES:?}/zh.lproj/InfoPlist.strings"

# For restricted CI/sandbox checks, stop before any keychain access. This
# deliberately leaves an unsigned artifact, never a distribution build.
if test "${UNSIGNED_TEST_BUILD:-0}" = 1; then
    printf '%s\n' 'Unsigned sandbox test bundle. Do not distribute.' > "${APP:?}/Contents/UNSIGNED_TEST_BUILD.txt"
    ditto -c -k --keepParent "${APP:?}" "${ZIP:?}"
    echo "Unsigned test bundle only: $APP"
    exit 0
fi

# Sign each nested executable before sealing the outer bundle, libraries in
# Contents/Frameworks first (list_macho.py's order). This avoids
# --deep signing and supports a future Developer ID identity.
SIGN_ARGS=(--force --sign "$SIGN_IDENTITY")
if test "$HARDENED" = 1; then
    SIGN_ARGS+=(--options runtime --timestamp)
fi
MACHO_LIST="$(mktemp)"
trap '/usr/bin/trash "${MACHO_LIST:?}" 2>/dev/null || echo "Could not trash temporary Mach-O list: $MACHO_LIST" >&2' EXIT
"$PYTHON" "$NATIVE_DIR/tools/list_macho.py" "${APP:?}" > "${MACHO_LIST:?}"
while IFS= read -r -d '' binary; do
    case "$binary" in
        */MacOS/VoiceInput)
            if test "$HARDENED" = 1; then
                codesign "${SIGN_ARGS[@]}" --entitlements "$NATIVE_DIR/standalone.entitlements" "$binary"
            else
                codesign "${SIGN_ARGS[@]}" "$binary"
            fi ;;
        *) codesign "${SIGN_ARGS[@]}" "$binary" ;;
    esac
done < "${MACHO_LIST:?}"
if test "$HARDENED" = 1; then
    codesign "${SIGN_ARGS[@]}" --entitlements "$NATIVE_DIR/standalone.entitlements" "$APP"
else
    codesign "${SIGN_ARGS[@]}" "$APP"
fi
ditto -c -k --keepParent "${APP:?}" "${ZIP:?}"
if test -n "$NOTARY_PROFILE"; then
    SUBMISSION="$DIST_ROOT/$VARIANT/notary-submission.json"
    NOTARY_LOG="$DIST_ROOT/$VARIANT/notary-log.json"
    SUBMIT_OK=1
    xcrun notarytool submit "${ZIP:?}" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json > "${SUBMISSION:?}" || SUBMIT_OK=0
    SUBMISSION_ID="$("$PYTHON" -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id",""))' "$SUBMISSION" 2>/dev/null || true)"
    STATUS="$("$PYTHON" -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status",""))' "$SUBMISSION" 2>/dev/null || true)"
    if test "$SUBMIT_OK" != 1 || test "$STATUS" != Accepted; then
        if test -n "$SUBMISSION_ID"; then
            xcrun notarytool log "$SUBMISSION_ID" --keychain-profile "$NOTARY_PROFILE" > "${NOTARY_LOG:?}" || true
        else
            cp "${SUBMISSION:?}" "${NOTARY_LOG:?}"
        fi
        echo "Notarization failed: $STATUS; log: $DIST_ROOT/$VARIANT/notary-log.json" >&2
        exit 1
    fi
    xcrun stapler staple "${APP:?}"
    /usr/bin/trash "${ZIP:?}"
    ditto -c -k --keepParent "${APP:?}" "${ZIP:?}"
fi
echo "Built $APP (minimum macOS $MIN_MACOS)"
