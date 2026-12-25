#!/bin/bash
# Signs an assembled app from the inside out, everything with the same identity.
# usage: sign_app.sh <path of the .app> <identity: a certificate's SHA-1, or - for ad hoc>
# Not --deep, which Sparkle's documentation warns of, and no hardened runtime: it is only of use
# with a notarized app, and would keep the bundled Python from loading its libraries.
set -euo pipefail

APP="${1:?path of the .app}"
IDENTITY="${2:?identity}"
TIME_LIMIT=60
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
PYTHON="$APP/Contents/Resources/python"
LOG="$(mktemp -t sign_app)"
trap 'rm -f "$LOG"' EXIT

sign() { # files...
    local status=0
    # macOS has no timeout(1). The alarm ends codesign if it waits for a keychain dialog.
    perl -e 'alarm shift; exec @ARGV' "$TIME_LIMIT" \
        codesign --force --timestamp=none --sign "$IDENTITY" "$@" 2>"$LOG" || status=$?
    if [[ $status -eq 142 ]]; then
        echo "error: codesign did not finish in $TIME_LIMIT s; is a keychain dialog waiting for an answer?" \
            "Choose \"Always Allow\" there, then run this again." >&2
        exit 1
    elif [[ $status -ne 0 ]]; then
        echo "error: codesign failed ($status):" >&2
        cat "$LOG" >&2
        exit 1
    fi
}

xattr -cr "$APP"
sign "$SPARKLE/Versions/B/Autoupdate"
sign "$SPARKLE/Versions/B/Updater.app"
sign "$SPARKLE"
if [[ -d "$PYTHON" ]]; then
    files=()
    while IFS= read -r -d '' file; do files+=("$file"); done < <(
        find "$PYTHON" -type f \( -name '*.so' -o -name '*.dylib' -o -path '*/bin/python3.13' \) -print0
    )
    sign "${files[@]}"
fi
sign "$APP"
codesign --verify --deep --strict "$APP"
