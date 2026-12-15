#!/usr/bin/env bash
# Compile the independent D renderer once and link each regression executable.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
project=$(dirname "$root")
mode=${1:-}
case "$mode" in host|arm) ;; *) echo "Usage: $0 host|arm [--build-only]" >&2; exit 2;; esac
run=${2:-}
[[ -z "$run" || "$run" == --build-only ]] || exit 2
out="$root/build/integrated-$mode"
mkdir -p "$out"
rm -f "$out/abi-report.json"
runtime="$project/build/full-d-runtime/$mode/lib"
if [[ ! -f "$runtime/libdruntime-ldc.a" || ! -f "$runtime/libphobos2-ldc.a" ]]; then
    if [[ "$mode" == host ]]; then "$project/tools/full-d/build-host-runtime.sh"
    else "$project/tools/full-d/build-runtime.sh"; fi
fi
all=(html css layout layout_object js timer grapheme module_pack webdom svg canvas canvas_web mermaid chart highlight katex layout_inline math_inline image drawio layout_table typography glyph_metrics dom_gc paint quickjs_abi)
tests=("${all[@]}")
if [[ -n "${PBENGINE_TESTS:-}" ]]; then
    read -r -a tests <<< "$PBENGINE_TESTS"
    for name in "${tests[@]}"; do
        [[ " ${all[*]} " == *" $name "* ]] || { echo "Unknown test $name" >&2; exit 2; }
    done
fi
ldc=${PB740_LDC:-ldc2}
flags=(-O2 -linkonce-templates -singleobj -c "-I$root/src" "-J$root/src")
[[ "$mode" != arm ]] || flags+=(-mtriple=armv7-unknown-linux-gnueabi -mcpu=cortex-a7 -float-abi=softfp)
# The ABI/bridge tests use the independent reference QuickJS binding in
# tests/reference/quickjs; every other test uses the production bridge.
reference_tests=' js timer grapheme webdom canvas_web quickjs_abi '
need_reference=0
for name in "${tests[@]}"; do
    [[ "$reference_tests" != *" $name "* ]] || need_reference=1
done
ref="$project/tests/reference/quickjs/d"
mapfile -d '' modules < <(find "$root/src/pbengine" -type f -name '*.d' -print0 | sort -z)
"$project/tools/quickjs/build.sh" "$mode"
"$ldc" "${flags[@]}" "-of=$out/engine.o" "${modules[@]}"
if [[ $need_reference == 1 ]]; then
    mapfile -d '' reference < <(find "$ref" -type f -name '*.d' -print0 | sort -z)
    "$ldc" "${flags[@]}" "-I$ref" "-J$ref" "-of=$out/reference.o" "${reference[@]}"
fi
for name in "${tests[@]}"; do
    extra=()
    if [[ "$reference_tests" == *" $name "* ]]; then extra+=("-I$ref" "-J$ref"); fi
    "$ldc" "${flags[@]}" "${extra[@]}" "-of=$out/$name.o" "$root/tests/${name}_test.d"
done
if [[ "$mode" == host ]]; then
    "$root/tools/link-integrated.sh" host "$run" "${tests[@]}"
else
    docker run --rm --network none --user "$(id -u):$(id -g)" \
      --mount "type=bind,src=$project,dst=/app" \
      --workdir /app/engine-d "${PB740_SDK_IMAGE:-dreader-sdk}" bash /app/engine-d/tools/link-integrated.sh arm "$run" "${tests[@]}"
fi
for name in "${tests[@]}"; do
    readelf -h -l -d -V -A "$out/$name-test" >"$out/$name.elf"
    nm -u "$out/$name-test" >"$out/$name.undefined"
    nm --defined-only "$out/$name-test" >"$out/$name.defined"
done
python3 - "$out" "$mode" "${run:-run}" "${tests[@]}" <<'PY'
from pathlib import Path
import json,re,sys
p=Path(sys.argv[1]); mode=sys.argv[2]; verdict={}
for name in sys.argv[4:]:
  s=(p/(name+'.elf')).read_text(); sym=(p/(name+'.undefined')).read_text()
  deps=re.findall(r'Shared library: \[([^\]]+)\]',s)
  assert not any(re.search(r'pb740_renderer|pb740_diagrams|druntime|phobos|libstdc\+\+|libc\+\+',x,re.I) for x in deps)
  assert not re.search(r'(?:\b_d_|\b_D[0-9])',sym),name
  defined=(p/(name+'.defined')).read_text()
  assert re.search(r'\b_d_run_main\b',defined),name
  # The shared engine object carries the QuickJS adapter, so any test may
  # link it; the reader and interface audits keep it out of the foreground.
  quickjs_linked=bool(re.search(r'\b(?:JS_NewRuntime|JS_Eval|JS_NewContext|JS_Call)',defined))
  assert not re.search(r'\b(?:socket|socketpair|connect|getaddrinfo|getnameinfo|gethostbyname|gethostbyaddr|accept|send|recv|bind|listen|curl_\w+)@',sym),name
  glibc=sorted(set(re.findall(r'Name: GLIBC_([\d.]+)',s)),key=lambda x:tuple(map(int,x.split('.'))))
  if mode=='arm':
    assert re.search(r'Flags:\s+0x5000200\b',s) and 'Requesting program interpreter: /lib/ld-linux.so.3' in s and 'VFPv4' in s
    assert glibc and tuple(map(int,glibc[-1].split('.')))<=(2,18)
  verdict[name]={'direct_dependencies':deps,'max_glibc':glibc[-1] if glibc else None,'bytes':(p/(name+'-test')).stat().st_size,'quickjs_linked':quickjs_linked}
(p/'abi-report.json').write_text(json.dumps({'passed':True,'mode':mode,'runtime':'full D','build_only':sys.argv[3]=='--build-only','tests':verdict},indent=2)+'\n')
print('ELF verification PASS')
PY
# unittest blocks inside the engine modules themselves.
[[ "$run" == --build-only || -n "${PBENGINE_TESTS:-}" ]] || "$root/tools/test-units.sh" "$mode"
