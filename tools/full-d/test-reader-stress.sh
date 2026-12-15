#!/usr/bin/env bash
# Actual large-document/worker/GC/cache stress, built as a JS-free foreground
# against the canonical full-D reader objects. No hardware access or network.
set -euo pipefail
mode=${1:-}
case "$mode" in host|arm) ;; *) echo "Usage: $0 host|arm NEW_RESULT_DIR [full|smoke] [--require-reuse]" >&2; exit 2;; esac
[[ $# -ge 2 && $# -le 4 ]] || exit 2
root=$(cd "$(dirname "$0")/../.." && pwd -P)
out=$(realpath -m -- "$2")
[[ ! -e "$out" ]] || { echo "Refusing to overwrite: $out" >&2; exit 2; }
profile=${3:-}
if [[ -z "$profile" ]]; then
    if [[ "$mode" == host ]]; then profile=full; else profile=smoke; fi
fi
[[ "$profile" == full || "$profile" == smoke ]] || exit 2
reuse=()
if [[ $# == 4 ]]; then [[ "$4" == --require-reuse ]] || exit 2; reuse+=("$4"); fi
bins="$root/build/full-d-media-$mode"
runtime="$root/build/full-d-runtime/$mode/lib"
deps=${PB740_CACHE_ROOT:-${XDG_CACHE_HOME:-$HOME/.cache}/dreader}/deps
for name in session reader-engine runtime-entry cache jpeg_bridge; do
    [[ -s "$bins/$name.o" ]] || { echo "Build full-D reader first: missing $bins/$name.o" >&2; exit 2; }
done
[[ -x "$bins/pb740-native-media-worker" && -s "$runtime/libdruntime-ldc.a" && -s "$runtime/libphobos2-ldc.a" ]] || exit 2
mkdir -p "$out"
src="$root/apps/native-media-diagnostic/tests"
flags=(-O2 -linkonce-templates -singleobj -c "-I$root/src" "-I$root/engine-d/src" "-I$root/apps/native-reader" "-I$src")
[[ "$mode" != arm ]] || flags+=(-mtriple=armv7-unknown-linux-gnueabi -mcpu=cortex-a7 -float-abi=softfp)
"${PB740_LDC:-ldc2}" "${flags[@]}" "-of=$out/stress.o" "$src/"native_reader_stress{,_fixture,_probe}.d >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }

if [[ "$mode" == host ]]; then
    read -r -a fontLibs <<<"$(pkg-config --libs freetype2 zlib)"
    "${CC:-cc}" -Wl,--gc-sections "$out/stress.o" "$bins/"{session,reader-engine,runtime-entry,cache,jpeg_bridge}.o \
        "$deps/host/lib/libharfbuzz.a" "$deps/host/lib/libjpeg.a" "${fontLibs[@]}" \
        -Wl,--start-group "$runtime/"{libphobos2-ldc,libdruntime-ldc}.a -Wl,--end-group \
        -lz -ldl -lm -pthread -lrt -o "$out/native-reader-stress" >>"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
else
    docker run --rm --network none --user "$(id -u):$(id -g)" \
        --mount "type=bind,src=$root,dst=/app,readonly" \
        \
        --mount "type=bind,src=$out,dst=/results" --workdir /app "${PB740_SDK_IMAGE:-dreader-sdk}" bash -c '
        set -euo pipefail
        bins=/app/build/full-d-media-arm$1
        runtime=/app/build/full-d-runtime/arm/lib
        pb740-sdk-cc -static-libgcc -Wl,--dynamic-linker=/lib/ld-linux.so.3 -Wl,--gc-sections \
            /results/stress.o "$bins/"{session,reader-engine,runtime-entry,cache,jpeg_bridge}.o \
            /deps/arm/lib/libharfbuzz.a /deps/arm/lib/libjpeg.a -L/deps/arm/lib -lfreetype -lz \
            -Wl,--start-group "$runtime/"{libphobos2-ldc,libdruntime-ldc}.a -Wl,--end-group \
            -L/deps/arm/lib -lz -ldl -lm -pthread -lrt -o /results/native-reader-stress
    ' -- "" >>"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
fi
readelf -h -l -A "$out/native-reader-stress" >"$out/elf.log"
nm --defined-only "$out/native-reader-stress" >"$out/symbols.log"
if grep -Eq '_D8pbengine6script|_D8pbengine8jsbridge|\b(JS_NewRuntime|JS_Eval|JS_NewContext)\b' "$out/symbols.log"; then
    echo 'JS runtime linked into foreground stress executable' >&2; exit 1
fi
grep -Eq '\b_d_run_main\b' "$out/symbols.log"
if [[ "$mode" == arm ]]; then
    grep -Fq '/lib/ld-linux.so.3' "$out/elf.log"
    grep -Fq VFPv4 "$out/elf.log"
fi
res="$root/engine-d/resources"
sha256sum "$out/native-reader-stress" "$bins/pb740-native-media-worker" "$bins/"{session,reader-engine,cache}.o \
    "$res/mermaid/mermaid.pbm" "$res/render-libs/libraries.pbm" \
    "$root/tests/fixtures/media-assets/"local.{png,jpg,svg} >"$out/inputs.sha256"
export PB740_D_RUNTIME_STATS=1
unset PB740_JS_PROFILE PB740_JS_LIFECYCLE PB740_JS_PROFILE_COLLECT
# A full ARM pass is supported but intentionally opt-in: it renders all 51
# independent media records. Default ARM smoke still reads all 87 sections.
limit=1800
[[ "$profile" != full || "$mode" != arm ]] || limit=3600
if [[ "$mode" == host ]]; then
    if ! timeout "$limit" "$out/native-reader-stress" \
        "$res/fonts/OpenSans-Variable.ttf" "$res/fonts/JetBrainsMono-Regular.ttf" \
        "$res/mermaid/mermaid.pbm" "$res/render-libs/libraries.pbm" "$res/math-fonts" \
        "$bins/pb740-native-media-worker" "$root/tests/fixtures/media-assets" "$out/session" "$profile" "${reuse[@]}" \
        >"$out/stress.log" 2>&1; then tail -80 "$out/stress.log"; exit 1; fi
else
    cat >"$out/worker.sh" <<SH
#!/bin/sh
exec /usr/bin/qemu-arm -cpu cortex-a7 -L "\$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" /app/build/full-d-media-arm/pb740-native-media-worker "\$@"
SH
    chmod +x "$out/worker.sh"
    if ! docker run --rm --network none --user "$(id -u):$(id -g)" -e PB740_D_RUNTIME_STATS=1 \
        --mount "type=bind,src=$root,dst=/app,readonly" --mount "type=bind,src=$out,dst=/results" \
        --workdir /results "${PB740_SDK_IMAGE:-dreader-sdk}" bash -c '
        set -euo pipefail
        limit=$1; shift
        res=/app/engine-d/resources
        timeout "$limit" qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" \
            /results/native-reader-stress "$res/fonts/OpenSans-Variable.ttf" "$res/fonts/JetBrainsMono-Regular.ttf" \
            "$res/mermaid/mermaid.pbm" "$res/render-libs/libraries.pbm" "$res/math-fonts" \
            /results/worker.sh /app/tests/fixtures/media-assets /results/session "$@"
    ' -- "$limit" "$profile" "${reuse[@]}" >"$out/stress.log" 2>&1; then tail -80 "$out/stress.log"; exit 1; fi
fi
grep -Fq 'READER_STRESS_RESULT status=PASS' "$out/stress.log"
grep -E '^READER_STRESS_(COLD|KIND|WARM|EVICTION|CANCEL|TIMING|CACHE|MEMORY|RESULT)' "$out/stress.log"
sha256sum "$out/session/long-reader.dat" "$out/session/assets/"* >"$out/document.sha256"
printf 'Results: %s\n' "$out"
