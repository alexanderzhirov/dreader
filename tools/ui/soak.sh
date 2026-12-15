#!/usr/bin/env bash
# Independent, read-only link against existing host/ARM UI build objects.
# Run a bounded real-controller workload with isolated documents/state/cache.
set -euo pipefail
mode=${1:-}
root=$(cd "$(dirname "$0")/../.." && pwd -P)
case "$mode" in host|arm) ;; *) echo "Usage: $0 host|arm NEW-RESULT-DIR GUIDE.md [rounds] [cycle|sustained|thread-probe]" >&2; exit 2;; esac
out=$(realpath -m "${2:?result directory}")
guide=$(realpath "${3:?a guide of at least 19 sections and 160 KB}")
rounds=${4:-8}
profile=${5:-cycle}
case "$profile" in cycle|sustained|thread-probe) ;; *) exit 2;; esac
[[ "$rounds" =~ ^[0-9]+$ && "$rounds" -ge 2 && "$rounds" -le 50 ]]
[[ -f "$guide" && ! -e "$out" ]] || { echo 'Guide missing or output already exists' >&2; exit 2; }
ui="$root/build/ui-$mode"
core="$root/build/full-d-media-$mode"
runtime="$root/build/full-d-runtime/$mode/lib"
deps=${PB740_CACHE_ROOT:-${XDG_CACHE_HOME:-$HOME/.cache}/dreader}/deps
# Optional recorded object directory allows a baseline replay after a
# later build; type-compatible sources must still be checked out.
snapshot=${PB740_SOAK_OBJECTS:-}
if [[ -n "$snapshot" ]]; then
    ui=$(realpath "$snapshot");core=$ui
fi
for obj in "$ui/ui-headless.o" "$core/"{session,reader-engine,runtime-entry,cache,jpeg_bridge}.o "$core/pb740-native-media-worker"; do
    [[ -f "$obj" ]] || { echo "Build the matching UI and media worker first: $obj" >&2; exit 2; }
done
mkdir -p "$out"/{objects,app/bin,docs}
# Preserve exact linker inputs and worker used by this result. Concurrent
# development builds may replace the canonical artifacts later.
cp "$ui/ui-headless.o" "$core/"{session,reader-engine,runtime-entry,cache,jpeg_bridge}.o "$core/pb740-native-media-worker" "$out/objects/"
cp "$guide" "$out/docs/guide.md"
cp "$root/tests/fixtures/ui/ui-demo.md" "$out/docs/soak-media.md"
printf '# Small book\n\nPlain text. No graphics or deferred work.\n' > "$out/docs/soak-small.md"
(cd "$out"; sha256sum objects/* docs/*) > "$out/inputs.sha256"
flags=(-O2 -singleobj -linkonce-templates -c "-I$root/src" "-I$root/engine-d/src" "-I$root/apps/native-reader" "-J$root/engine-d/src" "-J$root/assets/icon")
[[ "$mode" != arm ]] || flags+=(-mtriple=armv7-unknown-linux-gnueabi -mcpu=cortex-a7 -float-abi=softfp)
"${PB740_LDC:-ldc2}" "${flags[@]}" "-of=$out/objects/test.o" "$root/tests/ui_soak_test.d"
if [[ "$mode" == host ]]; then
    read -r -a fontlibs <<< "$(pkg-config --libs freetype2 zlib)"
    "${CC:-cc}" -Wl,--gc-sections "$out/objects/"{test,ui-headless,session,reader-engine,runtime-entry,cache,jpeg_bridge}.o \
        "$deps/host/lib/libharfbuzz.a" "$deps/host/lib/libjpeg.a" "${fontlibs[@]}" \
        -Wl,--start-group "$runtime/libphobos2-ldc.a" "$runtime/libdruntime-ldc.a" -Wl,--end-group \
        -L"$deps/host/lib" -lz -ldl -lm -pthread -lrt -o "$out/ui-soak-test"
    ln -s "$root/engine-d/resources" "$out/app/resources"
    ln -s "$out/objects/pb740-native-media-worker" "$out/app/bin/pb740-native-media-worker"
    PB740_D_RUNTIME_STATS=1 "$out/ui-soak-test" "$out/app" "$out/docs" "$rounds" "$profile" > "$out/soak.log" 2>&1
else
    ln -s /app/engine-d/resources "$out/app/resources"
    cat > "$out/app/bin/pb740-native-media-worker" <<'SH'
#!/bin/sh
exec qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" /results/objects/pb740-native-media-worker "$@"
SH
    chmod +x "$out/app/bin/pb740-native-media-worker"
    docker run --rm --network none --user "$(id -u):$(id -g)" -e PB740_D_RUNTIME_STATS=1 \
        --mount "type=bind,src=$root,dst=/app,readonly" --mount "type=bind,src=$out,dst=/results" \
        --workdir /results "${PB740_SDK_IMAGE:-dreader-sdk}" bash -ec '
        pb740-sdk-cc -static-libgcc -Wl,--dynamic-linker=/lib/ld-linux.so.3 -Wl,--gc-sections \
            /results/objects/{test,ui-headless,session,reader-engine,runtime-entry,cache,jpeg_bridge}.o \
            /deps/arm/lib/libharfbuzz.a /deps/arm/lib/libjpeg.a -L/deps/arm/lib -lfreetype -lz \
            -Wl,--start-group /app/build/full-d-runtime/arm/lib/libphobos2-ldc.a \
            /app/build/full-d-runtime/arm/lib/libdruntime-ldc.a -Wl,--end-group -lz -ldl -lm -pthread -lrt \
            -o /results/ui-soak-test
        qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" \
            /results/ui-soak-test /results/app /results/docs "$1" "$2"
        ' bash "$rounds" "$profile" > "$out/soak.log" 2>&1
fi
grep '^SOAK_' "$out/soak.log" | tee "$out/summary.log"
grep -q '^SOAK_RESULT status=PASS ' "$out/summary.log"
printf 'Results: %s\n' "$out"
