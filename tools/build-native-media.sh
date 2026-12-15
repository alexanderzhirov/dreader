#!/usr/bin/env bash
# Reader, session, media worker and their regression executables.
set -euo pipefail
mode=${1:-}
case "$mode" in host|arm);; *) echo "Usage: $0 host|arm" >&2; exit 2;; esac
[[ $# == 1 ]] || exit 2
root=$(cd "$(dirname "$0")/.." && pwd -P)
exec "$root/tools/full-d/build-media.sh" "$mode"
