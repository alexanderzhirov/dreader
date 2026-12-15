#!/usr/bin/env bash
# Verify the cross-runtime really works, and audit the linked ABI.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
work="$root/build/full-d-runtime"
out="$work/smoke"
ldc=${PB740_LDC:-ldc2}
libs="$work/arm/lib"
host_libs="$work/host/lib"
mkdir -p "$out"
"$root/tools/full-d/ensure-runtime.sh" host
"$root/tools/full-d/ensure-runtime.sh" arm
"$ldc" -O2 -linkonce-templates -c -of="$out/runtime-smoke-host.o" "$root/tools/full-d/runtime-smoke.d"
"${CC:-cc}" -Wl,--gc-sections "$out/runtime-smoke-host.o" \
  -Wl,--start-group "$host_libs/libphobos2-ldc.a" "$host_libs/libdruntime-ldc.a" -Wl,--end-group \
  -lz -lm -pthread -lrt -ldl -o "$out/runtime-smoke-host"
"$out/runtime-smoke-host" | tee "$out/host.log"
"$ldc" -mtriple=armv7-unknown-linux-gnueabi -mcpu=cortex-a7 -float-abi=softfp \
  -O2 -linkonce-templates -c -of="$out/runtime-smoke-arm.o" "$root/tools/full-d/runtime-smoke.d"
cd "$root"
"$root/tools/full-d/sdk-cc.sh" -static-libgcc -Wl,--dynamic-linker=/lib/ld-linux.so.3 \
  -Wl,--gc-sections "$out/runtime-smoke-arm.o" \
  -Wl,--start-group "$libs/libphobos2-ldc.a" "$libs/libdruntime-ldc.a" -Wl,--end-group \
  /deps/arm/lib/libz.a -lm -pthread -lrt -ldl -o "$out/runtime-smoke-arm"
for mode in host arm; do
  readelf -h -l -d -V -A "$out/runtime-smoke-$mode" > "$out/runtime-smoke-$mode.elf"
  nm -u "$out/runtime-smoke-$mode" > "$out/runtime-smoke-$mode.undefined"
done
python3 - "$out" <<'PY'
import json,re,sys
from pathlib import Path
p=Path(sys.argv[1])
audit={}
for mode in ('host','arm'):
    name='runtime-smoke-'+mode
    elf=(p/(name+'.elf')).read_text()
    undef=(p/(name+'.undefined')).read_text()
    deps=re.findall(r'Shared library: \[([^\]]+)\]',elf)
    versions=sorted(set(re.findall(r'Name: GLIBC_([\d.]+)',elf)),key=lambda s:tuple(map(int,s.split('.'))))
    network=re.findall(r'\b(?:socket|socketpair|connect|getaddrinfo|freeaddrinfo|gethostbyname|accept|accept4|sendto|recvfrom|bind|listen|getsockopt|setsockopt)@\S+',undef)
    loader=re.findall(r'\b(?:dlopen|dlsym|dlclose|dl_iterate_phdr)@\S+',undef)
    assert not any(re.search(r'druntime|phobos|libstdc\+\+|libc\+\+',d) for d in deps)
    assert not network, (name,network)
    if mode=='arm':
        assert re.search(r'Flags:\s+0x5000200\b',elf) and 'Requesting program interpreter: /lib/ld-linux.so.3' in elf
        assert 'VFPv4' in elf
        assert tuple(map(int,versions[-1].split('.')))<=(2,18), versions
    audit[mode]={'dependencies':deps,'max_glibc':versions[-1] if versions else None,'network_symbols':network,
                 'runtime_dynamic_loader_symbols':loader,'bytes':(p/name).stat().st_size}
(p/'abi.json').write_text(json.dumps(audit,indent=2)+'\n')
print(json.dumps(audit,indent=2))
PY
docker run --rm --network none --user "$(id -u):$(id -g)" \
  --mount "type=bind,src=$root,dst=/app,readonly" \
  "${PB740_SDK_IMAGE:-dreader-sdk}" bash -c \
  'qemu-arm -cpu cortex-a7 -L "$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot" /app/build/full-d-runtime/smoke/runtime-smoke-arm' \
  | tee "$out/arm.log"
grep -q 'D_RUNTIME_SMOKE status=PASS pointer_bytes=4' "$out/arm.log"
