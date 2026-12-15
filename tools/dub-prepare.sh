#!/usr/bin/env bash
# Build independent JPEG bridge objects for native DUB linking.
# DUB does not keep the order of "libs", so dub.json passes the bridge
# archive through "lflags": those precede every -l library, and the static
# libjpeg.a after it then resolves the bridge's jpeg_* references.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
mkdir -p "$root/build/dub-objects"
deps=${PB740_CACHE_ROOT:-${XDG_CACHE_HOME:-$HOME/.cache}/dreader}/deps
for f in "$deps/host/include/jpeglib.h" "$deps/host/lib/libjpeg.a" "$deps/host/lib/libharfbuzz.a"; do
  [[ -f "$f" ]] || { echo "Missing $f; build it with: tools/deps.sh build host SOURCE_DIR $deps/host" >&2; exit 1; }
done
"${CC:-cc}" -std=c11 -O2 -fPIC -I"$deps/host/include" -c "$root/engine-d/c/jpeg_bridge.c" -o "$root/build/dub-objects/jpeg_bridge.o"
ar rcs "$root/build/dub-objects/libjpeg_bridge.a" "$root/build/dub-objects/jpeg_bridge.o"
ln -sfn "$deps/host/lib/libjpeg.a" "$root/build/dub-objects/libjpeg.a"
ln -sfn "$deps/host/lib/libharfbuzz.a" "$root/build/dub-objects/libharfbuzz.a"
