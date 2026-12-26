#!/bin/bash
# Compiles the app and assembles a bundle that still has to be signed (sign_app.sh). Used by build_app.sh and package_release.sh.
# usage: assemble_app.sh <path of the .app to create, inside dist/> <bundle id> [<version>]
# Without a version, the one in the file VERSION is used.
set -euo pipefail

APP="${1:?path of the .app}"
BUNDLE_ID="${2:?bundle id}"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${3:-$(<"$REPO/VERSION")}"
# macOS accepts only numbers here; the menu shows the full version.
NUMERIC_VERSION="${VERSION%%-*}"

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]]; then
    echo "error: bad version '$VERSION', expected for example 1.2.3 or 1.2.3-beta" >&2
    exit 1
fi
# It is deleted first.
if [[ "$APP" != "$REPO/dist/"*.app || "$APP" == */../* ]]; then
    echo "error: $APP is not an .app inside $REPO/dist" >&2
    exit 1
fi

swift build -c release --package-path "$REPO" --product GlobeDictate
BIN="$(swift build -c release --package-path "$REPO" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/sidecar"
cp "$BIN/GlobeDictate" "$APP/Contents/MacOS/"
cp "$REPO/Resources/land_mask.png" "$APP/Contents/Resources/"
cp "$REPO/Resources/AppIcon.icns" "$APP/Contents/Resources/"
# The interface language follows the Mac: English, and Turkish on a Turkish Mac.
for language in en tr; do
    mkdir -p "$APP/Contents/Resources/$language.lproj"
    cp "$REPO/Resources/$language.lproj/"*.strings "$APP/Contents/Resources/$language.lproj/"
done
# Sparkle, without what only a developer or a sandboxed app needs, and in the app's two languages.
# The binary needs it in every build, even where the Info.plist names no feed.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
mkdir -p "$APP/Contents/Frameworks"
rsync -a --exclude XPCServices --exclude Headers --exclude PrivateHeaders --exclude Modules \
    --include Base.lproj --include tr.lproj --exclude '*.lproj' "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/"
TURKISH="$SPARKLE/Versions/B/Resources/tr.lproj/Sparkle.strings"
plutil -convert xml1 "$TURKISH"
plutil -convert xml1 -o "$APP/Contents/more.strings" "$REPO/Resources/sparkle/tr.strings"
/usr/libexec/PlistBuddy -c "Merge $APP/Contents/more.strings" "$TURKISH" >/dev/null
rm "$APP/Contents/more.strings"
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/GlobeDictate" 2>/dev/null
# The voice detector's weights come with their license.
cp "$REPO"/sidecar/{*.py,silero_vad_16k.safetensors,silero_vad_LICENSE.txt} "$APP/Contents/Resources/sidecar/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>Globe Dictate</string>
    <key>CFBundleExecutable</key><string>GlobeDictate</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>tr</string></array>
    <key>CFBundleName</key><string>GlobeDictate</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$NUMERIC_VERSION</string>
    <key>CFBundleVersion</key><string>$NUMERIC_VERSION</string>
    <key>GlobeDictateFullVersion</key><string>$VERSION</string>
    <key>LSArchitecturePriority</key><array><string>arm64</string></array>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSRequiresNativeExecution</key><true/>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>Your speech is recorded with the microphone to turn it into text.</string>
</dict>
</plist>
PLIST
plutil -lint -s "$APP/Contents/Info.plist"
