#!/usr/bin/env python3
"""Inspect app direct dependencies and ABI; device SDK supplies InkView."""
from pathlib import Path
import sys,subprocess,re,json,hashlib
folder=Path(sys.argv[1]); mode=sys.argv[2]; rows={}
for name in ('pb740-dreader','ui-app-test'):
    binary=folder/name
    elf=subprocess.check_output(['readelf','-h','-l','-d','-V','-A',str(binary)],text=True)
    defined=subprocess.check_output(['nm','--defined-only',str(binary)],text=True)
    undefined=subprocess.check_output(['nm','-u',str(binary)],text=True)
    (folder/(name+'.elf')).write_text(elf)
    (folder/(name+'.undefined')).write_text(undefined)
    deps=re.findall(r'Shared library: \[([^\]]+)\]',elf)
    assert not any(re.search(r'quickjs|libphobos|libdruntime|libstdc\+\+|libc\+\+|libssl|libcrypto',d,re.I) for d in deps),(name,deps)
    # The foreground links no JavaScript interpreter or script bridge.
    assert not re.search(r'_D8pbengine6script|_D8pbengine8jsbridge|\bJS_NewRuntime\b|\bJS_Eval\b',defined),name
    assert not re.search(r'\b(?:socket|socketpair|connect|getaddrinfo|gethostbyname|send|recv|accept|listen|curl_\w+)@',undefined),name
    assert re.search(r'\b_d_run_main\b',defined),name
    if name=='pb740-dreader':
        assert b'quickjs-mermaid-v1' in binary.read_bytes(),(name,'cache version')
    assert 'libinkview.so' not in deps,(name,deps) # runtime-only firmware binding
    if mode=='arm' and name=='pb740-dreader':
        assert b'libinkview.so' in binary.read_bytes() and re.search(r'\bdlopen@',undefined),name
    versions=sorted(set(re.findall(r'Name: GLIBC_([\d.]+)',elf)),key=lambda n:tuple(map(int,n.split('.'))))
    if mode=='arm':
        assert re.search(r'Flags:\s+0x5000200\b',elf) and 'Requesting program interpreter: /lib/ld-linux.so.3' in elf and 'VFPv4' in elf,name
        assert versions and tuple(map(int,versions[-1].split('.')))<=(2,18),(name,versions[-1])
    rows[name]={'bytes':binary.stat().st_size,'dependencies':deps,
                'max_glibc':versions[-1] if versions else None,
                'sha256':hashlib.sha256(binary.read_bytes()).hexdigest()}
(folder/'abi-report.json').write_text(json.dumps({'passed':True,'mode':mode,'executables':rows},indent=2)+'\n')
print('DReader foreground ELF audit PASS',mode)
