#!/usr/bin/env bash
# DReader interface: headless controller, native InkView build and tests.
set -euo pipefail
mode=${1:-}
case "$mode" in host|arm);; *) echo "Usage: $0 host|arm [--reuse-engine]" >&2;exit 2;; esac
root=$(cd "$(dirname "$0")/../.." && pwd -P)
shift
reuse=false
while (($#)); do
    case "$1" in
      --reuse-engine) reuse=true; shift;;
      *) echo "Unknown build option: $1" >&2; exit 2;;
    esac
done
out="$root/build/ui-$mode"
mkdir -p "$out"
if [[ "$reuse" == false ]]; then
    "$root/tools/build-native-media.sh" "$mode"
fi
ldc=${PB740_LDC:-ldc2}
flags=(-O2 -singleobj -linkonce-templates -c "-I$root/src" "-I$root/engine-d/src" "-I$root/apps/native-reader" "-J$root/engine-d/src" "-J$root/assets/icon")
[[ "$mode" != arm ]] || flags+=(-mtriple=armv7-unknown-linux-gnueabi -mcpu=cortex-a7 -float-abi=softfp)
mapfile -d '' ui < <(find "$root/src/ui" -type f -name '*.d' -print0 | sort -z)
echo "UI $mode: headless controller + renderer"
"$ldc" "${flags[@]}" "-of=$out/ui-headless.o" "${ui[@]}"
"$ldc" "${flags[@]}" "-of=$out/ui-test.o" "$root/tests/ui_app_test.d"
for test in ui_storage_test ui_cache_policy_test ui_exit_views_test ui_progress_test ui_links_test ui_media_scaler_test; do
    "$ldc" "${flags[@]}" "-of=$out/$test.o" "$root/tests/$test.d"
done
native=()
if [[ "$mode" == arm ]]; then
    native=(-d-version=DReaderPocketBook)
    echo "UI $mode: native InkView"
    "$ldc" "${flags[@]}" "${native[@]}" "-of=$out/ui-native.o" "${ui[@]}"
fi
"$ldc" "${flags[@]}" "${native[@]}" "-of=$out/ui-entry.o" "$root/apps/native-ui/main.d"
if [[ "$mode" == host ]]; then
    "$root/tools/ui/link.sh" host
elif [[ "${PB740_IN_SDK_CONTAINER:-}" == 1 ]]; then
    bash "$root/tools/ui/link.sh" arm
else
    docker run --rm --network none --user "$(id -u):$(id -g)" \
        --mount "type=bind,src=$root,dst=/app" \
        --workdir /app "${PB740_SDK_IMAGE:-dreader-sdk}" bash /app/tools/ui/link.sh arm
fi
python3 "$root/tools/ui/audit.py" "$out" "$mode"
