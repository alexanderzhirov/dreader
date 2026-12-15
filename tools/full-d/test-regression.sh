#!/usr/bin/env bash
# Exercise the full-D document model, real session navigation and pure parser benchmark.
set -euo pipefail
mode=${1:-}
case "$mode" in host|arm) ;; *) echo "Usage: $0 host|arm [--markdown-only|--session-only] [new-results-dir] [guide.md] [corpus-dir]" >&2; exit 2;; esac
shift
phase=all
case "${1:-}" in --markdown-only|--session-only) phase=$1; shift;; esac
[[ $# -le 3 ]] || exit 2
root=$(cd "$(dirname "$0")/../.." && pwd -P)
bins="$root/build/full-d-media-$mode"
res="$root/engine-d/resources"
out=$(realpath -m -- "${1:-$root/test-results/full-d/regression-$mode-$(date +%Y%m%d-%H%M%S)}")
guide=${2:-}
corpus=${3:-}
if [[ -n "$guide" ]]; then guide=$(realpath "$guide"); [[ -f "$guide" ]]; fi
if [[ -n "$corpus" ]]; then corpus=$(realpath "$corpus"); [[ -d "$corpus" ]]; fi
[[ ! -e "$out" ]] || { echo "Refusing to overwrite: $out" >&2; exit 1; }
mkdir -p "$out"
if [[ "$mode" == arm ]]; then
    cat >"$out/worker.sh" <<SH
#!/bin/sh
exec /usr/bin/qemu-arm -cpu cortex-a7 -L "\$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" /app/build/full-d-media-arm/pb740-native-media-worker "\$@"
SH
    chmod +x "$out/worker.sh"
    mounts=()
    [[ -z "$guide" ]] || mounts+=(--mount "type=bind,src=$guide,dst=/guide.md,readonly")
    [[ -z "$corpus" ]] || mounts+=(--mount "type=bind,src=$corpus,dst=/corpus,readonly")
    docker run --rm --network none --user "$(id -u):$(id -g)" \
        --mount "type=bind,src=$root,dst=/app,readonly" --mount "type=bind,src=$out,dst=/results" \
        "${mounts[@]}" --workdir /app "${PB740_SDK_IMAGE:-dreader-sdk}" bash /app/tools/full-d/run-regression.sh arm /results "" "" "$phase"
else
    "$root/tools/full-d/run-regression.sh" host "$out" "$guide" "$corpus" "$phase"
fi
printf 'Results: %s\n' "$out"
