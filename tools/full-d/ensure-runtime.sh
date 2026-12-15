#!/usr/bin/env bash
# Reuse matching static runtimes, rebuilding old ARM archives without the
# pinned Phobos arithmetic correction instead of silently linking them.
set -euo pipefail
mode=${1:-}
case "$mode" in host|arm) ;; *) echo "Usage: $0 host|arm" >&2; exit 2;; esac
root=$(cd "$(dirname "$0")/../.." && pwd -P)
runtime="$root/build/full-d-runtime/$mode"
complete=false
if [[ -f "$runtime/lib/libdruntime-ldc.a" && -f "$runtime/lib/libphobos2-ldc.a" ]]; then
    if [[ "$mode" == host ]]; then
        complete=true
    elif [[ -f "$runtime/phobos-arm-shr-v1.sha256" ]] &&
         (cd "$runtime/lib" && sha256sum --check --status ../phobos-arm-shr-v1.sha256); then
        complete=true
    fi
fi
if [[ "$complete" == false ]]; then
    if [[ "$mode" == host ]]; then
        "$root/tools/full-d/build-host-runtime.sh"
    else
        "$root/tools/full-d/build-runtime.sh"
    fi
fi
