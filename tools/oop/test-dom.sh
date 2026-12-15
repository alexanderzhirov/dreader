#!/usr/bin/env bash
# GC-owned D DOM and the explicit historical host-bridge reference test.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
mode=${1:-}
case "$mode" in host|arm) ;; *) echo "Usage: $0 host|arm" >&2; exit 2;; esac
PBENGINE_TESTS="dom_gc html css webdom" "$root/engine-d/tools/test-integrated.sh" "$mode"
out="$root/build/oo-dom-$mode"
mkdir -p "$out"
cat "$root/engine-d/build/integrated-$mode/"{dom_gc,html,css,webdom}.log >"$out/results.log"
grep -q '^DOM_GC PASS' "$out/results.log"
grep -q '^WEB_DOM_TEST PASS' "$out/results.log"
echo "GC_DOM_SUITE $mode PASS"
