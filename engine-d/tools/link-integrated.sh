#!/usr/bin/env bash
# Host-native or SDK linker; no reference renderer paths or libraries.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
mode=$1; buildOnly=${2:-}
shift 2
tests=("$@")
runtime="$(dirname "$root")/build/full-d-runtime/$mode/lib"
out="$root/build/integrated-$mode"
qjs="$(dirname "$root")/third_party/quickjs"
qobjects="$(dirname "$root")/build/quickjs-$mode"
reference_tests=' js timer grapheme webdom canvas_web quickjs_abi '
[[ "$(cat "$qjs/VERSION")" == 2026-06-04 ]]
if [[ "$mode" == host ]]; then
    cc=${CC:-cc}
    read -r -a fontLibs <<< "$(pkg-config --libs freetype2 zlib)"
    deps=${PB740_CACHE_ROOT:-${XDG_CACHE_HOME:-$HOME/.cache}/dreader}/deps
    jpegHeaders=(-I"$deps/host/include")
    jpegLib="$deps/host/lib/libjpeg.a"
    harfbuzzLib="$deps/host/lib/libharfbuzz.a"
    linkFlags=()
    runner=()
else
    cc=pb740-sdk-cc
    fontLibs=(-L/deps/arm/lib -lfreetype -lz)
    jpegHeaders=(-I/deps/arm/include)
    jpegLib=/deps/arm/lib/libjpeg.a
    harfbuzzLib=/deps/arm/lib/libharfbuzz.a
    linkFlags=(-static-libgcc -Wl,--dynamic-linker=/lib/ld-linux.so.3)
    runner=(qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot")
fi
"$cc" -O2 -std=c11 "${jpegHeaders[@]}" -c "$root/c/jpeg_bridge.c" -o "$out/jpeg_bridge.o"
if [[ " ${tests[*]} " == *" quickjs_abi "* ]]; then
    "$cc" -std=gnu11 -O2 -I"$qjs" -c "$root/tests/quickjs_abi_probe.c" -o "$out/quickjs-abi-probe.o"
fi
for name in "${tests[@]}"; do
    extra=()
    [[ "$reference_tests" != *" $name "* ]] || extra+=("$out/reference.o")
    [[ "$name" != quickjs_abi ]] || extra+=("$out/quickjs-abi-probe.o")
    "$cc" "${linkFlags[@]}" -Wl,--gc-sections "$out/$name.o" "$out/engine.o" "${extra[@]}" \
       "$out/jpeg_bridge.o" "$qobjects/"{quickjs,dtoa,libregexp,libunicode,cutils}.o \
       "$harfbuzzLib" "$jpegLib" "${fontLibs[@]}" -Wl,--start-group "$runtime/libphobos2-ldc.a" "$runtime/libdruntime-ldc.a" -Wl,--end-group -lz -ldl -lm -pthread -lrt -o "$out/$name-test"
done
[[ "$buildOnly" != --build-only ]] || exit 0
regular="$root/resources/fonts/OpenSans-Variable.ttf"
mono="$root/resources/fonts/JetBrainsMono-Regular.ttf"
pack="$root/resources/mermaid/mermaid.pbm"
status=0
testRun() {
    local name=$1 log=$2; shift 2
    [[ " ${tests[*]} " == *" $name "* ]] || return 0
    printf '\n=== %s ===\n' "$log"
    if ! "${runner[@]}" "$out/$name-test" "$@" 2>&1 | tee "$out/$log.log"; then
        status=1; printf 'FAIL %s\n' "$log"
    fi
}
for name in dom_gc html css quickjs_abi js timer webdom; do testRun "$name" "$name"; done
testRun layout layout "$regular" "$mono" "$out/layout.png"
testRun layout_object layout_object "$regular" "$mono" "$out/layout-object.png"
testRun grapheme grapheme "$root/tests/data/grapheme-16.txt"
testRun module_pack module_pack "$pack"
testRun svg svg "$mono" "$out/svg.png"
testRun canvas canvas "$regular" "$mono" "$out/canvas.png"
testRun paint paint "$mono" "$out/paint.png"
testRun canvas_web canvas_web "$regular" "$mono" "$out/canvas-web.png"
libs="$root/resources/render-libs/libraries.pbm"
mkdir -p "$out/charts"
testRun chart chart "$libs" "$regular" "$mono" "$out/charts"
testRun highlight highlight "$libs" "$mono" "$out/highlight.png"
testRun katex katex "$libs" "$root/resources/math-fonts" "$out/katex.png" "$mono"
testRun layout_inline layout_inline "$regular" "$mono" "$out/layout-inline.png"
testRun math_inline math_inline "$libs" "$root/resources/math-fonts" "$out/math-inline.png" "$mono"
testRun image image "$root/tests/fixtures/images" "$regular"
mkdir -p "$out/drawio"
testRun drawio drawio "$root/tests/fixtures/drawio-compressed.xml" "$regular" "$mono" "$out/drawio"
testRun layout_table layout_table "$regular" "$mono" "$out/table.png"
testRun typography typography "$regular" "$mono" "$out/typography.png"
testRun glyph_metrics glyph_metrics "$regular" "$mono" "$out/glyph-metrics.png"
for name in flowchart sequence state elk stadium class er gantt mindmap pie xy; do
    testRun mermaid "mermaid-$name" "$pack" "$mono" "$root/tests/fixtures/mermaid-$name.mmd" "$out/$name.svg" "$out/$name.png"
done
exit "$status"
