#!/usr/bin/env bash
# compare_resamplers.sh [mosaic.vrt] [output_dir]
#
# Warps a small area around Cairn Gorm summit (NH 005 040, BNG) using several
# resampling methods so you can compare their effect on elevation data.
# Output: one Float32 GeoTIFF per method in output_dir.
#
set -euo pipefail

HTML_ONLY=0
MAPS_ONLY=0
BILINEAR_ONLY=0
ARGS=()
for arg in "$@"; do
    case "$arg" in
        --html-only)    HTML_ONLY=1 ;;
        --maps-only)    MAPS_ONLY=1 ;;
        --bilinear-only) BILINEAR_ONLY=1 ;;
        *) ARGS+=("$arg") ;;
    esac
done
set -- "${ARGS[@]+"${ARGS[@]}"}"

INPUT_VRT="${1:-./scratch/mosaic/mosaic.vrt}"
OUT_DIR="${2:-./scratch/resample_compare}"

# Cairn Gorm: BNG easting ~300005, northing ~804040
# 8km box — large enough that gdaldem has real neighbours at edges
XMIN=296000
YMIN=800000
XMAX=304000
YMAX=808000

mkdir -p "$OUT_DIR"
OUT_DIR="$(realpath "$OUT_DIR")"

STATS_ROWS=""
DIFF_RANGE=1

if [[ "$HTML_ONLY" -eq 0 ]]; then
test -f "$INPUT_VRT" || { echo "ERROR: VRT not found: $INPUT_VRT" >&2; exit 1; }
INPUT_VRT="$(realpath "$INPUT_VRT")"

rm -rf "${OUT_DIR:?}/"*

echo "Input:  $INPUT_VRT"
echo "Output: $OUT_DIR"
echo "Extent: $XMIN $YMIN → $XMAX $YMAX (EPSG:27700)"
echo

if [[ "$BILINEAR_ONLY" -eq 1 ]]; then
    METHODS=(bilinear)
else
    METHODS=(near bilinear cubic cubicspline lanczos average)
fi

# ── Warps ────────────────────────────────────────────────────────────────────
for METHOD in "${METHODS[@]}"; do
    OUT="$OUT_DIR/${METHOD}.tif"
    echo "Warping: $METHOD → $OUT"
    gdalwarp \
        -s_srs EPSG:7405 \
        -t_srs EPSG:3857 \
        -te $XMIN $YMIN $XMAX $YMAX \
        -te_srs EPSG:27700 \
        -tr 5 5 \
        -r "$METHOD" \
        -of GTiff \
        -ot Float32 \
        -co COMPRESS=NONE \
        -co TILED=YES \
        -co BLOCKXSIZE=512 \
        -co BLOCKYSIZE=512 \
        -wo NUM_THREADS=ALL_CPUS \
        -dstnodata 0 \
        -overwrite \
        "$INPUT_VRT" \
        "$OUT"
done

# ── Tiles ────────────────────────────────────────────────────────────────────
echo
echo "Encoding Mapbox RGB tiles..."
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
VENV="$SCRIPT_DIR/.venv"
[[ -x "$VENV/bin/rio" ]] || { echo "ERROR: venv not set up — run ./setup.sh" >&2; exit 1; }
for METHOD in "${METHODS[@]}"; do
    echo "  rgbify: $METHOD"
    "$VENV/bin/rio" rgbify \
        --min-z 10 \
        --max-z 15 \
        --base-val -10000 \
        --interval 0.1 \
        --format webp \
        -j "$(nproc)" \
        "$OUT_DIR/${METHOD}.tif" \
        "$OUT_DIR/${METHOD}_tiles.mbtiles"
    "$VENV/bin/mb-util" --silent --image_format webp \
        "$OUT_DIR/${METHOD}_tiles.mbtiles" "$OUT_DIR/${METHOD}_tiles"
    rm "$OUT_DIR/${METHOD}_tiles.mbtiles"
done

echo
echo "Encoding resolution comparison tiles (bilinear, full extent)..."
for RES in 5 10; do
    OUT_RES="$OUT_DIR/res${RES}_full.tif"
    echo "  Warping: ${RES}m full extent"
    gdalwarp \
        -s_srs EPSG:7405 \
        -t_srs EPSG:3857 \
        -te $XMIN $YMIN $XMAX $YMAX \
        -te_srs EPSG:27700 \
        -tr "$RES" "$RES" \
        -r bilinear \
        -of GTiff \
        -ot Float32 \
        -co COMPRESS=NONE \
        -co TILED=YES \
        -co BLOCKXSIZE=512 \
        -co BLOCKYSIZE=512 \
        -wo NUM_THREADS=ALL_CPUS \
        -dstnodata 0 \
        -overwrite \
        "$INPUT_VRT" \
        "$OUT_RES"
    echo "  rgbify: res${RES}"
    "$VENV/bin/rio" rgbify \
        --min-z 10 \
        --max-z 15 \
        --base-val -10000 \
        --interval 0.1 \
        --format webp \
        -j "$(nproc)" \
        "$OUT_RES" \
        "$OUT_DIR/res${RES}_tiles.mbtiles"
    "$VENV/bin/mb-util" --silent --image_format webp \
        "$OUT_DIR/res${RES}_tiles.mbtiles" "$OUT_DIR/res${RES}_tiles"
    rm "$OUT_DIR/res${RES}_tiles.mbtiles" "$OUT_RES"
done

# ── Static analysis (skipped under --maps-only) ───────────────────────────────
if [[ "$MAPS_ONLY" -eq 0 ]]; then

echo
echo "Generating hillshades..."
for METHOD in "${METHODS[@]}"; do
    echo "Hillshade: $METHOD"
    gdaldem hillshade \
        -of GTiff \
        -co COMPRESS=NONE \
        "$OUT_DIR/${METHOD}.tif" \
        "$OUT_DIR/${METHOD}_hillshade.tif"
done

echo
echo "Converting hillshades to PNG..."
for METHOD in "${METHODS[@]}"; do
    gdal_translate \
        -of PNG \
        -scale \
        "$OUT_DIR/${METHOD}_hillshade.tif" \
        "$OUT_DIR/${METHOD}_hillshade.png"
done

echo
echo "Generating nodata masks..."
for METHOD in "${METHODS[@]}"; do
    # nodata pixels → white (255), valid pixels → black (0)
    gdal_calc.py \
        -A "$OUT_DIR/${METHOD}.tif" \
        --outfile="$OUT_DIR/${METHOD}_nodata.tif" \
        --calc="numpy.where(A==-9999, numpy.uint8(255), numpy.uint8(0))" \
        --type=Byte \
        --NoDataValue=None \
        --quiet
    gdal_translate -q -of PNG \
        "$OUT_DIR/${METHOD}_nodata.tif" \
        "$OUT_DIR/${METHOD}_nodata.png"
    rm "$OUT_DIR/${METHOD}_nodata.tif"
done

echo
echo "Computing diffs vs bilinear..."
for METHOD in "${METHODS[@]}"; do
    [[ "$METHOD" == "bilinear" ]] && continue
    DIFF="$OUT_DIR/${METHOD}_diff.tif"
    echo "  diff: $METHOD - bilinear"
    gdal_calc.py \
        -A "$OUT_DIR/${METHOD}.tif" \
        -B "$OUT_DIR/bilinear.tif" \
        --outfile="$DIFF" \
        --calc="numpy.where((A==-9999)|(B==-9999), float('nan'), A-B)" \
        --NoDataValue=nan \
        --quiet

    # R = positive diff, B = negative diff, G = always 0, scaled to DIFF_RANGE
    gdal_calc.py \
        -A "$DIFF" \
        --outfile="$OUT_DIR/${METHOD}_diff_R.tif" \
        --calc="numpy.where(numpy.isnan(A), numpy.uint8(128), numpy.clip(A / ${DIFF_RANGE} * 127 + 128, 1, 255).astype(numpy.uint8))" \
        --type=Byte --quiet
    gdal_calc.py \
        -A "$DIFF" \
        --outfile="$OUT_DIR/${METHOD}_diff_G.tif" \
        --calc="numpy.full(A.shape, 128, dtype=numpy.uint8)" \
        --type=Byte --quiet
    gdal_calc.py \
        -A "$DIFF" \
        --outfile="$OUT_DIR/${METHOD}_diff_B.tif" \
        --calc="numpy.where(numpy.isnan(A), numpy.uint8(128), numpy.clip(-A / ${DIFF_RANGE} * 127 + 128, 1, 255).astype(numpy.uint8))" \
        --type=Byte --quiet

    gdal_merge.py -q -separate \
        -o "$OUT_DIR/${METHOD}_diff_rgb.tif" \
        "$OUT_DIR/${METHOD}_diff_R.tif" \
        "$OUT_DIR/${METHOD}_diff_G.tif" \
        "$OUT_DIR/${METHOD}_diff_B.tif"
    gdal_translate -q -of PNG "$OUT_DIR/${METHOD}_diff_rgb.tif" "$OUT_DIR/${METHOD}_diff.png"

    rm "$OUT_DIR/${METHOD}_diff_R.tif" "$OUT_DIR/${METHOD}_diff_G.tif" "$OUT_DIR/${METHOD}_diff_B.tif" "$OUT_DIR/${METHOD}_diff_rgb.tif" "$DIFF"
done

echo
echo "Generating resolution comparison (bilinear, 1km×1km centre crop)..."
# Centre of the 8km box in BNG
CX=300005; CY=804040
RESOLUTIONS=(5 10 20)
for RES in "${RESOLUTIONS[@]}"; do
    OUT_RES="$OUT_DIR/res${RES}.tif"
    echo "  Warping: ${RES}m → $OUT_RES"
    gdalwarp \
        -s_srs EPSG:7405 \
        -t_srs EPSG:3857 \
        -te $((CX - 500)) $((CY - 500)) $((CX + 500)) $((CY + 500)) \
        -te_srs EPSG:27700 \
        -tr "$RES" "$RES" \
        -r bilinear \
        -of GTiff \
        -ot Float32 \
        -co COMPRESS=NONE \
        -co TILED=YES \
        -co BLOCKXSIZE=512 \
        -co BLOCKYSIZE=512 \
        -wo NUM_THREADS=ALL_CPUS \
        -dstnodata 0 \
        -overwrite \
        "$INPUT_VRT" \
        "$OUT_RES"
    gdaldem hillshade \
        -of GTiff -co COMPRESS=NONE \
        "$OUT_RES" "$OUT_DIR/res${RES}_hillshade.tif"
    gdal_translate -q -of PNG -scale \
        "$OUT_DIR/res${RES}_hillshade.tif" \
        "$OUT_DIR/res${RES}_hillshade.png"
    rm "$OUT_DIR/res${RES}_hillshade.tif"
done

echo
echo "Elevation range per method:"
for METHOD in "${METHODS[@]}"; do
    OUT="$OUT_DIR/${METHOD}.tif"
    STATS=$(gdalinfo -stats "$OUT" 2>/dev/null | grep -E "STATISTICS_(MINIMUM|MAXIMUM)" | awk -F= '{printf "%s ", $2}')
    echo "  $METHOD: $STATS"
    STATS_ROWS+="<tr><td>${METHOD}</td><td>${STATS}</td></tr>"
done

fi # --maps-only skips static analysis above

fi # --html-only skips everything above

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MAPTILER_KEY=""
[[ -f "$SCRIPT_DIR/.env.local" ]] && MAPTILER_KEY="$(grep -m1 "^MAPTILER_KEY=" "$SCRIPT_DIR/.env.local" | cut -d= -f2-)"

echo
echo "Writing index.html..."
cat > "$OUT_DIR/index.html" <<HTML
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Resampler comparison — Cairn Gorm</title>
<link rel="stylesheet" href="https://unpkg.com/maplibre-gl@5/dist/maplibre-gl.css">
<script src="https://unpkg.com/maplibre-gl@5/dist/maplibre-gl.js"></script>
<style>
  * { box-sizing: border-box; }
  body { font-family: sans-serif; background: #111; color: #eee; margin: 0; padding: 1.5rem; }
  h1 { font-size: 1.2rem; margin: 0 0 1.2rem; }
  h2 { font-size: 1rem; margin: 2rem 0 0.8rem; }
  .grid { display: grid; grid-template-columns: repeat(3, 1fr); gap: 1rem; }
  .cell { display: flex; flex-direction: column; gap: 0.4rem; }
  .cell img { width: 100%; display: block; image-rendering: pixelated; }
  .label { font-size: 0.85rem; font-weight: bold; text-align: center; }
  table { border-collapse: collapse; margin-top: 2rem; font-size: 0.85rem; }
  td, th { padding: 0.3rem 0.8rem; border: 1px solid #444; }
  th { background: #222; }
  .maps { display: grid; grid-template-columns: 1fr 1fr; gap: 1rem; }
  .map-wrap { display: flex; flex-direction: column; gap: 0.5rem; }
  .map-wrap select { background: #222; color: #eee; border: 1px solid #444; padding: 0.3rem 0.5rem; font-size: 0.85rem; width: fit-content; }
  .map { height: 500px; }
</style>
</head>
<body>
<h1>Resampler comparison &mdash; Cairn Gorm</h1>

<h2>Hillshade</h2>
<div class="grid">
$(for METHOD in near bilinear cubic cubicspline lanczos average; do
  echo "  <div class=\"cell\"><div class=\"label\">${METHOD}</div><img src=\"${METHOD}_hillshade.png\"></div>"
done)
</div>

<h2>Nodata mask <span style="font-weight:normal;color:#aaa">(white = nodata, black = valid)</span></h2>
<div class="grid">
$(for METHOD in near bilinear cubic cubicspline lanczos average; do
  echo "  <div class=\"cell\"><div class=\"label\">${METHOD}</div><img src=\"${METHOD}_nodata.png\"></div>"
done)
</div>

<h2>Elevation diff vs bilinear <span style="font-weight:normal;color:#aaa">(red = higher, blue = lower, grey = same, ±${DIFF_RANGE}m scale)</span></h2>
<div class="grid">
$(for METHOD in near cubic cubicspline lanczos average; do
  echo "  <div class=\"cell\"><div class=\"label\">${METHOD}</div><img src=\"${METHOD}_diff.png\"></div>"
done)
</div>

<h2>Resolution comparison &mdash; bilinear, 1km&times;1km centre crop <span style="font-weight:normal;color:#aaa">(displayed 8&times; CSS scale)</span></h2>
<div style="display:flex;gap:2rem;align-items:flex-start;">
$(for RES in 5 10 20; do
  echo "  <div class=\"cell\" style=\"flex:0 0 auto;\"><div class=\"label\">${RES}m</div><img src=\"res${RES}_hillshade.png\" style=\"width:800px;image-rendering:pixelated;display:block;\"></div>"
done)
</div>

<table>
  <tr><th>Method</th><th>Min / Max elevation (m)</th></tr>
  ${STATS_ROWS}
</table>

<h2>Interactive comparison</h2>
<div style="margin-bottom:0.8rem;">
  <label style="font-size:0.85rem;display:block;margin-bottom:0.3rem;">Hillshade paint (JSON)</label>
  <textarea id="hillshade-paint" rows="7" style="width:100%;max-width:600px;background:#222;color:#eee;border:1px solid #444;padding:0.4rem;font-family:monospace;font-size:0.8rem;">{
  "hillshade-method": "igor",
  "hillshade-exaggeration": 0.2,
  "hillshade-highlight-color": "rgb(255, 255, 228)",
  "hillshade-shadow-color": "rgb(114, 124, 131)"
}</textarea>
  <div style="margin-top:0.4rem;display:flex;align-items:center;gap:1rem;">
    <button onclick="applyPaint()" style="background:#333;color:#eee;border:1px solid #555;padding:0.3rem 0.8rem;cursor:pointer;font-size:0.85rem;">Apply</button>
    <label style="font-size:0.85rem;">Base:
      <select id="basemap" onchange="applyPaint()" style="background:#222;color:#eee;border:1px solid #444;padding:0.2rem 0.4rem;font-size:0.85rem;">
        <option value="os">OS Leisure</option>
        <option value="satellite">Satellite</option>
        <option value="blank">Blank</option>
      </select>
    </label>
    <label style="font-size:0.85rem;">DEM maxzoom:
      <select id="dem-maxzoom" onchange="applyDemMaxzoom()" style="background:#222;color:#eee;border:1px solid #444;padding:0.2rem 0.4rem;font-size:0.85rem;">
        <option value="11">11</option>
        <option value="12">12</option>
        <option value="13">13</option>
        <option value="14">14</option>
        <option value="15" selected>15</option>
      </select>
    </label>
    <label style="font-size:0.85rem;">Exaggeration:
      <select id="terrain-exaggeration" onchange="applyPaint()" style="background:#222;color:#eee;border:1px solid #444;padding:0.2rem 0.4rem;font-size:0.85rem;">
        <option value="0.5">0.5×</option>
        <option value="1" selected>1×</option>
        <option value="1.5">1.5×</option>
        <option value="2">2×</option>
        <option value="3">3×</option>
        <option value="5">5×</option>
      </select>
    </label>
    <label style="font-size:0.85rem;cursor:pointer;"><input type="checkbox" id="terrain-enabled" checked onchange="applyPaint()"> Terrain</label>
    <label style="font-size:0.85rem;cursor:pointer;"><input type="checkbox" id="hillshade-enabled" checked onchange="applyPaint()"> Hillshade</label>
    <span id="paint-error" style="color:#f66;font-size:0.8rem;"></span>
  </div>
  <pre><code>
{
    "hillshade-method": "multidirectional",
    "hillshade-highlight-color": ["#FF4000", "#FFFF00", "#40ff00", "#00FF80"],
    "hillshade-shadow-color": ["#00bfff", "#0000ff", "#bf00ff", "#FF0080"],
    "hillshade-illumination-direction": [270, 315, 0, 45],
    "hillshade-illumination-altitude": [30, 30, 30, 30]
}
</code></pre>
</div>
<div class="maps">
  <div class="map-wrap">
    <div style="display:flex;gap:0.5rem;align-items:center;">
      <select id="sel-a">
$(for METHOD in near bilinear cubic cubicspline lanczos average; do
  [[ "$METHOD" == "bilinear" ]] && SEL=" selected" || SEL=""
  echo "        <option value=\"${METHOD}\"${SEL}>${METHOD}</option>"
done)
        <option value="maptiler">maptiler</option>
      </select>
      <select id="res-a">
        <option value="5" selected>5m</option>
        <option value="10">10m</option>
      </select>
    </div>
    <div id="map-a" class="map"></div>
  </div>
  <div class="map-wrap">
    <div style="display:flex;gap:0.5rem;align-items:center;">
      <select id="sel-b">
$(for METHOD in near bilinear cubic cubicspline lanczos average; do
  [[ "$METHOD" == "lanczos" ]] && SEL=" selected" || SEL=""
  echo "        <option value=\"${METHOD}\"${SEL}>${METHOD}</option>"
done)
        <option value="maptiler">maptiler</option>
      </select>
      <select id="res-b">
        <option value="5">5m</option>
        <option value="10" selected>10m</option>
      </select>
    </div>
    <div id="map-b" class="map"></div>
  </div>
</div>

<script>
const CENTER = [-3.643, 57.117];
const ZOOM = 13;

const MAPTILER_KEY = "${MAPTILER_KEY}";

function demSource(method, res) {
  if (method === "maptiler") {
    return {
      type: "raster-dem",
      url: "https://api.maptiler.com/tiles/terrain-rgb-v2/tiles.json?key=" + MAPTILER_KEY,
      tileSize: 512,
      encoding: "mapbox",
    };
  }
  const tileDir = res === "5" ? method + "_tiles" : "res" + res + "_tiles";
  return {
    type: "raster-dem",
    tiles: [location.origin + "/" + tileDir + "/{z}/{x}/{y}.webp"],
    tileSize: 512,
    minzoom: 10,
    maxzoom: parseInt(document.getElementById("dem-maxzoom").value),
    encoding: "mapbox",
  };
}

function getHillshadePaint() {
  return JSON.parse(document.getElementById("hillshade-paint").value);
}

function hillshadeLayer() {
  return { id: "hillshade", type: "hillshade", source: "dem", paint: getHillshadePaint() };
}

function applyPaint() {
  const err = document.getElementById("paint-error");
  let paint;
  try {
    paint = getHillshadePaint();
    err.textContent = "";
  } catch(e) {
    err.textContent = e.message;
    return;
  }
  const terrain = document.getElementById("terrain-enabled").checked;
  const hillshade = document.getElementById("hillshade-enabled").checked;
  for (const map of [mapA, mapB]) {
    if (map.getLayer("hillshade")) {
      map.setLayoutProperty("hillshade", "visibility", hillshade ? "visible" : "none");
      if (hillshade) {
        for (const [key, val] of Object.entries(paint)) {
          map.setPaintProperty("hillshade", key, val);
        }
      }
    }
    const exaggeration = parseFloat(document.getElementById("terrain-exaggeration").value);
    map.setTerrain(terrain ? { source: "dem", exaggeration } : null);
    const basemap = document.getElementById("basemap").value;
    if (map.getLayer("basemap")) { map.removeLayer("basemap"); map.removeSource("basemap"); }
    if (map.getLayer("background")) map.removeLayer("background");
    if (basemap === "blank") {
      map.addLayer({ id: "background", type: "background", paint: { "background-color": "#1a1a1a" } }, "hillshade");
    } else {
      map.addSource("basemap", BASEMAPS[basemap]);
      map.addLayer({ id: "basemap", type: "raster", source: "basemap" }, "hillshade");
    }
  }
}

const BASEMAPS = {
  os: { type: "raster", url: "https://tiles.plantopo.com/tilejson/os_leisure.json" },
  satellite: {
    type: "raster",
    tiles: [
      "https://mt1.google.com/vt/lyrs=s&x={x}&y={y}&z={z}",
      "https://mt2.google.com/vt/lyrs=s&x={x}&y={y}&z={z}",
      "https://mt3.google.com/vt/lyrs=s&x={x}&y={y}&z={z}",
    ],
    tileSize: 256,
    minzoom: 0,
    maxzoom: 21,
    attribution: "Map data &copy; Google",
  },
};

function makeStyle(method, res) {
  const basemap = document.getElementById("basemap").value;
  const sources = { dem: demSource(method, res) };
  const layers = [];
  if (basemap === "blank") {
    layers.push({ id: "background", type: "background", paint: { "background-color": "#1a1a1a" } });
  } else {
    sources.basemap = BASEMAPS[basemap];
    layers.push({ id: "basemap", type: "raster", source: "basemap" });
  }
  layers.push(hillshadeLayer());
  return { version: 8, sources, layers, terrain: { source: "dem", exaggeration: 1 } };
}

const mapA = new maplibregl.Map({
  container: "map-a",
  style: makeStyle(document.getElementById("sel-a").value, document.getElementById("res-a").value),
  center: CENTER, zoom: ZOOM, hash: true,
});

const mapB = new maplibregl.Map({
  container: "map-b",
  style: makeStyle(document.getElementById("sel-b").value, document.getElementById("res-b").value),
  center: CENTER, zoom: ZOOM,
});
mapB.boxZoom.disable();
mapB.scrollZoom.disable();
mapB.dragPan.disable();
mapB.dragRotate.disable();
mapB.keyboard.disable();
mapB.doubleClickZoom.disable();
mapB.touchZoomRotate.disable();

const syncMaps = () => {
  mapB.jumpTo({
    center: mapA.getCenter(),
    zoom: mapA.getZoom(),
    bearing: mapA.getBearing(),
    pitch: mapA.getPitch(),
  });
  mapB.triggerRepaint();
};
mapA.on("moveend", syncMaps);
setTimeout(syncMaps, 500);

function swapDem(map, method, res) {
  if (map.getLayer("hillshade")) map.removeLayer("hillshade");
  if (map.getTerrain()) map.setTerrain(null);
  if (map.getSource("dem")) map.removeSource("dem");
  map.addSource("dem", demSource(method, res));
  map.addLayer(hillshadeLayer());
  applyPaint();
}

function applyDemMaxzoom() {
  for (const [map, sel, res] of [[mapA, "sel-a", "res-a"], [mapB, "sel-b", "res-b"]]) {
    swapDem(map, document.getElementById(sel).value, document.getElementById(res).value);
  }
}

document.getElementById("sel-a").disabled = document.getElementById("res-a").value !== "5";
document.getElementById("sel-b").disabled = document.getElementById("res-b").value !== "5";

document.getElementById("sel-a").addEventListener("change", e => swapDem(mapA, e.target.value, document.getElementById("res-a").value));
document.getElementById("sel-b").addEventListener("change", e => swapDem(mapB, e.target.value, document.getElementById("res-b").value));
document.getElementById("res-a").addEventListener("change", e => {
  document.getElementById("sel-a").disabled = e.target.value !== "5";
  swapDem(mapA, document.getElementById("sel-a").value, e.target.value);
});
document.getElementById("res-b").addEventListener("change", e => {
  document.getElementById("sel-b").disabled = e.target.value !== "5";
  swapDem(mapB, document.getElementById("sel-b").value, e.target.value);
});
</script>
</body>
</html>
HTML

echo "Done: $OUT_DIR/index.html"
