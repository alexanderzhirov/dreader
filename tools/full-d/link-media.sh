#!/usr/bin/env bash
# Link full-D applications with the isolated static runtime built for host or ARM. Keep QuickJS and MD4C out of production reader links.
set -euo pipefail
mode=${1:?host|arm}
phase=${2:-all}
[[ "$mode" == host || "$mode" == arm ]] || exit 2
case "$phase" in all|--reader-only|--session-only|--core-only|--markdown-reference-only);; *) exit 2;; esac
root=$(cd "$(dirname "$0")/../.." && pwd -P)
out="$root/build/full-d-media-$mode"
if [[ "$mode" == host ]]; then
	cc=${CC:-cc}
	deps=${PB740_CACHE_ROOT:-${XDG_CACHE_HOME:-$HOME/.cache}/dreader}/deps
	read -r -a fontLibs <<< "$(pkg-config --libs freetype2 zlib)"
	jpegHeaders=(-I"$deps/host/include")
	jpegLib="$deps/host/lib/libjpeg.a"
	harfbuzzLib="$deps/host/lib/libharfbuzz.a"
	runtime="$root/build/full-d-runtime/host/lib"
	link() {
		local output=$1; shift
		"$cc" -Wl,--gc-sections "$@" -Wl,--start-group \
			"$runtime/libphobos2-ldc.a" "$runtime/libdruntime-ldc.a" -Wl,--end-group \
			-lz -ldl -lm -pthread -lrt -o "$output"
	}
else
	cc=pb740-sdk-cc
	fontLibs=(-L/deps/arm/lib -lfreetype -lz)
	jpegHeaders=(-I/deps/arm/include)
	jpegLib=/deps/arm/lib/libjpeg.a
	harfbuzzLib=/deps/arm/lib/libharfbuzz.a
	runtime="$root/build/full-d-runtime/arm/lib"
	link() {
		local output=$1; shift
		"$cc" -static-libgcc -Wl,--dynamic-linker=/lib/ld-linux.so.3 -Wl,--gc-sections \
			"$@" -Wl,--start-group "$runtime/libphobos2-ldc.a" "$runtime/libdruntime-ldc.a" -Wl,--end-group \
			-L/deps/arm/lib -lz -ldl -lm -pthread -lrt -o "$output"
	}
fi
if [[ "$phase" == all || "$phase" == --reader-only ]]; then
	"$cc" -O2 -std=c11 "${jpegHeaders[@]}" -c "$root/engine-d/c/jpeg_bridge.c" -o "$out/jpeg_bridge.o"
fi
if [[ "$phase" == all || "$phase" == --markdown-reference-only ]]; then
	"$cc" -O2 -std=c11 -c "$root/tests/reference/md4c/md4c.c" -o "$out/md4c.o"
fi
common=("$out/"{runtime-entry,cache,jpeg_bridge}.o "$harfbuzzLib" "$jpegLib" "${fontLibs[@]}" -lm -lpthread)
foreground=("$out/reader-engine.o" "${common[@]}")
if [[ "$phase" == all ]]; then
	jsObjects=("$root/build/quickjs-$mode/"{quickjs,dtoa,libregexp,libunicode,cutils}.o)
	link "$out/pb740-native-media-worker" "$out/"{worker,engine}.o "${jsObjects[@]}" "${common[@]}"
	link "$out/script-library-parity" "$out/"{script-library-parity,engine}.o "${jsObjects[@]}" "${common[@]}"
	link "$out/script-quickjs-test" "$out/"{script-quickjs-test,engine}.o "${jsObjects[@]}" "${common[@]}"
	link "$out/pb740-native-media-diagnostic" "$out/diagnostic.o" "${foreground[@]}"
fi
if [[ "$phase" == all || "$phase" == --reader-only || "$phase" == --session-only ]]; then
	link "$out/pb740-native-reader" "$out/"{reader-main,session}.o "${foreground[@]}"
fi
if [[ "$phase" == all || "$phase" == --session-only ]]; then
	for test in session-test session-profile queue-concurrency provider-test images-test; do
		link "$out/$test" "$out/$test.o" "$out/session.o" "${foreground[@]}"
	done
	link "$out/warm-mermaid-test" "$out/warm-mermaid-test.o" "$out/"{cache,runtime-entry}.o -lz -lm
	link "$out/warm-highlight-test" "$out/warm-highlight-test.o" "$out/"{cache,runtime-entry}.o -lz -lm
fi
if [[ "$phase" == all || "$phase" == --core-only || "$phase" == --markdown-reference-only ]]; then
	link "$out/markdown_test" "$out/"{markdown_test,markdown-model,runtime-entry}.o -lm
fi
if [[ "$phase" == all || "$phase" == --markdown-reference-only ]]; then
	for test in markdown_differential_test markdown_benchmark markdown_reference_test; do
		link "$out/$test" "$out/$test.o" "$out/"{markdown-reference,runtime-entry,md4c}.o -lm
	done
fi
if [[ "$phase" == all || "$phase" == --core-only ]]; then
	for test in native_diagrams_test native_media_test warm_diagrams_test; do
		link "$out/$test" "$out/$test.o" "$out/"{cache,runtime-entry}.o -lz -lm
	done
	link "$out/navigation_test" "$out/"{navigation_test,navigation,runtime-entry}.o -lm
fi
