#!/usr/bin/env bash
# Render every Mermaid diagram of a local Markdown document on the PC into
# DReader cache records (.native-svg-*.cache, the device format), so they
# can be copied to the reader with tools/device/push-cache.sh and appear at
# once instead of being prepared on the device.
#
# Usage: tools/ui/prerender.sh DOCUMENT.md NEW_OUTPUT_DIR [host|arm]
#   host (default): native build, seconds per document; its records are
#                   byte-identical to ARM/QEMU ones.
#   arm:            the device binaries under QEMU, much slower.
# Uses the production whole-document prerender of the reader (the
# wait-all profile of tools/ui/test-guide.sh) with the QuickJS media
# worker; build first with tools/ui/build.sh MODE.
set -euo pipefail
doc=$(realpath "${1:?document.md}")
out=$(realpath -m "${2:?new output directory}")
mode=${3:-host}
root=$(cd "$(dirname "$0")/../.." && pwd -P)
case "$mode" in host|arm);; *) echo "Mode must be host or arm" >&2; exit 2;; esac
[[ -f "$doc" ]] || { echo "No such document: $doc" >&2; exit 2; }
[[ ! -e "$out" ]] || { echo "Refusing to reuse existing $out" >&2; exit 2; }
for need in "build/ui-$mode/ui-headless.o" "build/full-d-media-$mode/pb740-native-media-worker"; do
    [[ -e "$root/$need" ]] || { echo "Missing $need: run tools/ui/build.sh $mode first" >&2; exit 1; }
done

work=$(mktemp -d "${TMPDIR:-/tmp}/dreader-prerender.XXXXXX")
trap 'rm -rf "$work"' EXIT
begin=$(date +%s)
if ! "$root/tools/ui/test-guide.sh" "$mode" "$doc" "$work/run" wait-all > "$work/run.log" 2>&1; then
    tail -20 "$work/run.log" >&2
    echo "Prerender failed (full log above)" >&2
    exit 1
fi
pass=$(grep -F 'UI_GUIDE_PASS profile=wait-all' "$work/run.log" | tail -1)
[[ -n "$pass" ]] || { echo "No result line in the prerender log" >&2; exit 1; }

shopt -s nullglob
records=("$work/run/app/.cache"/.native-svg-*.cache)
((${#records[@]})) || { echo "The document has no Mermaid diagrams" >&2; exit 1; }
mkdir -p "$out"
for record in "${records[@]}"; do
    [[ -f "$record" && ! -L "$record" ]] || { echo "Unexpected cache entry $record" >&2; exit 1; }
    cp "$record" "$out/"
done
# Each record starts with its cache identity (engine, pinned bundle,
# fonts); the reader accepts it only when it equals its own.
identity=$(grep -a -o -m1 '[a-z]*-mermaid-v[0-9]*;pack=[0-9a-f]*;font=[0-9a-f]*' "${records[0]}" | head -1 || true)
bytes=$(cat "$out"/.native-svg-*.cache | wc -c)
{
    printf 'document=%s\n' "$(basename "$doc")"
    printf 'document_sha256=%s\n' "$(sha256sum "$doc" | cut -d' ' -f1)"
    printf 'js_engine=quickjs\nmode=%s\nrecords=%s\nbytes=%s\n' "$mode" "${#records[@]}" "$bytes"
    printf 'identity=%s\ncreated=%s\nresult=%s\n' "$identity" "$(date -Iseconds)" "$pass"
} > "$out/PRERENDER.txt"
(cd "$out" && sha256sum .native-svg-*.cache > RECORDS.sha256)
printf 'Prerendered %s diagrams (%s bytes) in %ss: %s\n' "${#records[@]}" "$bytes" "$(( $(date +%s) - begin ))" "$out"
echo "$pass"
