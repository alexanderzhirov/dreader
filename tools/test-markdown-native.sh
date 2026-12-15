#!/usr/bin/env bash
# Independent D candidate and the pinned MD4C reference oracle. The reference
# is a test dependency, never a fallback for a native parser failure.
set -euo pipefail
mode=${1:-}
case "$mode" in host|arm);; *) echo "Usage: $0 host|arm [arguments]" >&2; exit 2;; esac
root=$(cd "$(dirname "$0")/.." && pwd -P)
[[ $# -le 3 ]] || exit 2
"$root/tools/full-d/build-media.sh" "$mode" --markdown-reference-only
exec "$root/tools/full-d/test-regression.sh" "$mode" --markdown-only "" "${2:-}" "${3:-}"
