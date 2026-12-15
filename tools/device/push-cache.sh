#!/usr/bin/env bash
# Copy prerendered DReader cache records (tools/ui/prerender.sh) into the
# installed reader's private cache on a mounted PocketBook.
#
# Usage: tools/device/push-cache.sh CACHE_DIR MOUNTED_READER_ROOT
#   e.g.  tools/device/push-cache.sh out/textbook-cache /run/media/$USER/PB740
# Copies only regular .native-svg-*.cache records, never deletes anything,
# skips records already identical on the device, syncs and verifies every
# copied file by SHA-256. Copied records get a fresh mtime, so the reader's
# LRU keeps them as the newest. Warns when the reader's cache limits (512
# records, the "Лимит кеша" setting, 128 MiB by default) would be exceeded:
# the reader then evicts its oldest records.
set -euo pipefail
src=$(realpath "${1:?prerendered cache directory}")
device=$(realpath "${2:?mounted reader root}")
app="$device/applications/dreader"
cache="$app/.cache"
[[ -d "$src" ]] || { echo "No such directory: $src" >&2; exit 2; }
# The reader volume is FAT: no executable bits to test.
[[ -f "$app/bin/pb740-dreader" ]] || { echo "DReader is not installed under $device" >&2; exit 2; }
mountpoint -q "$device" || echo "Warning: $device is not a mount point" >&2
shopt -s nullglob
records=("$src"/.native-svg-*.cache)
((${#records[@]})) || { echo "No .native-svg-*.cache records in $src" >&2; exit 2; }
for record in "${records[@]}"; do
    [[ -f "$record" && ! -L "$record" ]] || { echo "Not a regular record: $record" >&2; exit 2; }
done
if [[ -f "$src/RECORDS.sha256" ]]; then
    (cd "$src" && sha256sum --quiet -c RECORDS.sha256) || { echo "Source records changed since prerender" >&2; exit 1; }
fi
mkdir -p "$cache"

# Limits the reader applies to its own records.
limitMiB=128
prefs="$app/.state/preferences.json"
if [[ -f "$prefs" ]]; then
    value=$(grep -o '"cacheMiB"[[:space:]]*:[[:space:]]*[0-9]*' "$prefs" | grep -o '[0-9]*$' || true)
    [[ -z "$value" ]] || limitMiB=$value
fi
copy=() skipped=0
for record in "${records[@]}"; do
    target="$cache/$(basename "$record")"
    if [[ -f "$target" ]] && cmp -s "$record" "$target"; then skipped=$((skipped+1)); continue; fi
    copy+=("$record")
done
# Size after the copy: records that stay as they are plus the copied ones.
declare -A replaced=()
for record in "${copy[@]}"; do replaced[$(basename "$record")]=1; done
kept=()
for record in "$cache"/.native-svg-*.cache; do [[ -n "${replaced[$(basename "$record")]:-}" ]] || kept+=("$record"); done
totalCount=$(( ${#kept[@]} + ${#copy[@]} ))
totalBytes=$( { cat "${kept[@]}" "${copy[@]}" 2>/dev/null || true; } | wc -c )
if (( totalCount > 512 )); then
    echo "Warning: $totalCount records exceed the reader's 512-record limit; it will evict its oldest" >&2
fi
if (( totalBytes > limitMiB*1024*1024 )); then
    echo "Warning: $totalBytes bytes exceed the reader's cache limit of $limitMiB MiB; it will evict its oldest" >&2
fi

for record in "${copy[@]}"; do cp "$record" "$cache/"; done
sync -f "$cache"
for record in "${copy[@]}"; do
    expected=$(sha256sum "$record" | cut -d' ' -f1)
    actual=$(sha256sum "$cache/$(basename "$record")" | cut -d' ' -f1)
    [[ "$expected" == "$actual" ]] || { echo "Verification failed: $(basename "$record")" >&2; exit 1; }
done
printf 'Copied %d records (%d already identical) to %s; verified by SHA-256.\n' "${#copy[@]}" "$skipped" "$cache"
printf 'Reader cache now: %d records, %d bytes (limit 512 records, %d MiB).\n' "$totalCount" "$totalBytes" "$limitMiB"
