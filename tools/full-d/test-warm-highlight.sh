#!/usr/bin/env bash
# Real warm/cold highlight.js cache equality + process lifecycle on each ABI.
set -euo pipefail
mode=${1:-}; dest=${2:-}
case "$mode" in host|arm) ;; *) echo "Usage: $0 host|arm NEW_RESULT_DIR" >&2; exit 2;; esac
[[ -n "$dest" && $# -eq 2 ]] || exit 2
root=$(cd "$(dirname "$0")/../.." && pwd -P)
out=$(realpath -m -- "$dest")
[[ ! -e "$out" ]] || { echo "Output directory exists" >&2; exit 1; }
bins="$root/build/full-d-media-$mode"
[[ -x "$bins/warm-highlight-test" && -x "$bins/pb740-native-media-worker" ]] || { echo "Build full D media first" >&2; exit 1; }
res="$root/engine-d/resources"
mkdir -p "$out"
if [[ "$mode" == host ]]; then
    PB740_D_RUNTIME_STATS=1 "$bins/warm-highlight-test" "$bins/pb740-native-media-worker" \
      "$res/render-libs/libraries.pbm" "$res/fonts/OpenSans-Variable.ttf" \
      "$res/fonts/JetBrainsMono-Regular.ttf" "$res/math-fonts" "$out/results" |& tee "$out/test.log"
else
    docker run --rm --network none --user "$(id -u):$(id -g)" \
      --mount "type=bind,src=$root,dst=/app,readonly" --mount "type=bind,src=$out,dst=/results" \
      --workdir /results "${PB740_SDK_IMAGE:-dreader-sdk}" bash -c '
        set -euo pipefail
        bins=/app/build/full-d-media-arm; res=/app/engine-d/resources
        printf "#!/bin/sh\nexec /usr/bin/qemu-arm -cpu cortex-a7 -L \"\$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot\" %s/pb740-native-media-worker \"\$@\"\n" "$bins" >/results/worker.sh
        chmod +x /results/worker.sh
        PB740_D_RUNTIME_STATS=1 qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" \
          "$bins/warm-highlight-test" /results/worker.sh "$res/render-libs/libraries.pbm" \
          "$res/fonts/OpenSans-Variable.ttf" "$res/fonts/JetBrainsMono-Regular.ttf" "$res/math-fonts" \
          /results/results |& tee /results/test.log
      '
fi
grep -E '^WARM_HIGHLIGHT PASS' "$out/test.log"
