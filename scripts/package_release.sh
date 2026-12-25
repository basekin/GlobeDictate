#!/bin/bash
# Builds the downloadable app: dist/release/GlobeDictate-<version>-mac-arm64.dmg, with its own
# Python, signed ad hoc. Nothing is installed on this Mac.
#
# usage: package_release.sh [--test-bundle-id <id>]
#   --test-bundle-id  only builds dist/test/GlobeDictate.app under another bundle id. Launch that
#                     one for tests: an app opened under the real id takes over its permissions.
# The version is read from the file VERSION; set the environment variable VERSION to override it.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${VERSION:-$(<"$REPO/VERSION")}"
BUNDLE_ID="local.globedictate"
IS_TEST=false
if [[ "${1:-}" == "--test-bundle-id" ]]; then
    IS_TEST=true
    BUNDLE_ID="${2:?bundle id}"
    [[ "$BUNDLE_ID" != "local.globedictate" ]] || { echo "error: that is the real bundle id" >&2; exit 2; }
elif [[ $# -gt 0 ]]; then
    echo "usage: $0 [--test-bundle-id <id>]" >&2
    exit 2
fi

fail() {
    echo "error: $*" >&2
    exit 1
}

mkdir -p "$REPO/dist/build" "$REPO/dist/release" "$REPO/dist/test"
STAGING="$(mktemp -d "$REPO/dist/build/package.XXXXXX")"
trap 'rm -rf "${STAGING:?}"' EXIT
APP="$STAGING/dmg/GlobeDictate.app"
RESOURCES="$APP/Contents/Resources"

mkdir "$STAGING/dmg"
"$REPO/scripts/assemble_app.sh" "$APP" "$BUNDLE_ID" "$VERSION"
"$REPO/scripts/build_runtime.sh" "$STAGING/runtime"
mv "$STAGING/runtime/python" "$STAGING/runtime/licenses" "$RESOURCES/"
plutil -insert GlobeDictateHasOwnPython -bool true "$APP/Contents/Info.plist"
# The compiler leaves a search path into this Mac's developer tools.
otool -l "$APP/Contents/MacOS/GlobeDictate" | sed -n 's/^ *path \(\/.*\) (offset [0-9]*)$/\1/p' | while read -r rpath; do
    install_name_tool -delete_rpath "$rpath" "$APP/Contents/MacOS/GlobeDictate" 2>/dev/null
done
# Debug information names the source files on this Mac.
strip -S -x "$APP/Contents/MacOS/GlobeDictate"

# Nothing in the bundle may tell who built it.
personal=("$HOME" "/Users/$(id -un)" "$(id -un)")
for detail in "$(git -C "$REPO" config user.email || true)" "$(git -C "$REPO" config user.name || true)" \
    "$(security find-identity -v -p codesigning | sed -n 's/.*[ "]\([^ "]*@[^ "]*\)[ "].*/\1/p' | head -1)"; do
    if [[ -n "$detail" ]]; then personal+=("$detail"); fi
done
for text in "${personal[@]}"; do
    if found="$(grep -rlaiF -- "$text" "$APP")"; then
        fail "personal data in the bundle (user name, home folder or e-mail address):"$'\n'"$found"
    fi
done

# The app's own license, which names the author on purpose, so it is added after the check.
mkdir "$RESOURCES/licenses/GlobeDictate"
cp "$REPO"/{LICENSE.md,NOTICE,TRADEMARKS.md} "$RESOURCES/licenses/GlobeDictate/"

# Ad hoc, from the inside out. Not the Apple Development certificate: it contains an e-mail address.
xattr -cr "$APP"
find "$RESOURCES/python" -type f \( -name '*.so' -o -name '*.dylib' -o -path '*/bin/python3.13' \) -print0 |
    xargs -0 codesign --force --timestamp=none --sign - 2>"$STAGING/codesign.log" ||
    fail "codesign failed:"$'\n'"$(<"$STAGING/codesign.log")"
codesign --force --timestamp=none --sign - "$APP"
codesign --verify --deep --strict "$APP"

if $IS_TEST; then
    rm -rf "${REPO:?}/dist/test/GlobeDictate.app"
    mv "$APP" "$REPO/dist/test/"
    echo "Test app: $REPO/dist/test/GlobeDictate.app ($BUNDLE_ID)"
    exit
fi

DMG="$REPO/dist/release/GlobeDictate-$VERSION-mac-arm64.dmg"
ln -s /Applications "$STAGING/dmg/Applications"
hdiutil create -quiet -ov -volname "Globe Dictate" -srcfolder "$STAGING/dmg" -fs HFS+ -format ULMO "$DMG"
hdiutil verify -quiet "$DMG"
echo "App: $(du -sh "$APP" | cut -f1)"
echo "DMG: $DMG ($(($(stat -f %z "$DMG") / 1000000)) MB)"
echo "SHA-256: $(shasum -a 256 "$DMG" | cut -d' ' -f1)"
