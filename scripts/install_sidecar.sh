#!/bin/bash
# Creates (or updates) the Python environment the transcription sidecar runs in.
# Safe to run again: an existing environment is reused.
set -euo pipefail

PYTHON="/Library/Frameworks/Python.framework/Versions/3.13/bin/python3"
VENV="$HOME/Library/Application Support/GlobeDictate/venv"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ ! -x "$PYTHON" ]]; then
    echo "error: Python 3.13 not found at $PYTHON (install it from python.org)" >&2
    exit 1
fi

"$PYTHON" -m venv "$VENV"
"$VENV/bin/python" -m pip install --disable-pip-version-check -r "$REPO/sidecar/requirements.txt"
"$VENV/bin/python" -I -c "import mlx_whisper"
echo "Sidecar environment ready: $VENV"
