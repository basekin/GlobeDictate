#!/bin/bash
# Builds dist/GlobeDictate.app, signs it and installs it to ~/Applications.
# A running copy is quit first; it is not started again.
set -euo pipefail

BUNDLE_ID="local.globedictate"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$REPO/dist/GlobeDictate.app"
INSTALLED="$HOME/Applications/GlobeDictate.app"

fail() {
    echo "error: $*" >&2
    exit 1
}

running_pids() {
    local asn
    for asn in $(lsappinfo find "bundleid=$BUNDLE_ID"); do
        lsappinfo info -only pid "$asn" | sed -n 's/^"pid"=\([0-9][0-9]*\)$/\1/p'
    done
}

# Never replace an app that is not ours.
if [[ -e "$INSTALLED" ]]; then
    existing="$(plutil -extract CFBundleIdentifier raw -o - "$INSTALLED/Contents/Info.plist" 2>/dev/null || true)"
    [[ "$existing" == "$BUNDLE_ID" ]] || fail "$INSTALLED is another app (bundle id: ${existing:-none})"
fi

"$REPO/scripts/assemble_app.sh" "$APP" "$BUNDLE_ID"

# The certificate's name contains an e-mail address, so only its type is printed.
IDENTITY="$(security find-identity -v -p codesigning | awk '/"Apple Development/ { print $2; exit }')"
if [[ -n "$IDENTITY" ]]; then
    echo "Signing with: Apple Development"
else
    IDENTITY="-"
    echo "warning: no Apple Development identity, signing ad hoc;" \
        "macOS will ask for the permissions again after every build" >&2
fi
"$REPO/scripts/sign_app.sh" "$APP" "$IDENTITY"

# Copy next to the installed app first, then swap: a failed copy leaves the installed app alone.
mkdir -p "$HOME/Applications"
STAGING="$(mktemp -d "$HOME/Applications/.GlobeDictate.XXXXXX")"
clean_up() {
    if [[ -e "$STAGING/old.app" && ! -e "$INSTALLED" ]]; then
        mv "$STAGING/old.app" "$INSTALLED" || {
            echo "error: the previous app is in $STAGING" >&2
            return
        }
    fi
    rm -rf "$STAGING"
}
trap clean_up EXIT
ditto "$APP" "$STAGING/new.app"

for pid in $(running_pids); do
    echo "Quitting the running copy (pid $pid)"
    kill -TERM "$pid" 2>/dev/null || true
    for _ in {1..50}; do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    ! kill -0 "$pid" 2>/dev/null || fail "the running copy (pid $pid) did not quit"
done

if [[ -e "$INSTALLED" ]]; then mv "$INSTALLED" "$STAGING/old.app"; fi
mv "$STAGING/new.app" "$INSTALLED"
echo "Installed: $INSTALLED"
