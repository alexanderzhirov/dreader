#!/usr/bin/env bash
# Host and ARM32 mock callback loops, real firmware loader + SDK ABI checks.
# Test-only DSO, never shipped to the reader; no real hardware required.
set -euo pipefail
mode=${1:-all}
case "$mode" in host|arm|all) ;; *) echo "Usage: $0 host|arm|all" >&2; exit 2 ;; esac
root=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$root"
out="$root/build/ui-platform-test"
mkdir -p "$out"/{mock-dso-host,incomplete-dso-host,optional-dso-host,mock-dso-arm,incomplete-dso-arm,optional-dso-arm}
ldc=${PB740_LDC:-ldc2}
platform=("$root/src/ui/platform/"{abi,events,diff,bitmap,canvas,loader,device}.d)
surface="$root/engine-d/src/pbengine/surface.d"
flags=(-O2 -linkonce-templates -d-version=DReaderPocketBook -I="$root/src" -I="$root/engine-d/src")
mock=(-d-version=DReaderInkViewMock -unittest)
dso="$root/tests/ui-platform/mock_loader_dso.d"

if [[ "$mode" != arm ]]; then
    "$ldc" "${flags[@]}" "${mock[@]}" -of="$out/mock-native-host" \
        "$root/tests/ui-platform/mock_native.d" "${platform[@]}" "$surface" -L-lz
    "$out/mock-native-host" --DRT-testmode=run-main 2>&1 | tee "$out/host.log"
    "$ldc" "${flags[@]}" -of="$out/inkview-load-probe-host" \
        "$root/tests/ui-platform/link_probe.d" "${platform[@]}" "$surface" -L-lz -L-ldl
    "$ldc" -O2 -betterC -shared -relocation-model=pic -I="$root/src" -of="$out/mock-dso-host/libinkview.so" "$dso"
    "$ldc" -O2 -betterC -shared -relocation-model=pic -d-version=IncompleteInkView -I="$root/src" \
        -of="$out/incomplete-dso-host/libinkview.so" "$dso"
    "$ldc" -O2 -betterC -shared -relocation-model=pic -d-version=NoCanvasDiagnostics -I="$root/src" \
        -of="$out/optional-dso-host/libinkview.so" "$dso"
    LD_LIBRARY_PATH="$out/mock-dso-host" "$out/inkview-load-probe-host" 2>&1 | tee -a "$out/host.log"
    LD_LIBRARY_PATH="$out/optional-dso-host" "$out/inkview-load-probe-host" 2>&1 | tee -a "$out/host.log"
    grep -F 'canvas_verified=0 canvas_mismatch_y=-2 canvas_repaired=0' "$out/host.log"
    if LD_LIBRARY_PATH="$out/incomplete-dso-host" "$out/inkview-load-probe-host" 2>"$out/host-missing.log"; then
        echo 'Incomplete host InkView ABI unexpectedly accepted' >&2; exit 1
    fi
    grep -F 'DREADER_INKVIEW_LOAD_ERROR Missing InkView ABI function FullUpdate' "$out/host-missing.log"
fi

if [[ "$mode" != host ]]; then
    "$root/tools/full-d/ensure-runtime.sh" arm
    arm=(-c -singleobj -mtriple=armv7-unknown-linux-gnueabi -mcpu=cortex-a7 -float-abi=softfp)
    "$ldc" "${flags[@]}" "${arm[@]}" -of="$out/native-platform.o" "${platform[@]}"
    "$ldc" "${flags[@]}" "${arm[@]}" -of="$out/link-probe.o" "$root/tests/ui-platform/link_probe.d" "$surface"
    "$ldc" "${flags[@]}" "${arm[@]}" "${mock[@]}" -of="$out/mock-native-arm.o" \
        "$root/tests/ui-platform/mock_native.d" "${platform[@]}" "$surface"
    "$ldc" "${arm[@]}" -O2 -betterC -relocation-model=pic -I="$root/src" -of="$out/mock-dso-arm/dso.o" "$dso"
    "$ldc" "${arm[@]}" -O2 -betterC -relocation-model=pic -d-version=IncompleteInkView -I="$root/src" \
        -of="$out/incomplete-dso-arm/dso.o" "$dso"
    "$ldc" "${arm[@]}" -O2 -betterC -relocation-model=pic -d-version=NoCanvasDiagnostics -I="$root/src" \
        -of="$out/optional-dso-arm/dso.o" "$dso"
    docker run --rm --network none --user "$(id -u):$(id -g)" \
        --mount "type=bind,src=$root,dst=/app" \
        --workdir /app "${PB740_SDK_IMAGE:-dreader-sdk}" bash -e -c '
        s="$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot"
        b=/app/build/ui-platform-test
        r=/app/build/full-d-runtime/arm/lib
        common=(-static-libgcc -Wl,--dynamic-linker=/lib/ld-linux.so.3 -Wl,--gc-sections -Wl,--exclude-libs,ALL)
        libs=(-Wl,--start-group "$r/libphobos2-ldc.a" "$r/libdruntime-ldc.a" -Wl,--end-group -L/deps/arm/lib -lz -ldl -lm -pthread -lrt)
        pb740-sdk-cc -std=gnu11 -Werror=incompatible-pointer-types -I"$s/usr/local/include" \
            -c /app/tests/ui-platform/abi_probe.c -o "$b/abi-probe.o"
        readelf -Ws "$s/usr/local/lib/libinkview.so" >"$b/sdk-symbols.log"
        for name in InkViewMain CloseApp ScreenWidth ScreenHeight GetOrientation SetOrientation SetPanelType GetPanelType PanelHeightFBOffset SetClip SetCanvas GetCanvas DrawBitmap FullUpdate PartialUpdate SetHardTimer ClearTimer OpenKeyboard; do
            grep -Eq "FUNC +GLOBAL +DEFAULT +[0-9]+ +$name$" "$b/sdk-symbols.log"
        done
        pb740-sdk-cc "${common[@]}" "$b/link-probe.o" "$b/native-platform.o" "${libs[@]}" -o "$b/inkview-load-probe"
        pb740-sdk-cc "${common[@]}" "$b/mock-native-arm.o" "${libs[@]}" -o "$b/mock-native-arm"
        for dir in mock-dso-arm incomplete-dso-arm optional-dso-arm; do
            pb740-sdk-cc -shared -Wl,-soname,libinkview.so "$b/$dir/dso.o" -o "$b/$dir/libinkview.so"
        done
        qemu-arm -cpu cortex-a7 -L "$s" "$b/mock-native-arm" --DRT-testmode=run-main
        qemu-arm -cpu cortex-a7 -L "$s" -E "LD_LIBRARY_PATH=$b/mock-dso-arm" "$b/inkview-load-probe"
        qemu-arm -cpu cortex-a7 -L "$s" -E "LD_LIBRARY_PATH=$b/optional-dso-arm" "$b/inkview-load-probe"
        if qemu-arm -cpu cortex-a7 -L "$s" -E "LD_LIBRARY_PATH=$b/incomplete-dso-arm" "$b/inkview-load-probe" 2>"$b/arm-missing.log"; then
            echo "Incomplete ARM InkView ABI unexpectedly accepted" >&2; exit 1
        fi
        grep -F "DREADER_INKVIEW_LOAD_ERROR Missing InkView ABI function FullUpdate" "$b/arm-missing.log"
    ' 2>&1 | tee "$out/arm.log"
    grep -F 'canvas_verified=0 canvas_mismatch_y=-2 canvas_repaired=0' "$out/arm.log"
    readelf -h -l -d -V -A "$out/inkview-load-probe" >"$out/native-elf.log"
    nm -u "$out/inkview-load-probe" >"$out/native-undefined.log"
    python3 - "$out" <<'PY'
import pathlib,re,sys
root=pathlib.Path(sys.argv[1])
elf=(root/'native-elf.log').read_text()
symbols=(root/'native-undefined.log').read_text()
assert re.search(r'Flags:\s+0x5000200\b',elf)
assert 'Requesting program interpreter: /lib/ld-linux.so.3' in elf
assert 'VFPv4' in elf
deps=re.findall(r'Shared library: \[([^\]]+)\]',elf)
assert 'libinkview.so' not in deps
assert not any(re.search(r'quickjs|md4c|druntime|phobos|ssl|crypto|libstdc\+\+|libc\+\+',x,re.I) for x in deps)
assert 'dlopen' in symbols and 'dlsym' in symbols
assert not re.search(r'\b(?:InkViewMain|DrawBitmap)\b',symbols)
assert not re.search(r'\b(?:socket|socketpair|connect|getaddrinfo|getnameinfo|gethostbyname|gethostbyaddr|accept|send|recv|bind|listen|curl_\w+)@',symbols)
glibc=[tuple(map(int,v.split('.'))) for v in re.findall(r'Name: GLIBC_([\d.]+)',elf)]
assert glibc and max(glibc)<=(2,18)
print('INKVIEW_PLATFORM_SDK_ABI_PASS direct_deps='+','.join(deps))
PY
fi
