#!/usr/bin/env bash
# Engine module unittests: every engine module with unittest blocks, plus
# the engine modules it imports, built with -unittest into one executable,
# linked like the integration tests and run on host or ARM/QEMU.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
project=$(dirname "$root")
mode=${1:-}
case "$mode" in host|arm) ;; *) echo "Usage: $0 host|arm" >&2; exit 2;; esac
out="$root/build/integrated-$mode"
mkdir -p "$out"
runtime="$project/build/full-d-runtime/$mode/lib"
if [[ ! -f "$runtime/libdruntime-ldc.a" || ! -f "$runtime/libphobos2-ldc.a" ]]; then
    if [[ "$mode" == host ]]; then "$project/tools/full-d/build-host-runtime.sh"
    else "$project/tools/full-d/build-runtime.sh"; fi
fi
mapfile -t units < <(grep -rlE --include='*.d' '^[[:space:]]*unittest\b' "$root/src/pbengine" | sort)
[[ ${#units[@]} -gt 0 ]] || { echo "No engine unittests found" >&2; exit 1; }
flags=(-O1 -unittest -main -linkonce-templates -singleobj -c "-I$root/src" "-J$root/src" -i=pbengine)
[[ "$mode" != arm ]] || flags+=(-mtriple=armv7-unknown-linux-gnueabi -mcpu=cortex-a7 -float-abi=softfp)
"${PB740_LDC:-ldc2}" "${flags[@]}" "-of=$out/units.o" "${units[@]}"
printf 'Engine unittest modules (%d):\n' "${#units[@]}"
printf '  %s\n' "${units[@]#$root/src/}"

# Link and run with the same libraries as tools/link-integrated.sh.
inner='
set -euo pipefail
mode=$1; root=$2; out=$3; runtime=$4
if [[ "$mode" == host ]]; then
    cc=${CC:-cc}
    deps=${PB740_CACHE_ROOT:-${XDG_CACHE_HOME:-$HOME/.cache}/dreader}/deps
    read -r -a fontLibs <<< "$(pkg-config --libs freetype2 zlib)"
    jpegHeaders=(-I"$deps/host/include"); jpegLib="$deps/host/lib/libjpeg.a"
    harfbuzzLib="$deps/host/lib/libharfbuzz.a"; linkFlags=(); runner=()
else
    cc=pb740-sdk-cc
    fontLibs=(-L/deps/arm/lib -lfreetype -lz)
    jpegHeaders=(-I/deps/arm/include); jpegLib=/deps/arm/lib/libjpeg.a
    harfbuzzLib=/deps/arm/lib/libharfbuzz.a
    linkFlags=(-static-libgcc -Wl,--dynamic-linker=/lib/ld-linux.so.3)
    runner=(qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot")
fi
"$cc" -O2 -std=c11 "${jpegHeaders[@]}" -c "$root/c/jpeg_bridge.c" -o "$out/units-jpeg_bridge.o"
"$cc" "${linkFlags[@]}" -Wl,--gc-sections "$out/units.o" "$out/units-jpeg_bridge.o" \
    "$harfbuzzLib" "$jpegLib" "${fontLibs[@]}" -Wl,--start-group "$runtime/libphobos2-ldc.a" \
    "$runtime/libdruntime-ldc.a" -Wl,--end-group -lz -ldl -lm -pthread -lrt -o "$out/units-test"
"${runner[@]}" "$out/units-test"
'
if [[ "$mode" == host ]]; then
    bash -c "$inner" units host "$root" "$out" "$runtime"
else
    docker run --rm --network none --user "$(id -u):$(id -g)" \
        --mount "type=bind,src=$project,dst=/app" \
        --workdir /app/engine-d "${PB740_SDK_IMAGE:-dreader-sdk}" bash -c "$inner" units arm /app/engine-d \
        /app/engine-d/build/integrated-arm /app/build/full-d-runtime/arm/lib
fi
echo "ENGINE_UNITTESTS PASS mode=$mode modules=${#units[@]}"
