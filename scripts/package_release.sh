#!/bin/bash
# Builds the downloadable app: dist/release/GlobeDictate-<version>-mac-arm64.dmg, with its own
# Python, signed with the certificate "Globe Dictate Release", and dist/release/appcast.xml, which
# offers it to the installed apps. Nothing is installed on this Mac.
#
# usage: package_release.sh [--notes <file>]
#        package_release.sh --test-bundle-id <id> [--test-version <version>] [--test-feed <url> [--notes <file>]]
#   --notes           what is new, in Markdown. Without it: this version's section of CHANGELOG.md.
#   --test-bundle-id  only builds dist/test/GlobeDictate.app under another bundle id. Launch that
#                     one for tests: an app opened under the real id takes over its permissions.
#                     Take one that starts with "local.globedictate.": it gets folders of its own.
#   --test-version    the version of the test app
#   --test-feed       the test app looks for updates there, for example http://localhost:8000/appcast.xml.
#                     Its DMG and its feed are made too, all in dist/test/<version>. The app with the
#                     lower version can then be updated from a server for the folder of the higher one.
# The version is read from the file VERSION; set the environment variable VERSION to override it.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${VERSION:-$(<"$REPO/VERSION")}"
BUNDLE_ID="local.globedictate"
# The certificate makes every version the same app for macOS, which then keeps the permissions. It is
# self-made and holds no name. macOS does not trust it, so it has to be named by its SHA-1.
CERTIFICATE="AA26B6F5CD9344D1FF8E1260A141E17C659F3343"
# Installed apps look for updates here for good. The account's present name, not one that GitHub
# only redirects from.
OWNER="basekin"
REPOSITORY="https://github.com/$OWNER/GlobeDictate"
FEED="$REPOSITORY/releases/latest/download/appcast.xml"
DOWNLOADS="$REPOSITORY/releases/download/v$VERSION"
# Its private half is in the login keychain; see write_appcast.sh.
PUBLIC_KEY="IGPb1JT/ozvsEimCcn6RUoaIv/FfztYKDACUoirABgU="
IS_TEST=false
NOTES=""

fail() {
    echo "error: $*" >&2
    exit 1
}

# The section of CHANGELOG.md for this version, without its heading.
changelog() {
    awk -v heading="v$VERSION" '/^## /{ is_ours = $2 == heading; next } is_ours' "$REPO/CHANGELOG.md"
}

while [[ $# -gt 0 ]]; do
    [[ $# -gt 1 ]] || fail "$1 needs a value, or is unknown; see the top of $0"
    case "$1" in
        --notes) NOTES="$2" ;;
        --test-bundle-id)
            [[ "$2" != "$BUNDLE_ID" ]] || fail "that is the real bundle id"
            IS_TEST=true BUNDLE_ID="$2" FEED="" ;;
        --test-version) TEST_VERSION="$2" ;;
        --test-feed) TEST_FEED="$2" ;;
        *) fail "unknown option $1; see the top of $0" ;;
    esac
    shift 2
done
if $IS_TEST; then
    VERSION="${TEST_VERSION:-$VERSION}"
    FEED="${TEST_FEED:-}"
    DOWNLOADS="${FEED%/*}"
elif [[ -n "${TEST_VERSION:-}${TEST_FEED:-}" ]]; then
    fail "--test-version and --test-feed need --test-bundle-id"
fi

# 0.0.6-beta and 0.0.6 have the same number for macOS and Sparkle, which would never offer the
# second to users of the first.
if ! $IS_TEST && [[ "$VERSION" == *-* ]]; then
    fail "$VERSION: a release needs a version without a suffix; take the next number instead"
fi

# Nothing that is published may tell who built it.
personal=("$HOME" "/Users/$(id -un)" "$(id -un)")
for detail in "$(git -C "$REPO" config user.email || true)" "$(git -C "$REPO" config user.name || true)" \
    "$(security find-identity -v -p codesigning | sed -n 's/.*[ "]\([^ "]*@[^ "]*\)[ "].*/\1/p' | head -1)"; do
    # Also the name in front of the @, without the number and + that GitHub puts before it.
    if [[ -n "$detail" ]]; then personal+=("$detail"); fi
    if [[ "$detail" == *@* ]]; then name="${detail%@*}"; personal+=("${name#*+}"); fi
done
# GitHub accounts this Mac is signed in to. The names are not written here, as this file is public.
while read -r name; do personal+=("$name"); done < <(
    sed -n 's/^        \([A-Za-z0-9-]*\):.*/\1/p' "$HOME/.config/gh/hosts.yml" 2>/dev/null || true
)
refuse_personal_data() { # what it is, file or folder
    local text found
    for text in "${personal[@]}"; do
        # The public account. It must match as a whole: names that contain it are still found.
        if [[ "$text" == "$OWNER" ]]; then continue; fi
        if found="$(grep -rlaiF -- "$text" "$2")"; then
            fail "personal data in $1 (user name, home folder or e-mail address):"$'\n'"$found"
        fi
    done
}

# Everything that can be missing is looked for before the long part.
security find-identity -p codesigning | grep "$CERTIFICATE" >/dev/null ||
    fail "the certificate \"Globe Dictate Release\" ($CERTIFICATE) is not in the keychain." \
        "Without it macOS would take the new version for another app, so there is no other way to sign."
if [[ -n "$FEED" ]]; then
    security find-generic-password -s https://sparkle-project.org -a globe-dictate >/dev/null 2>&1 ||
        fail "the key that signs updates (account \"globe-dictate\") is not in the keychain"
    if [[ -n "$NOTES" ]]; then
        [[ -s "$NOTES" ]] || fail "no notes in $NOTES"
    else
        [[ -f "$REPO/CHANGELOG.md" ]] || fail "there is no CHANGELOG.md here; name a file with --notes"
        [[ "$(changelog)" == *[![:space:]]* ]] || fail "CHANGELOG.md says nothing under \"## v$VERSION\""
    fi
fi

mkdir -p "$REPO/dist/build" "$REPO/dist/release" "$REPO/dist/test"
STAGING="$(mktemp -d "$REPO/dist/build/package.XXXXXX")"
trap 'rm -rf "${STAGING:?}"' EXIT
APP="$STAGING/dmg/GlobeDictate.app"
RESOURCES="$APP/Contents/Resources"

if [[ -n "$FEED" ]]; then
    if [[ -n "$NOTES" ]]; then cp "$NOTES" "$STAGING/notes.md"; else changelog > "$STAGING/notes.md"; fi
    refuse_personal_data "the notes" "$STAGING/notes.md"
fi

mkdir "$STAGING/dmg"
"$REPO/scripts/assemble_app.sh" "$APP" "$BUNDLE_ID" "$VERSION"
"$REPO/scripts/build_runtime.sh" "$STAGING/runtime"
mv "$STAGING/runtime/python" "$STAGING/runtime/licenses" "$RESOURCES/"
cp "$REPO/.build/artifacts/sparkle/Sparkle/LICENSE" "$RESOURCES/licenses/Sparkle-LICENSE.txt"
plutil -insert GlobeDictateHasOwnPython -bool true "$APP/Contents/Info.plist"
if [[ -n "$FEED" ]]; then
    # Without a feed the app has no updater. One look a day, no download without a click, nothing
    # about this Mac is sent. The feed itself must be signed and meant for this app. A signature that
    # fails never expires (0), as the key cannot be replaced without a Developer ID anyway.
    PLIST="$APP/Contents/Info.plist"
    plutil -insert SUFeedURL -string "$FEED" "$PLIST"
    plutil -insert SUPublicEDKey -string "$PUBLIC_KEY" "$PLIST"
    plutil -insert SUScheduledCheckInterval -integer 86400 "$PLIST"
    plutil -insert SUSignedFeedFailureExpirationInterval -integer 0 "$PLIST"
    for key in SUEnableAutomaticChecks SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier; do
        plutil -insert "$key" -bool true "$PLIST"
    done
    for key in SUAutomaticallyUpdate SUAllowsAutomaticUpdates SUEnableSystemProfiling SUAllowsPackageUpdates; do
        plutil -insert "$key" -bool false "$PLIST"
    done
    # For http://localhost.
    if $IS_TEST; then plutil -insert NSAppTransportSecurity -json '{"NSAllowsLocalNetworking": true}' "$PLIST"; fi
fi
# The compiler leaves a search path into this Mac's developer tools.
otool -l "$APP/Contents/MacOS/GlobeDictate" | sed -n 's/^ *path \(\/.*\) (offset [0-9]*)$/\1/p' | while read -r rpath; do
    install_name_tool -delete_rpath "$rpath" "$APP/Contents/MacOS/GlobeDictate" 2>/dev/null
done
# Debug information names the source files on this Mac.
strip -S -x "$APP/Contents/MacOS/GlobeDictate"

refuse_personal_data "the bundle" "$APP"

# The app's own license, which names the author on purpose, so it is added after the check.
mkdir "$RESOURCES/licenses/GlobeDictate"
cp "$REPO"/{LICENSE.md,NOTICE,TRADEMARKS.md} "$RESOURCES/licenses/GlobeDictate/"

# Not the Apple Development certificate: it contains an e-mail address.
"$REPO/scripts/sign_app.sh" "$APP" "$CERTIFICATE"
# The permissions hang on this line. It must never change.
requirement="$(codesign -d -r- "$APP" 2>/dev/null | sed -n 's/^\(# \)*designated => //p')"
expected="identifier \"$BUNDLE_ID\" and certificate leaf = H\"$(tr 'A-F' 'a-f' <<<"$CERTIFICATE")\""
[[ "$requirement" == "$expected" ]] || fail "unexpected designated requirement: $requirement"

if $IS_TEST && [[ -z "$FEED" ]]; then
    rm -rf "${REPO:?}/dist/test/GlobeDictate.app"
    mv "$APP" "$REPO/dist/test/"
    echo "Test app: $REPO/dist/test/GlobeDictate.app ($BUNDLE_ID)"
    exit
fi

OUT="$REPO/dist/release"
if $IS_TEST; then
    OUT="$REPO/dist/test/$VERSION"
    rm -rf "${OUT:?}"
    mkdir "$OUT"
fi
DMG="$OUT/GlobeDictate-$VERSION-mac-arm64.dmg"
ln -s /Applications "$STAGING/dmg/Applications"
hdiutil create -quiet -ov -volname "Globe Dictate" -srcfolder "$STAGING/dmg" -fs HFS+ -format ULMO "$DMG"
hdiutil verify -quiet "$DMG"
"$REPO/scripts/write_appcast.sh" "$APP" "$DMG" "$DOWNLOADS/$(basename "$DMG")" "$STAGING/notes.md" "$OUT/appcast.xml"
refuse_personal_data "the feed" "$OUT/appcast.xml"
if ! $IS_TEST; then
    # What the app and the feed really say: the same account and repository, and where the files go.
    feed="$(plutil -extract SUFeedURL raw -o - "$APP/Contents/Info.plist")"
    download="$(xmllint --xpath 'string(//enclosure/@url)' "$OUT/appcast.xml")"
    [[ "${feed%/releases/latest/download/appcast.xml}" == "${download%"/releases/download/v$VERSION/$(basename "$DMG")"}" ]] ||
        fail "the app looks for updates at $feed, but the feed offers $download"
fi
echo "App: $(du -sh "$APP" | cut -f1)"
echo "DMG: $DMG ($(($(stat -f %z "$DMG") / 1000000)) MB)"
echo "SHA-256: $(shasum -a 256 "$DMG" | cut -d' ' -f1)"
echo "Feed: $OUT/appcast.xml"
if $IS_TEST; then
    mv "$APP" "$OUT/"
    echo "Test app: $OUT/GlobeDictate.app ($BUNDLE_ID)"
fi
