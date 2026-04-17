#!/usr/bin/env bash
# build_terr5_raster_dem.sh [mosaic.vrt] [workdir] [output_file]
#
# Builds a Maplibre-compatible raster-dem MBTiles (Mapbox RGB encoding)
# from a Terrain 5 VRT mosaic, up to zoom 14 at native 5m resolution.
#
# Mapbox RGB encoding: elevation = -10000 + (R*256*256 + G*256 + B) * 0.1
#
# The source VRT must be declared as EPSG:7405 (BNG + ODN height) so that
# gdalwarp applies the OSTN15 horizontal shift when reprojecting to Web Mercator.
# Output heights are ODN (Ordnance Datum Newlyn), matching UK map conventions.
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
VENV="$SCRIPT_DIR/.venv"

[[ -x "$VENV/bin/rio" ]] || { echo "ERROR: venv not set up — run ./setup_venv.sh" >&2; exit 1; }
command -v gdalwarp >/dev/null || { echo "ERROR: gdalwarp not found" >&2; exit 1; }

INPUT_VRT="${1:-./scratch/mosaic/mosaic.vrt}"
WORK_DIR="${2:-./scratch/raster}"
OUTPUT_FILE="${3:-./out/edu.os-terrain-5-rgb.mbtiles}"

mkdir -p "$WORK_DIR"
mkdir -p "$(dirname "$OUTPUT_FILE")"

INPUT_VRT="$(realpath "$INPUT_VRT")"
WORK_DIR="$(realpath "$WORK_DIR")"
OUTPUT_FILE="$(realpath "$OUTPUT_FILE")"

echo "Input:  $INPUT_VRT"
echo "Work:   $WORK_DIR"
echo "Output: $OUTPUT_FILE"
echo "Start time: $(date -u +"%Y-%m-%dT%H:%M:%SZ")"

rm -rf "${WORK_DIR:?}/"*
rm -f "${OUTPUT_FILE:?}"

# ── Step 1: warp to Web Mercator ─────────────────────────────────────────────
echo "Checking transform pipeline..."
PROJ_OP=$(projinfo -s EPSG:7405 -t EPSG:3857 --grid-check known_available -o PROJ --single-line --quiet 2>&1) || true
echo "  $PROJ_OP"
echo "$PROJ_OP" | grep -q "OSTN15" || { echo "ERROR: OSTN15 grid not used in transform — grids may be missing" >&2; exit 1; }

echo "Warping to Web Mercator..."
WARPED="$WORK_DIR/warped.tif"

gdalwarp \
    -s_srs EPSG:7405 \
    -t_srs EPSG:3857 \
    -tr 5 5 \
    -r bilinear \
    -of GTiff \
    -ot Float32 \
    -co COMPRESS=LZW \
    -co PREDICTOR=2 \
    -co BIGTIFF=YES \
    -co TILED=YES \
    -co BLOCKXSIZE=512 \
    -co BLOCKYSIZE=512 \
    -wm 4000 \
    -multi \
    -wo NUM_THREADS=ALL_CPUS \
    -dstnodata 0 \
    "$INPUT_VRT" \
    "$WARPED"

# ── Step 2: encode as Mapbox RGB MBTiles ─────────────────────────────────────
echo "Encoding Mapbox RGB tiles..."
"$VENV/bin/rio" rgbify \
    --min-z 6 \
    --max-z 14 \
    --base-val -10000 \
    --interval 0.1 \
    --format webp \
    -j "$(nproc)" \
    "$WARPED" \
    "$OUTPUT_FILE"

echo "Done: $OUTPUT_FILE"
