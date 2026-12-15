#!/usr/bin/env bash
# Run an actual user's Markdown guide through the native foreground and worker.
# The input is copied to an ignored result directory, never committed or edited.
set -euo pipefail
mode=${1:?host|arm}
guide=$(realpath "${2:?guide.md}")
root=$(cd "$(dirname "$0")/../.." && pwd -P)
out=$(realpath -m "${3:-$root/test-results/ui-guide-$mode-$(date +%Y%m%d-%H%M%S)}")
profile=${4:-full}
case "$mode" in host|arm);; *) exit 2;; esac
case "$profile" in full|smoke|warm|wait-all|prerendered);; *) exit 2;; esac
# warm: a cache from an earlier run; prerendered: one from tools/ui/prerender.sh.
if [[ "$profile" == warm || "$profile" == prerendered ]]; then
    seed=$(realpath "${5:?existing cache directory required for $profile profile}")
    [[ -d "$seed" ]] || exit 2
fi
[[ -f "$guide" && ! -e "$out" ]] || { echo "Need a guide file and new results directory" >&2; exit 2; }
ui="$root/build/ui-$mode"
core="$root/build/full-d-media-$mode"
runtime="$root/build/full-d-runtime/$mode/lib"
deps=${PB740_CACHE_ROOT:-${XDG_CACHE_HOME:-$HOME/.cache}/dreader}/deps
mkdir -p "$out"/{app/bin,docs,png}
cp "$guide" "$out/docs/guide.md"
cmp "$guide" "$out/docs/guide.md"
sha256sum "$out/docs/guide.md" > "$out/input.sha256"
if [[ "$profile" == warm || "$profile" == prerendered ]]; then
    mkdir -p "$out/app/.cache"
    shopt -s nullglob
    records=("$seed"/.native-svg-*.cache)
    ((${#records[@]})) || { echo "Empty seed cache" >&2; exit 2; }
    for record in "${records[@]}"; do
        [[ -f "$record" && ! -L "$record" ]] || exit 2
        cp "$record" "$out/app/.cache/"
    done
fi
flags=(-O2 -linkonce-templates -singleobj -c "-I$root/src" "-I$root/engine-d/src" "-I$root/apps/native-reader" "-J$root/engine-d/src" "-J$root/assets/icon")
[[ "$mode" == host ]] || flags+=(-mtriple=armv7-unknown-linux-gnueabi -mcpu=cortex-a7 -float-abi=softfp)
"${PB740_LDC:-ldc2}" "${flags[@]}" "-of=$out/guide.o" "$root/tests/ui_guide_test.d" > "$out/build.log" 2>&1
if [[ "$mode" == host ]]; then
    read -r -a fontlibs <<< "$(pkg-config --libs freetype2 zlib)"
    "${CC:-cc}" -Wl,--gc-sections "$out/guide.o" "$ui/ui-headless.o" \
      "$core/"{session,reader-engine,runtime-entry,cache,jpeg_bridge}.o \
      "$deps/host/lib/libharfbuzz.a" "$deps/host/lib/libjpeg.a" "${fontlibs[@]}" \
      -Wl,--start-group "$runtime/"{libphobos2-ldc,libdruntime-ldc}.a -Wl,--end-group \
      -L"$deps/host/lib" -lz -ldl -lm -pthread -lrt -o "$out/ui-guide-test" >> "$out/build.log" 2>&1
    ln -s "$root/engine-d/resources" "$out/app/resources"
    ln -s "$core/pb740-native-media-worker" "$out/app/bin/pb740-native-media-worker"
    PB740_D_RUNTIME_STATS=1 timeout 1800 "$out/ui-guide-test" \
      "$out/app" "$out/docs/guide.md" "$out/png" "$profile" 2>&1 | tee "$out/guide.log"
else
    cat > "$out/app/bin/pb740-native-media-worker" <<SH
#!/bin/sh
exec qemu-arm -cpu cortex-a7 -L "\$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" /app/build/full-d-media-arm/pb740-native-media-worker "\$@"
SH
    chmod +x "$out/app/bin/pb740-native-media-worker"
    ln -s /app/engine-d/resources "$out/app/resources"
    docker run --rm --network none --user "$(id -u):$(id -g)" \
      -e PB740_D_RUNTIME_STATS=1 \
      --mount "type=bind,src=$root,dst=/app,readonly" \
      \
      --mount "type=bind,src=$out,dst=/results" \
      --workdir /app "${PB740_SDK_IMAGE:-dreader-sdk}" bash -ec '
        set -euo pipefail
        core=/app/build/full-d-media-arm
        runtime=/app/build/full-d-runtime/arm/lib
        pb740-sdk-cc -static-libgcc -Wl,--dynamic-linker=/lib/ld-linux.so.3 -Wl,--gc-sections \
          /results/guide.o /app/build/ui-arm/ui-headless.o \
          "$core/"{session,reader-engine,runtime-entry,cache,jpeg_bridge}.o \
          /deps/arm/lib/libharfbuzz.a /deps/arm/lib/libjpeg.a -L/deps/arm/lib -lfreetype -lz \
          -Wl,--start-group "$runtime/"{libphobos2-ldc,libdruntime-ldc}.a -Wl,--end-group \
          -ldl -lm -pthread -lrt -o /results/ui-guide-test >> /results/build.log 2>&1
        timeout 3600 qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" \
          /results/ui-guide-test /results/app /results/docs/guide.md /results/png "$1"
      ' -- "$profile" 2>&1 | tee "$out/guide.log"
fi
grep -F 'UI_GUIDE_PASS' "$out/guide.log"
printf 'Results: %s\n' "$out"
