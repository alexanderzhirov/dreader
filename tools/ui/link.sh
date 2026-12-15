#!/usr/bin/env bash
# Native foreground and headless regression use the same session objects.
set -euo pipefail
mode=${1:?host|arm}
root=$(cd "$(dirname "$0")/../.." && pwd -P)
out="$root/build/ui-$mode"
core="$root/build/full-d-media-$mode"
runtime="$root/build/full-d-runtime/$mode/lib"
if [[ "$mode" == host ]]; then
    cc=${CC:-cc}
    deps=${PB740_CACHE_ROOT:-${XDG_CACHE_HOME:-$HOME/.cache}/dreader}/deps/host/lib
    read -r -a fontlibs <<< "$(pkg-config --libs freetype2 zlib)"
    linkflags=()
else
    cc=pb740-sdk-cc
    deps=/deps/arm/lib
    fontlibs=(-L"$deps" -lfreetype -lz)
    linkflags=(-static-libgcc -Wl,--dynamic-linker=/lib/ld-linux.so.3)
fi
common=("$core/"{session,reader-engine,runtime-entry,cache,jpeg_bridge}.o
    "$deps/libharfbuzz.a" "$deps/libjpeg.a" "${fontlibs[@]}")
link(){
    local name=$1;shift
    "$cc" "${linkflags[@]}" -Wl,--gc-sections "$@" "${common[@]}" \
        -Wl,--start-group "$runtime/libphobos2-ldc.a" "$runtime/libdruntime-ldc.a" -Wl,--end-group \
        -L"$deps" -lz -ldl -lm -pthread -lrt -o "$out/$name"
}
link ui-app-test "$out/ui-test.o" "$out/ui-headless.o"
for test in ui_storage_test ui_cache_policy_test ui_exit_views_test ui_progress_test ui_links_test ui_media_scaler_test; do
    link "$test" "$out/$test.o" "$out/ui-headless.o"
done
if [[ "$mode" == arm ]]; then
    link pb740-dreader "$out/ui-native.o" "$out/ui-entry.o" -Wl,--exclude-libs,ALL
else
    link pb740-dreader "$out/ui-headless.o" "$out/ui-entry.o"
fi
