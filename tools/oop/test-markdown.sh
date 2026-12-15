#!/usr/bin/env bash
# Test GC document ownership and independent simultaneous parses on host/QEMU.
set -euo pipefail
mode=${1:-}
case "$mode" in host|arm) ;; *) echo "Usage: $0 host|arm" >&2; exit 2;; esac
root=$(cd "$(dirname "$0")/../.." && pwd -P)
out="$root/build/oo-markdown-$mode"
mkdir -p "$out"
runtime="$root/build/full-d-runtime/$mode/lib"
[[ -f "$runtime/libphobos2-ldc.a" ]] || { echo "Build the full runtimes first" >&2; exit 1; }
flags=(-O2 -linkonce-templates -singleobj -c -unittest "-I$root/src")
[[ "$mode" != arm ]] || flags+=(-mtriple=armv7-unknown-linux-gnueabi -mcpu=cortex-a7 -float-abi=softfp)
mapfile -d '' modules < <(find "$root/src/reader/markdown" -type f -name '*.d' -print0 | sort -z)
"${PB740_LDC:-ldc2}" "${flags[@]}" "-of=$out/gc-test.o" "$root/tests/markdown_gc_test.d" "${modules[@]}"
if [[ "$mode" == host ]]; then
    cc=${CC:-cc}
    "$cc" -Wl,--gc-sections "$out/gc-test.o" -Wl,--start-group "$runtime/libphobos2-ldc.a" "$runtime/libdruntime-ldc.a" -Wl,--end-group -ldl -lm -pthread -lrt -lz -o "$out/gc-test"
    "$out/gc-test" --DRT-testmode=run-main | tee "$out/gc-test.log"
else
    docker run --rm --network none --user "$(id -u):$(id -g)" --mount "type=bind,src=$root,dst=/app" --workdir /app "${PB740_SDK_IMAGE:-dreader-sdk}" bash -c '
        set -euo pipefail
        out=/app/build/oo-markdown-arm; runtime=/app/build/full-d-runtime/arm/lib
        pb740-sdk-cc -Wl,--gc-sections -static-libgcc -Wl,--dynamic-linker=/lib/ld-linux.so.3 "$out/gc-test.o" -Wl,--start-group "$runtime/libphobos2-ldc.a" "$runtime/libdruntime-ldc.a" -Wl,--end-group -L/deps/arm/lib -ldl -lm -pthread -lrt -lz -o "$out/gc-test"
        qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" "$out/gc-test" --DRT-testmode=run-main | tee "$out/gc-test.log"
    '
fi
