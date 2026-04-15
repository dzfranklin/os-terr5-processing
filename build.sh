#!/usr/bin/env bash
set -euox pipefail
rclone copy -P b2:os-terr5 ./input
./prepare_mosaic.sh
./build_raster_tiles.sh
./set_metadata.sh
echo "All done!"
