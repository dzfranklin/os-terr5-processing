#!/usr/bin/env bash
set -euo pipefail
sqlite3 "file:out/edu.os-terrain-5-rgb.mbtiles?mode=rw" "
  DELETE FROM metadata;
  INSERT INTO metadata (name, value) VALUES
    ('name', 'OS Terrain 5'),
    ('type', 'overlay'),
    ('format', 'webp'),
    ('encoding', 'mapbox'),
    ('minzoom', '6'),
    ('maxzoom', '14'),
    ('attribution', '© Crown copyright and database rights 2026 Ordnance Survey (AC0000851941). <a href=\"https://digimap.edina.ac.uk/help/copyright-and-licensing/ngd_eula/\" target=\"_blank\">For educational use only</a>.'),
    ('bounds', '-9.249410,49.859610,2.781412,60.907668'),
    ('center', '-3.233999,55.383639');"
