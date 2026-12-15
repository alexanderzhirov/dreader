#!/usr/bin/env bash
# Reproduce GC parser scratch and cache-retention tests with Druntime. ARM binaries use the same Cortex-A7 softfp SDK as production.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$root"
mode=${1:-all}
case "$mode" in
	host|arm) modes=("$mode") ;;
	all) modes=(host arm) ;;
	*) echo "Usage: $0 [host|arm|all]" >&2; exit 2 ;;
esac
[[ $# -le 1 ]] || { echo "Usage: $0 [host|arm|all]" >&2; exit 2; }
ldc=${PB740_LDC:-ldc2}
sources=(
	"$root/tools/full-d/containers-test.d"
	"$root/src/reader/markdown/native/pod_storage.d"
	"$root/src/reader/native_diagrams/retained.d"
)

for target in "${modes[@]}"; do
	out="$root/build/full-d-container-tests-$target"
	runtime="$root/build/full-d-runtime/$target/lib"
	mkdir -p "$out"
	for lib in libphobos2-ldc.a libdruntime-ldc.a; do
		[[ -f "$runtime/$lib" ]] || {
			echo "Missing $runtime/$lib; build the matching runtime first." >&2
			exit 1
		}
	done
	flags=(-O2 -unittest -linkonce-templates -singleobj -c "-I$root/src")
	if [[ "$target" == arm ]]; then
		flags+=(-mtriple=armv7-unknown-linux-gnueabi -mcpu=cortex-a7 -float-abi=softfp)
		cc="$root/tools/full-d/sdk-cc.sh"
		linkFlags=(-static-libgcc -Wl,--dynamic-linker=/lib/ld-linux.so.3)
		zlib=(/deps/arm/lib/libz.a)
		pointerBytes=4
	else
		cc=${CC:-cc}
		linkFlags=()
		zlib=(-lz)
		pointerBytes=$(getconf LONG_BIT)
		pointerBytes=$((pointerBytes / 8))
	fi
	for variant in full; do
		dflags=("${flags[@]}")
		libs=()
		args=()
        libs=(-Wl,--start-group "$runtime/libphobos2-ldc.a" "$runtime/libdruntime-ldc.a" -Wl,--end-group
            "${zlib[@]}" -ldl -lm -pthread -lrt)
        args=(--DRT-testmode=run-main)
        scratch=2
        gcTest=1
		name="containers-$variant"
		"$ldc" "${dflags[@]}" "-of=$out/$name.o" "${sources[@]}"
		"$cc" "${linkFlags[@]}" -Wl,--gc-sections "$out/$name.o" "${libs[@]}" -o "$out/$name"
		readelf -h -l -d -V -A "$out/$name" > "$out/$name.elf"
		nm -u "$out/$name" > "$out/$name.undefined"
		nm --defined-only "$out/$name" > "$out/$name.defined"
		if [[ "$target" == arm ]]; then
			docker run --rm --network none --user "$(id -u):$(id -g)" \
				--mount "type=bind,src=$out,dst=/tests,readonly" \
				"${PB740_SDK_IMAGE:-dreader-sdk}" bash -c \
				'exec qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" "$@"' \
				-- "/tests/$name" "${args[@]}" | tee "$out/$name.log"
		else
			"$out/$name" "${args[@]}" | tee "$out/$name.log"
		fi
		grep -Fxq "D_CONTAINER_TEST status=PASS mode=$variant pointer_bytes=$pointerBytes scratch=$scratch retention=1 gc=$gcTest stress=1" "$out/$name.log"
	done
	python3 - "$out" "$target" <<'PY'
import json
from pathlib import Path
import re
import sys

directory = Path(sys.argv[1])
target = sys.argv[2]
rows = {}
for variant in ("full",):
    name = f"containers-{variant}"
    elf = (directory / f"{name}.elf").read_text()
    undef = (directory / f"{name}.undefined").read_text()
    defined = (directory / f"{name}.defined").read_text()
    needed = re.findall(r"Shared library: \[([^\]]+)\]", elf)
    versions = sorted(set(re.findall(r"Name: GLIBC_([\d.]+)", elf)),
                      key=lambda x: tuple(map(int, x.split("."))))
    assert versions, (name, "missing GLIBC version audit")
    assert not any(re.search(r"druntime|phobos|libstdc\+\+|libc\+\+", item, re.I)
                   for item in needed), (name, needed)
    assert bool(re.search(r"\b_d_run_main\b", defined)) == (variant == "full"), name
    assert not re.search(r"\b(?:_d_|_D[0-9])\w+", undef), name
    network = re.findall(r"\b(?:socket|socketpair|connect|getaddrinfo|getnameinfo|gethostbyname|gethostbyaddr|accept|accept4|send|sendto|sendmsg|recv|recvfrom|recvmsg|bind|listen|curl_\w+)@", undef)
    assert not network, (name, network)
    if target == "arm":
        assert re.search(r"Flags:\s+0x5000200\b", elf) and "VFPv4" in elf, name
        assert "Requesting program interpreter: /lib/ld-linux.so.3" in elf, name
        assert tuple(map(int, versions[-1].split("."))) <= (2, 18), (name, versions)
    rows[variant] = {"dependencies": needed, "max_glibc": versions[-1],
                     "network_symbols": network, "bytes": (directory / name).stat().st_size}
(directory / "abi.json").write_text(json.dumps({"passed": True, "target": target, "executables": rows}, indent=2) + "\n")
print(f"Container tests + ELF ABI audit {target}: PASS ({directory})")
PY
done
