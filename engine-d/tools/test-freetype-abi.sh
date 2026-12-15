#!/usr/bin/env bash
# Independent header oracle and live read-only FreeType data; test-only C.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
project=$(dirname "$root")
mode=${1:-}
case "$mode" in host|arm) ;; *) echo "Usage: $0 host|arm" >&2; exit 2;; esac
out="$root/build/freetype-abi-$mode"
mkdir -p "$out"
runtime="$project/build/full-d-runtime/$mode/lib"
if [[ ! -f "$runtime/libdruntime-ldc.a" || ! -f "$runtime/libphobos2-ldc.a" ]]; then
    if [[ "$mode" == host ]]; then "$project/tools/full-d/build-host-runtime.sh"
    else "$project/tools/full-d/build-runtime.sh"; fi
fi
ldc=${PB740_LDC:-ldc2}
flags=(-O2 -linkonce-templates -singleobj -c "-I$root/src")
[[ "$mode" != arm ]] || flags+=(-mtriple=armv7-unknown-linux-gnueabi -mcpu=cortex-a7 -float-abi=softfp)
src="$root/src/pbengine"
"$ldc" "${flags[@]}" "-of=$out/test.o" "$src/"{font,surface}.d \
    "$src/typography/"{metrics,bitmaps,freetype_c,freetype_views}.d "$root/tests/freetype_abi_test.d"
if [[ "$mode" == host ]]; then
    cc=${CC:-cc}
    "$cc" -std=c11 -O2 $(pkg-config --cflags freetype2) -c "$root/tests/freetype_abi_probe.c" -o "$out/probe.o"
    "$cc" "$out/"{test,probe}.o $(pkg-config --libs freetype2 zlib) -Wl,--start-group "$runtime/libphobos2-ldc.a" "$runtime/libdruntime-ldc.a" -Wl,--end-group -lz -lm -ldl -pthread -lrt -o "$out/freetype-abi-test"
    "$out/freetype-abi-test" "$root/resources/fonts/"{OpenSans-Variable,JetBrainsMono-Regular}.ttf | tee "$out/test.log"
else
    docker run --rm --network none --user "$(id -u):$(id -g)" \
      --mount "type=bind,src=$project,dst=/app" \
      --workdir /app/engine-d "${PB740_SDK_IMAGE:-dreader-sdk}" bash -c '
        set -euo pipefail
        out=/app/engine-d/build/freetype-abi-arm; runtime=/app/build/full-d-runtime/arm/lib
        pb740-sdk-cc -std=c11 -O2 -I/deps/arm/include/freetype2 -I/deps/arm/include -c /app/engine-d/tests/freetype_abi_probe.c -o "$out/probe.o"
        pb740-sdk-cc -static-libgcc -Wl,--dynamic-linker=/lib/ld-linux.so.3 "$out/"{test,probe}.o -L/deps/arm/lib -lfreetype -Wl,--start-group "$runtime/libphobos2-ldc.a" "$runtime/libdruntime-ldc.a" -Wl,--end-group -lz -lm -ldl -pthread -lrt -o "$out/freetype-abi-test"
        qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" "$out/freetype-abi-test" /app/engine-d/resources/fonts/{OpenSans-Variable,JetBrainsMono-Regular}.ttf | tee "$out/test.log"
      '
fi
