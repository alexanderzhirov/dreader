#!/usr/bin/env bash
# Cold/warm navigation/cache regression with the actual Markdown and JS workers.
set -euo pipefail
mode=${1:-}
case "$mode" in host|arm) ;; *) echo "Usage: $0 host|arm [new-result-dir]" >&2; exit 2;; esac
root=$(cd "$(dirname "$0")/.." && pwd -P)
out=$(realpath -m -- "${2:-$root/test-results/native-media-$mode-$(date +%Y%m%d-%H%M%S)}")
[[ ! -e "$out" ]] || { echo "Refusing to overwrite prior results: $out" >&2;exit 1; }
binaries=$(realpath -- "${PB740_MEDIA_BIN_DIR:-$root/build/full-d-media-$mode}")
for name in pb740-native-media-diagnostic pb740-native-media-worker; do
    [[ -x "$binaries/$name" ]] || { echo "Missing executable: $binaries/$name" >&2; exit 1; }
done
export PB740_D_RUNTIME_STATS="${PB740_D_RUNTIME_STATS:-1}"
# Default regression is the full-D runtime; comparison binaries may opt in
# via PB740_MEDIA_BIN_DIR, but never silently become the normal tests.
if [[ -z "${PB740_MEDIA_BIN_DIR:-}" ]]; then
    for name in pb740-native-media-diagnostic pb740-native-media-worker; do
        nm --defined-only "$binaries/$name" | grep -E '\b_d_run_main\b' >/dev/null || {
            echo "Production executable lacks Druntime: $name" >&2; exit 1;
        }
    done
fi
mkdir -p "$out"/{cache,cold,warm}
if [[ "$mode" == host ]]; then
    res="$root/engine-d/resources"
    for phase in cold warm; do
        "$binaries/pb740-native-media-diagnostic" "$root/tests/fixtures/native-media-demo.md" \
          "$res/fonts/OpenSans-Variable.ttf" "$res/fonts/JetBrainsMono-Regular.ttf" \
          "$res/mermaid/mermaid.pbm" "$res/render-libs/libraries.pbm" "$res/math-fonts" \
          "$binaries/pb740-native-media-worker" "$binaries/pb740-native-media-worker" \
          "$out/cache" "$out/$phase" 2>&1 | tee "$out/$phase/diagnostic.log"
    done
else
    # QEMU's execve of another ARM binary needs a host-side trampoline on
    # x86 without binfmt support. On the physical reader no wrapper is used.
    for kind in mermaid media; do
        case "$kind" in
          mermaid) binary=/media-bin/pb740-native-media-worker ;;
          media) binary=/media-bin/pb740-native-media-worker ;;
        esac
        cat > "$out/qemu-$kind-worker.sh" <<SH
#!/bin/sh
exec /usr/bin/qemu-arm -cpu cortex-a7 -L "\$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" $binary "\$@"
SH
        chmod +x "$out/qemu-$kind-worker.sh"
    done
    docker run --rm --network none --user "$(id -u):$(id -g)" \
      -e PB740_D_RUNTIME_STATS="$PB740_D_RUNTIME_STATS" \
      --mount "type=bind,src=$root,dst=/app,readonly" --mount "type=bind,src=$binaries,dst=/media-bin,readonly" --mount "type=bind,src=$out,dst=/results" \
      --workdir /app "${PB740_SDK_IMAGE:-dreader-sdk}" bash -c '
      set -euo pipefail
      res=/app/engine-d/resources
      for phase in cold warm; do
        qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" /media-bin/pb740-native-media-diagnostic \
          /app/tests/fixtures/native-media-demo.md "$res/fonts/OpenSans-Variable.ttf" "$res/fonts/JetBrainsMono-Regular.ttf" \
          "$res/mermaid/mermaid.pbm" "$res/render-libs/libraries.pbm" "$res/math-fonts" \
          /results/qemu-mermaid-worker.sh /results/qemu-media-worker.sh /results/cache "/results/$phase" 2>&1 | tee "/results/$phase/diagnostic.log"
      done
      '
fi
python3 - "$out" "$mode" <<'PY'
from pathlib import Path
import sys,json,re,hashlib
out=Path(sys.argv[1]);mode=sys.argv[2]
cold=(out/'cold/diagnostic.log').read_text()
warm=(out/'warm/diagnostic.log').read_text()
assert re.search(r'RESULT status=PASS cold=1 ',cold)
assert re.search(r'RESULT status=PASS cold=0 ',warm)
assert 'QUEUE_SUMMARY started=15 ready=15 failed=0' in cold
assert 'QUEUE_SUMMARY started=0 ready=0 failed=0' in warm
assert 'NAV section=1 work_before=1' in cold
assert 'INLINE_TEST status=PASS' in cold and 'INLINE_TEST status=PASS' in warm
assert 'TABLE_IMAGES status=PASS' in cold and 'TABLE_IMAGES status=PASS' in warm
anchor=re.search(r'INLINE_ANCHOR .*before_scroll=(\d+) after_scroll=(\d+) baseline=(-?\d+) exact=1',cold)
assert anchor and anchor.group(1)!=anchor.group(2)
for name in ('02-reading.png','03-chart-ready.png','05-math-ready.png','07-code-ready.png','09-mermaid-ready.png',
             '10-chart-duplicate.png','11-offscreen.png','13-scrolled-ready.png','17-inline-ready.png','19-inline-hidden-ready.png','21-drawio-ready.png','22-table-images.png'):
 a=(out/'cold'/name).read_bytes();b=(out/'warm'/name).read_bytes()
 assert a==b,name
for a,b in (('01-chart-initial.png','03-chart-ready.png'),('04-math-initial.png','05-math-ready.png'),
            ('06-code-initial.png','07-code-ready.png'),('08-mermaid-initial.png','09-mermaid-ready.png'),
            ('12-scrolled-initial.png','13-scrolled-ready.png'),('14-inline-initial.png','17-inline-ready.png'),('18-inline-hidden-initial.png','19-inline-hidden-ready.png'),('20-drawio-initial.png','21-drawio-ready.png')):
 assert (out/'cold'/a).read_bytes()!=(out/'cold'/b).read_bytes(),a
cache=out/'cache'
records=list(cache.glob('.native-svg-*.cache'))
assert len(records)==15,records
assert not list(cache.glob('.native-source-*')) and not list(cache.glob('.native-write-*'))
report={'passed':True,'mode':mode,'physical_device_tested':False,'cold_jobs':15,'warm_jobs':0,
        'cache_records':len(records),'cache_bytes':sum(f.stat().st_size for f in records),
        'matched_ready_images':12,'navigation_before_worker_completion':True,'inline_anchor_preserved':True,
        'reader_peak_rss_kib':{p:int(re.search(r'reader_peak_rss_kib=(\d+)',log).group(1)) for p,log in (('cold',cold),('warm',warm))}}
(out/'report.json').write_text(json.dumps(report,indent=2)+'\n')
print('PASS native combined Markdown, visible-only queue, stable code/layout, shared cache, cold/warm PNG')
PY
printf 'Results: %s\n' "$out"
