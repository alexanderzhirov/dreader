#!/usr/bin/env bash
# Common test execution on host or inside the SDK/QEMU container.
set -euo pipefail
mode=$1; out=$2
root=$(cd "$(dirname "$0")/../.." && pwd -P)
bins="$root/build/full-d-media-$mode"
res="$root/engine-d/resources"
export PB740_D_RUNTIME_STATS=1
run=()
worker="$bins/pb740-native-media-worker"
guide=${3:-}; corpus=${4:-}; phase=${5:-all}
if [[ "$mode" == arm ]]; then
    run=(qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot")
    worker="$out/worker.sh"
    [[ ! -f /guide.md ]] || guide=/guide.md
    [[ ! -d /corpus ]] || corpus=/corpus
fi
files=("$root/tests/fixtures/reader-demo.md" "$root/tests/fixtures/native-media-demo.md")
guideArgs=()
if [[ -n "$guide" ]]; then files+=("$guide"); guideArgs+=("$guide"); fi
if [[ -n "$corpus" ]]; then files+=("$corpus"/example-*.md); fi

if [[ "$phase" != --session-only ]]; then
	"${run[@]}" "$bins/markdown_differential_test" "${files[@]}" >"$out/differential.log" 2>&1
	"${run[@]}" "$bins/markdown_test" "${guideArgs[@]}" >"$out/model.log" 2>&1
	"${run[@]}" "$bins/markdown_reference_test" >"$out/references.log" 2>&1
	grep -E 'DIFFERENTIAL_RESULT' "$out/differential.log"
	cat "$out/model.log" "$out/references.log"
	if [[ -n "$guide" ]]; then
		"${run[@]}" "$bins/markdown_benchmark" native "$guide" >"$out/bench.log" 2>&1
	fi
fi
if [[ "$phase" != --markdown-only ]]; then
	"${run[@]}" "$bins/session-test" "$res/fonts/OpenSans-Variable.ttf" "$res/fonts/JetBrainsMono-Regular.ttf" \
		"$out/session.png" "$worker" "$res/mermaid/mermaid.pbm" "$worker" "$res/render-libs/libraries.pbm" "$res/math-fonts" \
		>"$out/session.log" 2>&1
	# Preserve the historical standalone session test log path as well.
	[[ "$phase" != --session-only ]] || cp "$out/session.log" "$out/test.log"
	grep -E '^PASS|^RESULT|^SESSION_RESULT' "$out/session.log" || true
	"${run[@]}" "$bins/queue-concurrency" "$res/fonts/OpenSans-Variable.ttf" "$res/fonts/JetBrainsMono-Regular.ttf" \
		"$res/mermaid/mermaid.pbm" "$res/render-libs/libraries.pbm" "$res/math-fonts" "$worker" "$worker" \
		"$out/queue-tests" >"$out/queue-concurrency.log" 2>&1
	grep -E '^QUEUE_(CONCURRENT|CANCEL|FAILURE_SUPPRESSION)' "$out/queue-concurrency.log"
	"${run[@]}" "$bins/provider-test" "$res/fonts/OpenSans-Variable.ttf" "$res/fonts/JetBrainsMono-Regular.ttf" \
		>"$out/provider.log" 2>&1
	"${run[@]}" "$bins/images-test" "$root/engine-d/tests/fixtures/images" "$res/fonts/OpenSans-Variable.ttf" \
		"$res/fonts/JetBrainsMono-Regular.ttf" >"$out/images.log" 2>&1
	grep -E '^NATIVE_MEDIA_PROVIDER_TEST PASS' "$out/provider.log"
	grep -E '^LOCAL_IMAGES_TEST PASS' "$out/images.log"


	if [[ -n "$guide" ]]; then
		mkdir "$out/profile-cache"
		"${run[@]}" "$bins/session-profile" "$guide" "$res/fonts/OpenSans-Variable.ttf" "$res/fonts/JetBrainsMono-Regular.ttf" \
			"$out/profile-cache" >"$out/profile.log" 2>&1
		grep -E '^PROFILE_(SUMMARY|RESULT)' "$out/profile.log"
	fi
fi
