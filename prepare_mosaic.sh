#!/usr/bin/env bash
# prepare_mosaic.sh [--test] [input_dir] [output_dir]
#
# Extracts OS Terrain 5 DTM tiles and builds a VRT mosaic ready for
# downstream warping/tiling. The VRT declares EPSG:7405 (BNG + ODN height)
# as source CRS so that tools like gdalwarp can apply the OSTN15 + OSGM15
# datum shift when reprojecting.
#
# Input:  directory of OS Terrain 5 zip files containing terrain-5-dtm_*/
#         ASCII grid tiles in BNG (OSGB36 horizontal, ODN vertical)
# Output: tiles/ subdirectory of extracted .asc files + mosaic.vrt
#
set -euo pipefail

TEST_MODE=0
ARGS=()
for arg in "$@"; do
    [[ "$arg" == "--test" ]] && TEST_MODE=1 || ARGS+=("$arg")
done
set -- "${ARGS[@]}"

INPUT_DIR="${1:-./input}"
OUTPUT_DIR="${2:-./scratch/mosaic}"

test -d "$INPUT_DIR" || { echo "ERROR: input directory not found: $INPUT_DIR" >&2; exit 1; }
[[ -n "$OUTPUT_DIR" ]] || { echo "ERROR: OUTPUT_DIR is empty" >&2; exit 1; }
mkdir -p "$OUTPUT_DIR"
rm -r "${OUTPUT_DIR:?}/"*

INPUT_DIR="$(realpath "$INPUT_DIR")"
OUTPUT_DIR="$(realpath "$OUTPUT_DIR")"

TILES_DIR="$OUTPUT_DIR/tiles"
mkdir -p "$TILES_DIR"

echo "Input:  $INPUT_DIR"
echo "Output: $OUTPUT_DIR"
[[ "$TEST_MODE" -eq 1 ]] && echo "[TEST MODE] Processing first zip only"

# ── Step 1: extract DTM .asc tiles ───────────────────────────────────────────
echo "Extracting DTM tiles..."
mapfile -t ZIPS < <(ls "$INPUT_DIR"/*.zip 2>/dev/null)
[[ "$TEST_MODE" -eq 1 ]] && ZIPS=("${ZIPS[0]}")
ZIP_TOTAL="${#ZIPS[@]}"
echo "Extracting $ZIP_TOTAL zip(s) in parallel..."
export TILES_DIR
parallel --bar -j "$(nproc)" \
    'unzip -q -o {} "**/*.asc" -d "$TILES_DIR"' \
    ::: "${ZIPS[@]}"

ASC_COUNT=$(find "$TILES_DIR" -name '*.asc' | wc -l | tr -d ' ')
echo "Found $ASC_COUNT .asc tiles"
[[ "$ASC_COUNT" -gt 0 ]] || { echo "ERROR: no .asc files found in zips" >&2; exit 1; }

# ── Step 2: convert .asc tiles to Float32 GeoTIFF ───────────────────────────
echo "Converting tiles to Float32 GeoTIFF..."
TIFF_DIR="$OUTPUT_DIR/tiffs"
mkdir -p "$TIFF_DIR"
ASC_TOTAL=$(find "$TILES_DIR" -name '*.asc' | wc -l | tr -d ' ')
echo "Converting $ASC_TOTAL tile(s) in parallel..."
convert_tile() {
    : "${TILES_DIR:?}" "${TIFF_DIR:?}"
    local asc="$1"
    local rel="${asc#"$TILES_DIR/"}"
    local tif="$TIFF_DIR/${rel%.asc}.tif"
    mkdir -p "$(dirname "$tif")"
    gdal_translate -q -ot Float32 -of GTiff "$asc" "$tif"
}
export -f convert_tile
export TILES_DIR TIFF_DIR
find "$TILES_DIR" -name '*.asc' -print0 | parallel --bar -0 -j "$(nproc)" convert_tile

echo "Removing .asc files..."
find "$TILES_DIR" -name '*.asc' -delete

# ── Step 3: build VRT mosaic ──────────────────────────────────────────────────
# Override SRS to EPSG:7405 (BNG horizontal + ODN height) so downstream tools
# use the authoritative compound CRS rather than the ESRI WKT in the .prj files.
echo "Building VRT mosaic..."
find "$TIFF_DIR" -name '*.tif' | sort > "$OUTPUT_DIR/tile_list.txt"

gdalbuildvrt \
    -overwrite \
    -a_srs EPSG:7405 \
    -srcnodata -9999 \
    -vrtnodata -9999 \
    -input_file_list "$OUTPUT_DIR/tile_list.txt" \
    "$OUTPUT_DIR/mosaic.vrt"

echo
echo "Done: $OUTPUT_DIR/mosaic.vrt"
gdalinfo "$OUTPUT_DIR/mosaic.vrt" | grep -E 'Size|Origin|Pixel|Band|NoData'
