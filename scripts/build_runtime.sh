#!/bin/bash
# Creates the relocatable Python runtime of the downloadable app: a trimmed python-build-standalone
# with the packages of sidecar/requirements-bundle.txt. Everything downloaded is pinned by hash and
# kept in dist/build; nothing is installed on this Mac.
# usage: build_runtime.sh <folder to create>   (contains python/ and licenses/)
set -euo pipefail

OUT="${1:?folder to create}"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$REPO/dist/build"
DOWNLOADS="$WORK/downloads"

PBS=20261215
PYTHON_ARCHIVE="cpython-3.13.18+$PBS-aarch64-apple-darwin-install_only_stripped.tar.gz"
MLX_EXAMPLES=796f5b53cab69a3d48a44233ce21aae889e94a08

if [[ -e "$OUT" ]]; then
    echo "error: $OUT exists already" >&2
    exit 1
fi
mkdir -p "$DOWNLOADS" "$OUT/licenses"
TEMP="$(mktemp -d "$WORK/runtime.XXXXXX")"
trap 'rm -rf "${TEMP:?}"' EXIT

fetch() { # url, sha256, file name
    local file="$DOWNLOADS/$3"
    if ! echo "$2  $file" | shasum -a 256 --check --status 2>/dev/null; then
        curl --fail --silent --show-error --location --output "$file" "$1"
        echo "$2  $file" | shasum -a 256 --check --status || {
            echo "error: $1 does not have the expected hash" >&2
            exit 1
        }
    fi
}

fetch "https://github.com/astral-sh/python-build-standalone/releases/download/$PBS/${PYTHON_ARCHIVE/+/%2B}" \
    d48c41b0e03bb060c3a87e18b00e4b1947671fb0286fa6c9066e1637f40c82c8 "$PYTHON_ARCHIVE"
fetch "https://raw.githubusercontent.com/astral-sh/python-build-standalone/$PBS/python-licenses.rst" \
    e43fb936c6655d7996dba480d7ebdea492d6040ec388eb8ed9d1000f72de8cab python-licenses.rst
# The mlx-whisper wheel says MIT but does not contain the text.
fetch "https://raw.githubusercontent.com/ml-explore/mlx-examples/$MLX_EXAMPLES/LICENSE" \
    ccfab7ccb2ea306f71531c8ca77bb55507606cd90768b1e32b8b52ab5b48cf01 mlx-whisper-LICENSE.txt
fetch "https://raw.githubusercontent.com/openai/whisper/v20250625/LICENSE" \
    b5d65a59060e68c4ff940e1eddfa6f94b2d68fdf58ed7f4dd57721c997e35e9d openai-whisper-LICENSE.txt
cp "$DOWNLOADS"/{python-licenses.rst,mlx-whisper-LICENSE.txt,openai-whisper-LICENSE.txt} "$OUT/licenses/"
cp "$REPO"/Resources/licenses/* "$OUT/licenses/"

# The complete Python installs the packages and compiles the bytecode, but is not shipped.
tar -xzf "$DOWNLOADS/$PYTHON_ARCHIVE" -C "$TEMP"
FULL="$TEMP/python"
PYTHON="$FULL/bin/python3.13"
install_packages() { # folder, requirements, platforms...
    local folder="$1" requirements="$2" platform platforms=()
    shift 2
    for platform in "$@"; do platforms+=(--platform "$platform"); done
    "$PYTHON" -I -m pip --isolated --disable-pip-version-check --cache-dir "$DOWNLOADS/pip" \
        install --quiet --no-deps --require-hashes --only-binary :all: --no-compile \
        --python-version 3.13 --implementation cp --abi cp313 --abi abi3 --abi none \
        "${platforms[@]}" --target "$folder" -r "$requirements"
}
install_packages "$TEMP/packages" "$REPO/sidecar/requirements-bundle.txt" macosx_14_0_arm64 macosx_11_0_arm64
grep -E '^mlx(-metal)?==' "$REPO/sidecar/requirements-bundle.txt" > "$TEMP/mlx.txt"
install_packages "$TEMP/mlx-macos26" "$TEMP/mlx.txt" macosx_26_0_arm64

# Python without its command line tools, headers, Tcl/Tk, test suite and pip.
mkdir -p "$OUT/python/bin"
cp "$PYTHON" "$OUT/python/bin/"
rsync -a \
    --exclude 'site-packages/*' --exclude '__pycache__' --exclude '/python3.13/test' --exclude 'idlelib' \
    --exclude 'tkinter' --exclude '_tkinter*' --exclude 'turtledemo' --exclude 'ensurepip' \
    --exclude 'pydoc_data' --exclude '/python3.13/config-*' \
    --include '/python3.13/***' --exclude '*' \
    "$FULL/lib/" "$OUT/python/lib/"
# Packages without scripts (their first line names this Mac's folders), install records, headers and
# tests. torch_whisper.py needs torch; __main__ and cli are tools.
SITE="$OUT/python/lib/python3.13/site-packages"
rsync -a \
    --exclude '/bin' --exclude '/build' --exclude '__pycache__' --exclude 'RECORD' --exclude 'INSTALLER' --exclude 'REQUESTED' \
    --exclude 'direct_url.json' --exclude '/mlx/include' --exclude '/mlx/share' --exclude '/mlx/lib/cmake' \
    --exclude '/numpy/**/tests' --exclude '/numpy/_core/include' --exclude '/numpy/_core/lib' \
    --exclude '/mlx_whisper/torch_whisper.py' --exclude '/mlx_whisper/timing.py' \
    "$TEMP/packages/" "$SITE/"
# The original imports numba, llvmlite and scipy (250 MB) for word timestamps, which the app never asks for.
cp "$REPO/scripts/runtime/timing.py" "$SITE/mlx_whisper/"
# A second build of mlx, put first on Python's path where it runs.
rsync -a --exclude '/mlx/include' --exclude '/mlx/share' --exclude '/mlx/lib/cmake' \
    "$TEMP/mlx-macos26/mlx" "$OUT/python/lib/mlx-macos26/"
cp "$REPO/scripts/runtime/sitecustomize.py" "$SITE/"

# The app runs Python with -B, so the bytecode must be there already. It is never checked against
# the sources' dates, which copying may change, and names no folder of this Mac.
"$PYTHON" -I -m compileall -q -j 0 --invalidation-mode unchecked-hash -s "$OUT/python" -p python "$OUT/python/lib"
"$OUT/python/bin/python3.13" -I -B -c "import mlx_whisper"
GLOBE_DICTATE_MLX=compatible "$OUT/python/bin/python3.13" -I -B -c "import mlx_whisper"
