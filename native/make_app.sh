#!/bin/bash
# Build the Swift binary, wrap it in a signed VoiceInput.app so it has a real
# bundle identity (permissions show as "VoiceInput"), and sign it with
# SIGN_IDENTITY (default "-", ad-hoc; see cert/README.md). This build uses the
# model in models/Qwen3-ASR-1.7B-MLX-8bit of the project dir recorded in its
# development Info.plist (or VOICEINPUT_MODEL_DIR). Needs
# Xcode's Metal Toolchain (native/tools/build_metallib.sh).
set -e

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DIR"
METALLIB="$DIR/../vendor/mlx-metal/mlx.metallib"
# Compiled from the mlx-swift sources every time, so it is never a stale one.
bash "$DIR/tools/build_metallib.sh"
# shellcheck disable=SC2086
bash "$DIR/tools/swift_build.sh" --product VoiceInput ${SWIFT_BUILD_FLAGS:-}

APP="${APP_PATH:-$DIR/VoiceInput.app}"
if test -e "$APP"; then /usr/bin/trash "${APP:?}"; fi
mkdir -p "${APP:?}/Contents/MacOS"
cp .build/release/VoiceInput "${APP:?}/Contents/MacOS/VoiceInput"
bash "$DIR/tools/embed_swift_libs.sh" "${APP:?}"

# Start/stop/lock cue sounds → bundle Resources (Sounds.swift no-ops if absent).
mkdir -p "${APP:?}/Contents/Resources"
cp "$METALLIB" "${APP:?}/Contents/Resources/mlx.metallib"
cp "$DIR/sounds/start.m4a" "$DIR/sounds/stop.m4a" "$DIR/sounds/lock.m4a" "${APP:?}/Contents/Resources/" 2>/dev/null || true

cat > "${APP:?}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>VoiceInput</string>
    <key>CFBundleDisplayName</key><string>VoiceInput</string>
    <key>CFBundleIdentifier</key><string>BUNDLE_ID_PLACEHOLDER</string>
    <key>CFBundleVersion</key><string>1.0</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleExecutable</key><string>VoiceInput</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>VoiceInput records the mic to transcribe your speech locally.</string>
</dict>
</plist>
PLIST

plutil -replace CFBundleIdentifier -string "${BUNDLE_ID:-io.github.ktiskatee.voiceinput}" "${APP:?}/Contents/Info.plist"
plutil -insert VIProjectDir -string "$(cd "$DIR/.." && pwd)" "${APP:?}/Contents/Info.plist"
mkdir -p "${APP:?}/Contents/Resources/en.lproj" "${APP:?}/Contents/Resources/zh-Hans.lproj" "${APP:?}/Contents/Resources/zh-Hant.lproj" "${APP:?}/Contents/Resources/zh.lproj"
cat > "${APP:?}/Contents/Resources/en.lproj/InfoPlist.strings" <<'STRINGS'
"NSMicrophoneUsageDescription" = "VoiceInput uses the microphone to transcribe your speech locally.";
STRINGS
cat > "${APP:?}/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" <<'STRINGS'
"NSMicrophoneUsageDescription" = "VoiceInput 使用麦克风在本机转写你的语音。";
STRINGS
cp "${APP:?}/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" "${APP:?}/Contents/Resources/zh-Hant.lproj/InfoPlist.strings"
cp "${APP:?}/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" "${APP:?}/Contents/Resources/zh.lproj/InfoPlist.strings"

if test "${UNSIGNED_TEST_BUILD:-0}" = 1; then
    echo "Unsigned development test bundle only: $APP"
    exit 0
fi
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
echo "=== signed ==="
codesign -dvv "$APP" 2>&1 | grep -E "Authority|Identifier=|TeamIdentifier"
echo "built: $APP"
