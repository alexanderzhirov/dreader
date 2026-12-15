#!/usr/bin/env bash
# QuickJS adapter checks on host or ARM/QEMU: the worker rejects a parent
# built for another engine before opening resources, the pinned libraries
# give the expected results, and the adapter's own semantic tests pass.
set -euo pipefail
mode=${1:?host|arm}
case "$mode" in host|arm);; *) exit 2;; esac
root=$(cd "$(dirname "$0")/../.." && pwd -P)
bin="$root/build/full-d-media-$mode"
for name in pb740-native-media-worker script-library-parity script-quickjs-test; do
    [[ -x "$bin/$name" ]] || { echo "Missing $bin/$name; run tools/build-native-media.sh $mode" >&2; exit 1; }
done
pack="$root/engine-d/resources/render-libs/libraries.pbm"
runner=()
if [[ "$mode" == arm ]]; then
    runner=(docker run --rm --network none --user "$(id -u):$(id -g)"
        --mount "type=bind,src=$root,dst=/app,readonly" --workdir /app "${PB740_SDK_IMAGE:-dreader-sdk}"
        sh -c 'exec qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" "$@"' --)
    bin=/app/build/full-d-media-arm
    pack=/app/engine-d/resources/render-libs/libraries.pbm
fi
if output=$("${runner[@]}" "$bin/pb740-native-media-worker" --js-engine=other 2>&1); then
    echo 'Worker accepted a parent built for another engine' >&2; exit 1
fi
printf '%s\n' "$output"
grep -iE 'engine.*mismatch|mismatch.*engine' <<< "$output" >/dev/null
printf 'JS_ENGINE_MISMATCH_PASS mode=%s\n' "$mode"
"${runner[@]}" "$bin/script-library-parity" "$pack"
"${runner[@]}" "$bin/script-quickjs-test"
