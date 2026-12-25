#!/bin/bash
# Signs a DMG for Sparkle and writes the signed feed that offers it. The private key stays in the
# login keychain (account "globe-dictate"); Sparkle's own tool reads it there.
# usage: write_appcast.sh <app> <dmg> <download url of the dmg> <notes.md> <appcast.xml to write>
set -euo pipefail

APP="${1:?app}" DMG="${2:?dmg}" URL="${3:?download url}" NOTES="${4:?notes}" OUT="${5:?appcast.xml}"
ACCOUNT="globe-dictate"
TIME_LIMIT=120
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Downloaded and verified by Swift Package Manager together with the framework.
SIGN_UPDATE="$REPO/.build/artifacts/sparkle/Sparkle/bin/sign_update"

fail() {
    echo "error: $*" >&2
    exit 1
}

plist() { plutil -extract "$1" raw -o - "$APP/Contents/Info.plist"; }

sign_update() { # arguments of sign_update...
    local status=0
    # macOS has no timeout(1). The alarm ends the tool if it waits for a keychain dialog.
    perl -e 'alarm shift; exec @ARGV' "$TIME_LIMIT" "$SIGN_UPDATE" --account "$ACCOUNT" "$@" || status=$?
    if [[ $status -eq 142 ]]; then
        fail "sign_update did not finish in $TIME_LIMIT s; is a keychain dialog waiting for an answer?" \
            "Allow access to the key \"$ACCOUNT\", then run this again."
    elif [[ $status -ne 0 ]]; then
        fail "sign_update failed ($status)"
    fi
}

! grep -qF ']]>' "$NOTES" || fail "the notes contain ]]>, which ends their place in the feed"
signature="$(sign_update -p "$DMG")"
swift "$REPO/scripts/check_signature.swift" "$(plist SUPublicEDKey)" "$signature" "$DMG" ||
    fail "the key in the keychain does not belong to the public key in the app; no app could install this update"

cat > "$OUT" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>Globe Dictate</title>
        <sparkle:bundleIdentifier>$(plist CFBundleIdentifier)</sparkle:bundleIdentifier>
        <item>
            <title>$(plist GlobeDictateFullVersion)</title>
            <link>https://github.com/basekin/GlobeDictate/releases/latest</link>
            <pubDate>$(LC_ALL=C date -R)</pubDate>
            <sparkle:version>$(plist CFBundleVersion)</sparkle:version>
            <sparkle:shortVersionString>$(plist GlobeDictateFullVersion)</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>$(plist LSMinimumSystemVersion).0</sparkle:minimumSystemVersion>
            <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
            <description sparkle:format="markdown"><![CDATA[$(<"$NOTES")]]></description>
            <enclosure url="$URL" length="$(stat -f %z "$DMG")" type="application/octet-stream" sparkle:edSignature="$signature"/>
        </item>
    </channel>
</rss>
XML
xmllint --noout "$OUT"
sign_update "$OUT"
grep -q 'sparkle-signatures' "$OUT" || fail "$OUT was not signed"
