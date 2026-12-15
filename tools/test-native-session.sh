#!/usr/bin/env bash
# Real independent reader session, search/navigation/bookmark and shared worker.
set -euo pipefail
mode=${1:-}
case "$mode" in host|arm);; *) echo "Usage: $0 host|arm [arguments]" >&2; exit 2;; esac
root=$(cd "$(dirname "$0")/.." && pwd -P)
[[ $# -le 3 ]] || exit 2
# The worker must be the same production build under test.
[[ -x "$root/build/full-d-media-$mode/pb740-native-media-worker" ]] || {
	echo "Run tools/build-native-media.sh $mode first" >&2; exit 1;
}
"$root/tools/full-d/build-media.sh" "$mode" --session-only
exec "$root/tools/full-d/test-regression.sh" "$mode" --session-only "${2:-}" "${3:-}"
