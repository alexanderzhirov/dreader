#!/usr/bin/env bash
# Real warm/cold Mermaid cache equality + process lifecycle on each ABI.
set -euo pipefail
mode=${1:-}; dest=${2:-}; option=${3:-}
case "$mode" in host|arm) ;; *) echo "Usage: $0 host|arm NEW_RESULT_DIR [--ordinary-only|--warm-elk|--series]" >&2; exit 2;; esac
[[ -n "$dest" && ( -z "$option" || "$option" == --ordinary-only || "$option" == --warm-elk || "$option" == --series ) && $# -le 3 ]] || exit 2
root=$(cd "$(dirname "$0")/../.." && pwd -P)
out=$(realpath -m -- "$dest")
[[ ! -e "$out" ]] || { echo "Output directory exists" >&2; exit 1; }
bins="$root/build/full-d-media-$mode"
[[ -x "$bins/warm-mermaid-test" && -x "$bins/pb740-native-media-worker" ]] || { echo "Build full D media first" >&2; exit 1; }
res="$root/engine-d/resources"
mkdir -p "$out"
args=()
[[ -z "$option" ]] || args+=("$option")
if [[ "$mode" == host ]]; then
    PB740_D_RUNTIME_STATS=1 "$bins/warm-mermaid-test" "$bins/pb740-native-media-worker" \
      "$res/mermaid/mermaid.pbm" "$res/fonts/JetBrainsMono-Regular.ttf" "$out/results" "${args[@]}" |& tee "$out/test.log"
else
    docker run --rm --network none --user "$(id -u):$(id -g)" \
      --mount "type=bind,src=$root,dst=/app,readonly" --mount "type=bind,src=$out,dst=/results" \
      --workdir /results "${PB740_SDK_IMAGE:-dreader-sdk}" bash -c '
        set -euo pipefail
        bins=/app/build/full-d-media-arm; res=/app/engine-d/resources
        printf "#!/bin/sh\nexec /usr/bin/qemu-arm -cpu cortex-a7 -L \"\$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot\" %s/pb740-native-media-worker \"\$@\"\n" "$bins" >/results/worker.sh
        chmod +x /results/worker.sh
        PB740_D_RUNTIME_STATS=1 qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" \
          "$bins/warm-mermaid-test" /results/worker.sh "$res/mermaid/mermaid.pbm" \
          "$res/fonts/JetBrainsMono-Regular.ttf" /results/results "$@" |& tee /results/test.log
      ' -- "${args[@]}"
fi
grep -E '^WARM_REAL PASS' "$out/test.log"

# Diagram type is not the memory predicate. Verify actual child rusage:
# an unknown peak or an over-budget process must not remain warm.
python3 - "$out/test.log" <<'PYRSS'
from pathlib import Path
import re,sys
log=Path(sys.argv[1]).read_text()
rows=re.findall(r'^native\.diagram warm request=.*?retire=([01]).*?peak_rss_kib=(-?\d+)',log,re.M)
assert rows, 'No measured warm-worker RSS records'
for retire,rss in rows:
    assert 0<=int(rss)<=256*1024 or retire=='1', (rss,retire)
print('WARM_RSS_POLICY_PASS records=',len(rows),sep='')
PYRSS
