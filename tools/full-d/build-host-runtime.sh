#!/usr/bin/env bash
# Rebuild the host static runtime with the same isolated-template policy
# as the ARM experiment, avoiding stray networks from stock Phobos.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
work="$root/build/full-d-runtime"
ldc=$(command -v "${PB740_LDC:-ldc2}")
jobs=${PB740_RUNTIME_JOBS:-2}
sourceDir="$work/ldc-1.43.0-src"
"$root/tools/full-d/build-runtime.sh" --source-only
# As in build-runtime.sh: -threads only where this LDC registers it.
threads=
if "$ldc" --help-hidden 2>/dev/null | grep -- '--threads=' >/dev/null; then threads="-threads=$jobs;"; fi
cmake -S "$sourceDir/runtime" -B "$work/host" -G Ninja \
	-DCMAKE_BUILD_TYPE=Release -DLDC_EXE_FULL="$ldc" -DDMDFE_MINOR_VERSION=113 -DDMDFE_PATCH_VERSION=0 \
	-DBUILD_SHARED_LIBS=OFF -DBUILD_LTO_LIBS=OFF \
	"-DD_EXTRA_FLAGS=$threads-linkonce-templates" -DPHOBOS_SYSTEM_ZLIB=ON -DRT_ARCHIVE_WITH_LDC=OFF
cmake --build "$work/host" --target druntime-ldc phobos2-ldc --parallel "$jobs"
