#!/usr/bin/env bash
# Run the real foreground (test display) and independent native media worker.
set -euo pipefail
mode=${1:?host|arm}
root=$(cd "$(dirname "$0")/../.." && pwd -P)
case "$mode" in host|arm);; *) exit 2;; esac
out=$(realpath -m "${2:-$root/test-results/ui-$mode-$(date +%Y%m%d-%H%M%S)}")
[[ ! -e "$out" ]] || { echo "Refusing to overwrite $out"; exit 2; }
mkdir -p "$out"/{app/bin,docs,png,links/app/bin,links/docs}
cp "$root/tests/fixtures/ui/ui-demo.md" "$out/docs/"
if [[ "$mode" == host ]]; then
    python3 "$root/tests/test_desktop_registration.py" 2>&1 | tee "$out/desktop-registration.log"
    python3 "$root/tests/test_markdown_registration.py" 2>&1 | tee "$out/markdown-registration.log"
    ln -s "$root/engine-d/resources" "$out/app/resources"
    # The app test walks the UI while a diagram is still rendering. Hold
    # each worker start for a second so that state does not depend on how
    # fast the engine is (QuickJS can finish the demo diagram in time).
    cat > "$out/app/bin/pb740-native-media-worker" <<SH
#!/bin/sh
sleep 1
exec "$root/build/full-d-media-host/pb740-native-media-worker" "\$@"
SH
    chmod +x "$out/app/bin/pb740-native-media-worker"
    ln -s "$root/engine-d/resources" "$out/links/app/resources"
    ln -s "$root/build/full-d-media-host/pb740-native-media-worker" "$out/links/app/bin/pb740-native-media-worker"
    "$root/build/ui-host/ui_storage_test" | tee "$out/storage.log"
    "$root/build/ui-host/ui_progress_test" | tee "$out/progress.log"
    "$root/build/ui-host/ui_media_scaler_test" | tee "$out/media-scaler.log"
    "$root/build/ui-host/ui_links_test" "$out/links/app" "$out/links/docs" 2>&1 | tee "$out/links.log"
    "$root/build/ui-host/ui_cache_policy_test" | tee "$out/cache-policy.log"
    "$root/build/ui-host/ui_exit_views_test" "$root/engine-d/resources" | tee "$out/exit-views.log"
    "$root/build/ui-host/ui-app-test" "$out/app" "$out/docs" "$out/png" 2>&1 | tee "$out/test.log"
else
    cat > "$out/app/bin/pb740-native-media-worker" <<SH
#!/bin/sh
exec qemu-arm -cpu cortex-a7 -L "\$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" /app/build/full-d-media-arm/pb740-native-media-worker "\$@"
SH
    chmod +x "$out/app/bin/pb740-native-media-worker"
    ln -s /app/engine-d/resources "$out/app/resources"
    ln -s /app/engine-d/resources "$out/links/app/resources"
    cp "$out/app/bin/pb740-native-media-worker" "$out/links/app/bin/pb740-native-media-worker"
    docker run --rm --network none --user "$(id -u):$(id -g)" \
        --mount "type=bind,src=$root,dst=/app,readonly" --mount "type=bind,src=$out,dst=/results" \
        --workdir /app "${PB740_SDK_IMAGE:-dreader-sdk}" bash -ec '
        set -euo pipefail
        for test in ui_storage_test ui_cache_policy_test ui_progress_test ui_media_scaler_test; do
            qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" "/app/build/ui-arm/$test" | tee "/results/$test.log"
        done
        qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" /app/build/ui-arm/ui_links_test /results/links/app /results/links/docs 2>&1 | tee /results/links.log
        qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" /app/build/ui-arm/ui_exit_views_test /app/engine-d/resources | tee /results/exit-views.log
        qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" /app/build/ui-arm/ui-app-test /results/app /results/docs /results/png
        ' 2>&1 | tee "$out/test.log"
fi
grep -F 'UI_APP_TEST PASS screens=13 landscape=1 persistence=1 real_worker=1 stationary_preview=1' "$out/test.log"
grep -F 'UI_SCROLL_TEST PASS' "$out/test.log"
grep -F 'UI_PRESS_TEST PASS' "$out/test.log"
grep -F 'UI_ZOOM_TEST PASS vector=1' "$out/test.log"
grep -F 'UI_LIBRARY_INDEX_UI_PASS' "$out/test.log"
grep -F 'UI_LINKS_TEST PASS' "$out/links.log"
if [[ "$mode" == host ]]; then
    grep -F 'UI_LIBRARY_INDEX_PASS' "$out/storage.log"
    grep -F 'UI_PROGRESS_PASS' "$out/progress.log"
    grep -F 'UI_MEDIA_SCALER_PASS' "$out/media-scaler.log"
else
    grep -F 'UI_LIBRARY_INDEX_PASS' "$out/ui_storage_test.log"
    grep -F 'UI_PROGRESS_PASS' "$out/ui_progress_test.log"
    grep -F 'UI_MEDIA_SCALER_PASS' "$out/ui_media_scaler_test.log"
fi
grep -F 'UI_PRESS_VIEWS_PASS' "$out/exit-views.log"
grep -F 'UI_IDLE_BUTTONS_PASS' "$out/exit-views.log"
grep -F 'UI_ZOOM_CONTROLS_PASS' "$out/exit-views.log"
python3 - "$out" <<'PY'
from pathlib import Path
import struct,sys,hashlib,json
p=Path(sys.argv[1]);pngs=sorted((p/'png').glob('*.png'))
assert len(pngs)==14, pngs
rows={}
for f in pngs:
 data=f.read_bytes();assert data[:8]==b'\x89PNG\r\n\x1a\n'
 dims=struct.unpack('>II',data[16:24])
 assert dims==((1872,1404) if f.name.startswith('14-') else (1404,1872))
 rows[f.name]={'width':dims[0],'height':dims[1],'sha256':hashlib.sha256(data).hexdigest()}
assert len({r['sha256'] for r in rows.values()})==14
(p/'report.json').write_text(json.dumps({'passed':True,'screens':13,'landscape':True,'pngs':rows},indent=2)+'\n')
print('UI screenshot verification PASS')
PY
echo "Results: $out"
