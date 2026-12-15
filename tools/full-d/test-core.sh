#!/usr/bin/env bash
# Focused production cache/process lifecycle, model and navigation tests.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
mode=${1:-}
case "$mode" in host|arm) ;; *) echo "Usage: $0 host|arm [--cache|--model-nav [guide.md]]" >&2; exit 2;; esac
phase=${2:-all}
case "$phase" in all|--cache|--model-nav);; *) exit 2;; esac
guide=${3:-}
[[ -z "$guide" || "$phase" == --model-nav ]] || exit 2
[[ $# -le 3 ]] || exit 2
if [[ -n "$guide" ]]; then guide=$(realpath "$guide"); [[ -f "$guide" ]]; fi
out="$root/build/full-d-media-$mode"
names=()
if [[ "$phase" != --model-nav ]]; then names+=(native_diagrams_test native_media_test warm_diagrams_test); fi
if [[ "$phase" == --model-nav ]]; then names+=(markdown_test); fi
if [[ "$phase" != --cache ]]; then names+=(navigation_test); fi
for name in "${names[@]}"; do
	[[ -x "$out/$name" ]] || { echo "Run tools/build-native-media.sh $mode first" >&2; exit 1; }
done
if [[ "$mode" == host ]]; then
	for name in "${names[@]}"; do
		args=()
		[[ "$name" != markdown_test || -z "$guide" ]] || args+=("$guide")
		"$out/$name" "${args[@]}" | tee "$out/$name.log"
	done
else
	mounts=()
	[[ -z "$guide" ]] || mounts+=(--mount "type=bind,src=$guide,dst=/guide.md,readonly")
	docker run --rm --network none --user "$(id -u):$(id -g)" \
		--mount "type=bind,src=$root,dst=/app" "${mounts[@]}" --workdir /app "${PB740_SDK_IMAGE:-dreader-sdk}" bash -c '
		set -euo pipefail
		out=/app/build/full-d-media-arm
		for name in "$@"; do
			if [[ "$name" == native_diagrams_test || "$name" == native_media_test || "$name" == warm_diagrams_test ]]; then
				printf "#!/bin/sh
exec /usr/bin/qemu-arm -cpu cortex-a7 -L \"\$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot\" %s/%s \"\$@\"
" "$out" "$name" > "$out/$name-worker.sh"
				chmod +x "$out/$name-worker.sh"
			fi
		done
		export PB740_TEST_WORKER="$out/native_diagrams_test-worker.sh" PB740_TEST_MEDIA_WORKER="$out/native_media_test-worker.sh" PB740_TEST_WARM_WORKER="$out/warm_diagrams_test-worker.sh"
		for name in "$@"; do
			args=()
			[[ "$name" != markdown_test || ! -f /guide.md ]] || args+=(/guide.md)
			qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" "$out/$name" "${args[@]}" | tee "$out/$name.log"
		done
	' bash "${names[@]}"
fi
echo "Full-D $mode $phase core tests PASS"
