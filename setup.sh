#!/usr/bin/env bash
set -euo pipefail

ROOT="$(dirname "$(realpath "$0")")"

python3 -m venv "$ROOT/.venv"
"$ROOT/.venv/bin/pip" install -q -r "$ROOT/requirements.txt"
echo "Created venv: $ROOT/.venv"

echo "Downloading projection grids..."
projsync --source-id uk_os

# Patch rio-rgbify: densify_pts=0 causes "must be at least 2" error with newer rasterio
# See <https://github.com/mapbox/rio-rgbify/issues/39>
echo "Patching rio-rgbify..."
sed -i 's/densify_pts=0//g' \
    "$ROOT/.venv/lib/"python3.*/site-packages/rio_rgbify/mbtiler.py
