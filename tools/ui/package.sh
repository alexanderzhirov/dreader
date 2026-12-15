#!/usr/bin/env bash
# Publish a minimal offline app payload. Notices stay outside applications.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
[[ $# -le 1 && "${1:-}" != -* ]] || { echo "Usage: $0 [NEW_DIRECTORY_UNDER_out]" >&2; exit 2; }
final=$(realpath -m "${1:-$root/out/dreader}")
[[ "$final" == "$root/out/"* && ! -e "$final" && ! -e "$final.zip" ]] || {
    echo "Use a new directory under $root/out" >&2; exit 2;
}
# Assemble beside the target and rename at the end: a failed run leaves no
# package that looks complete.
out="$final.partial"
rm -rf "$out" "$out.zip"
trap 'rm -rf "$out" "$out.zip"' EXIT
ui="$root/build/ui-arm"; worker="$root/build/full-d-media-arm"
python3 "$root/tools/ui/audit.py" "$ui" arm
python3 "$root/tools/full-d/audit-media.py" "$worker" arm all
mkdir -p "$out/applications/dreader"/{bin,icons,resources/fonts,resources/math-fonts,resources/mermaid,resources/render-libs}
app="$out/applications/dreader"
install -m755 "$root/tools/device/dreader.app" "$out/applications/dreader.app"
install -m644 "$root/assets/icon/dreader.bmp" "$root/assets/icon/dreader_f.bmp" "$app/icons/"
install -m755 "$root/tools/device/register-desktop.py" "$out/register-desktop.py"
install -m755 "$root/tools/device/register-markdown.py" "$out/register-markdown.py"
install -m755 "$ui/pb740-dreader" "$app/bin/pb740-dreader"
install -m755 "$worker/pb740-native-media-worker" "$app/bin/pb740-native-media-worker"
"${PB740_STRIP:-llvm-strip}" --strip-all "$app/bin/"*
res="$root/engine-d/resources"
install -m644 "$res/fonts/"*.ttf "$app/resources/fonts/"
install -m644 "$res/math-fonts/"*.ttf "$app/resources/math-fonts/"
install -m644 "$res/mermaid/mermaid.pbm" "$app/resources/mermaid/"
install -m644 "$res/render-libs/libraries.pbm" "$app/resources/render-libs/"
{
    # Bytecode of every pack module, compiled by the shipped ARM worker itself
    # under QEMU (the format depends on the QuickJS build and pointer size),
    # read-only next to each pack: a fresh install or a wiped cache loads the
    # modules instead of compiling them. Then the same worker, with an empty
    # cache, must take every pack module from it (only the small bootstrap
    # module of a session is compiled). $1 is the package directory.
    precompile='
        app=$1/applications/dreader
        q() { qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" "$@"; }
        worker=$app/bin/pb740-native-media-worker res=$app/resources
        for pack in mermaid/mermaid.pbm render-libs/libraries.pbm; do
            dir=$res/$(dirname "$pack")
            q "$worker" --precompile-bytecode "$dir/$(basename "$pack")" "$dir/qjs-bytecode" | grep PRECOMPILE
        done
        check=$(mktemp -d)
        printf "flowchart TD\n  A[Start] --> B[Done]\n" > "$check/diagram.mmd"
        printf "echo checked\n" > "$check/code.sh"
        mkdir "$check/m" "$check/h"
        q "$worker" "$res/mermaid/mermaid.pbm" "$res/fonts/JetBrainsMono-Regular.ttf" \
            "$check/diagram.mmd" "$check/m" | grep -o "modules cached=.*" | sed "s/^/mermaid /"
        q "$worker" "$res/render-libs/libraries.pbm" "$res/fonts/OpenSans-Variable.ttf" \
            "$res/fonts/JetBrainsMono-Regular.ttf" "$res/math-fonts" "$check/code.sh" "$check/h" \
            highlight 0 0 bash | grep -o "modules cached=.*" | sed "s/^/highlight /"
        rm -rf "$check"'
    if [[ "${PB740_IN_SDK_CONTAINER:-}" == 1 ]]; then
        report=$(bash -ec "$precompile" precompile "$out")
    else
        report=$(docker run --rm --network none --user "$(id -u):$(id -g)" \
            --mount "type=bind,src=$out,dst=/package" "${PB740_SDK_IMAGE:-dreader-sdk}" \
            bash -ec "$precompile" precompile /package)
    fi
    printf '%s\n' "$report"
    [[ $(grep -c 'PRECOMPILE status=OK' <<<"$report") == 2 ]] || { echo "Bytecode precompilation failed" >&2; exit 1; }
    for kind in mermaid highlight; do
        line=$(grep "^$kind modules" <<<"$report") || { echo "No $kind bytecode check" >&2; exit 1; }
        [[ "$line" =~ bundled=([0-9]+)\ compiled=([0-9]+) ]] && ((BASH_REMATCH[1]>0 && BASH_REMATCH[2]<=1)) || {
            echo "Shipped $kind bytecode not used: $line" >&2; exit 1; }
    done
    chmod 755 "$app/resources/mermaid/qjs-bytecode" "$app/resources/render-libs/qjs-bytecode"
    chmod 644 "$app/resources/mermaid/qjs-bytecode/"*.qbc "$app/resources/render-libs/qjs-bytecode/"*.qbc
}
{
    cat "$root/tests/reference/md4c/LICENSE.md"
    for f in "$res/fonts/"*.txt "$root/engine-d/vendor/licenses/"*.txt \
        "$res/render-libs/THIRD-PARTY-NOTICES.txt" "$res/math-fonts/KaTeX.OFL.txt" \
        "$res/mermaid/LICENSE-MERMAID.txt" "$res/mermaid/THIRD-PARTY-NOTICES.txt" \
        "$root/build/full-d-runtime/arm/THIRD-PARTY-NOTICES.txt"; do
        printf '\n%s\n' "$(basename "$f")"; cat "$f"
    done
    printf '\nQuickJS %s\n' "$(cat "$root/third_party/quickjs/VERSION")"
    cat "$root/third_party/quickjs/LICENSE"
} > "$out/THIRD-PARTY-NOTICES.txt"
python3 - "$out" <<'PY'
from pathlib import Path
import sys,hashlib,zipfile
p=Path(sys.argv[1]); payload=sorted(f for f in (p/'applications').rglob('*') if f.is_file())
(p/'PAYLOAD.sha256').write_text(''.join(hashlib.sha256(f.read_bytes()).hexdigest()+'  '+str(f.relative_to(p))+'\n' for f in payload))
with zipfile.ZipFile(str(p)+'.zip','x',zipfile.ZIP_DEFLATED,compresslevel=6) as z:
 for f in sorted(p.rglob('*')):
  assert not f.is_symlink()
  if f.is_file(): z.write(f,f.relative_to(p))
with zipfile.ZipFile(str(p)+'.zip') as z: assert z.testzip() is None
print(f'Payload: {len(payload)} files, {sum(f.stat().st_size for f in payload)} bytes')
PY
mv "$out" "$final"
mv "$out.zip" "$final.zip"
echo "Package: $final"
