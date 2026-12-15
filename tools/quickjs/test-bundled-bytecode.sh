#!/usr/bin/env bash
# QuickJS bytecode shipped next to the packs (tools/ui/package.sh): the
# worker precompiles every module of both packs into a temporary copy, and
# cold workers with empty caches then load the pack modules from it, produce
# byte-identical output to a run without it, and skip a corrupted entry.
set -euo pipefail
mode=${1:?host|arm}
case "$mode" in host|arm);; *) exit 2;; esac
root=$(cd "$(dirname "$0")/../.." && pwd -P)
worker="$root/build/full-d-media-$mode/pb740-native-media-worker"
[[ -x "$worker" ]] || { echo "Run tools/ui/build.sh $mode first" >&2; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/pb740-bundled-bytecode.XXXXXX")
trap 'rm -rf "$work"' EXIT
res="$root/engine-d/resources"
for variant in bundled plain; do
    mkdir -p "$work/$variant/mermaid" "$work/$variant/render-libs"
    cp "$res/mermaid/mermaid.pbm" "$work/$variant/mermaid/"
    cp "$res/render-libs/libraries.pbm" "$work/$variant/render-libs/"
done
printf 'flowchart TD\n  A[Start] --> B{Ready?}\n  B -->|yes| C[Mount root]\n' > "$work/diagram.mmd"
printf 'for f in /usr/share/initramfs-tools/*; do echo "$f"; done\n' > "$work/code.sh"

script='
set -euo pipefail
worker=$1 work=$2 res=$3
run() { if [[ -n "${PBMD_SDK:-}" ]]; then qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" "$@"; else "$@"; fi; }
for pack in mermaid/mermaid.pbm render-libs/libraries.pbm; do
    dir=$work/bundled/$(dirname "$pack")
    run "$worker" --precompile-bytecode "$dir/$(basename "$pack")" "$dir/qjs-bytecode" | grep PRECOMPILE
done
cold() { # variant label
    local m=$work/$2-m h=$work/$2-h
    mkdir -p "$m" "$h"
    run "$worker" "$work/$1/mermaid/mermaid.pbm" "$res/fonts/JetBrainsMono-Regular.ttf" "$work/diagram.mmd" "$m" |
        grep -o "modules cached=.*\|module_ms=[0-9.]*" | tr "\n" " " | sed "s/^/$2 mermaid /"; echo
    run "$worker" "$work/$1/render-libs/libraries.pbm" "$res/fonts/OpenSans-Variable.ttf" \
        "$res/fonts/JetBrainsMono-Regular.ttf" "$res/math-fonts" "$work/code.sh" "$h" highlight 0 0 bash |
        grep -o "modules cached=.*\|total_ms=[0-9.]*" | tr "\n" " " | sed "s/^/$2 highlight /"; echo
}
cold bundled bundled
cold plain plain
# A corrupted shipped entry is ignored: that module compiles from source.
entry=$(ls -S "$work/bundled/render-libs/qjs-bytecode/"*.qbc | head -1)
printf XXXX | dd of="$entry" bs=1 seek=100 conv=notrunc status=none
cold bundled corrupted
'
if [[ "$mode" == host ]]; then
    report=$(bash -c "$script" check "$worker" "$work" "$res")
else
    report=$(docker run --rm --network none --user "$(id -u):$(id -g)" \
        --mount "type=bind,src=$root,dst=$root,readonly" --mount "type=bind,src=$work,dst=$work" \
        "${PB740_SDK_IMAGE:-dreader-sdk}" bash -c "$script" check "$worker" "$work" "$res")
fi
printf '%s\n' "$report"
modules() { # label kind -> "cached bundled compiled"
    grep "^$1 $2 " <<<"$report" | grep -o 'cached=[0-9]* bundled=[0-9]* compiled=[0-9]*' | tr -dc '0-9 '
}
[[ $(grep -c 'PRECOMPILE status=OK' <<<"$report") == 2 ]]
read -r _ b c <<<"$(modules bundled mermaid)"; ((b>0 && c<=1)) || { echo "Mermaid did not use the bundle" >&2; exit 1; }
read -r _ b c <<<"$(modules bundled highlight)"; ((b>0 && c<=1)) || { echo "highlight did not use the bundle" >&2; exit 1; }
read -r _ b c <<<"$(modules plain mermaid)"; ((b==0 && c>1)) || { echo "Plain Mermaid run used a bundle" >&2; exit 1; }
read -r _ b c <<<"$(modules corrupted highlight)"; ((c>=2)) || { echo "Corrupted entry was not recompiled" >&2; exit 1; }
for kind in m h; do
    for label in bundled corrupted; do
        cmp <(cat "$work/$label-$kind"/.native-* | sha256sum) <(cat "$work/plain-$kind"/.native-* | sha256sum) >/dev/null ||
            { echo "Output with $label bytecode differs ($kind)" >&2; exit 1; }
    done
done
echo "BUNDLED_BYTECODE_PASS mode=$mode"
