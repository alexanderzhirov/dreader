#!/usr/bin/env bash
# Build only the five pinned upstream core translation units. No quickjs-libc.
set -euo pipefail
mode=${1:-}; internal=${2:-}
case "$mode" in host|arm) ;; *) echo "Usage: $0 host|arm" >&2; exit 2;; esac
root=$(cd "$(dirname "$0")/../.." && pwd -P)
out="$root/build/quickjs-$mode"
source="$root/third_party/quickjs"
[[ $(cat "$source/VERSION") == 2026-06-04 ]]
# Inside the Debian 12 build image (docker/) the SDK compiler is local.
if [[ "$mode" == arm && "$internal" != --sdk && "${PB740_IN_SDK_CONTAINER:-}" != 1 ]]; then
    exec docker run --rm --network none --user "$(id -u):$(id -g)" \
        --mount "type=bind,src=$root,dst=/app" --workdir /app "${PB740_SDK_IMAGE:-dreader-sdk}" \
        bash /app/tools/quickjs/build.sh arm --sdk
fi
mkdir -p "$out"
# The worker and the integration tests may build concurrently. Use a
# per-architecture lock and atomically publish a complete object set.
exec 9>"$out/.build.lock"
flock 9
cc=${CC:-cc}; [[ "$mode" != arm ]] || cc=pb740-sdk-cc
# A digest of all pinned C headers/sources prevents stale objects surviving
# a reference change without selecting any working bridge or exposing OS modules.
manifest=$(cd "$source" && sha256sum -- *.c *.h VERSION)
manifest+=$'\n'"$("$cc" --version | head -n 1)"
manifest+=$'\n'"flags=-O2 -std=gnu11 -D_GNU_SOURCE CONFIG_VERSION=2026-06-04"
if [[ -f "$out/source.sha256" && $(cat "$out/source.sha256") == "$manifest" ]]; then
    complete=1
    for name in quickjs dtoa libregexp libunicode cutils; do [[ -s "$out/$name.o" ]] || complete=0; done
    [[ $complete != 1 ]] || exit 0
fi
scratch=$(mktemp -d "$out/stage.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
for name in quickjs dtoa libregexp libunicode cutils; do
    "$cc" -O2 -std=gnu11 -D_GNU_SOURCE '-DCONFIG_VERSION="2026-06-04"' -I"$source" -c "$source/$name.c" -o "$scratch/$name.o"
done
printf '%s\n' "$manifest" >"$scratch/source.sha256"
for name in quickjs dtoa libregexp libunicode cutils; do mv "$scratch/$name.o" "$out/$name.o"; done
mv "$scratch/source.sha256" "$out/source.sha256"
