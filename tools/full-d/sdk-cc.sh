#!/usr/bin/env bash
# The PocketBook SDK C compiler. Outside the SDK image it runs there with the
# repository mounted at the same path; ARM libraries are under /deps/arm.
set -euo pipefail
if [[ "${PB740_IN_SDK_CONTAINER:-}" == 1 ]]; then exec pb740-sdk-cc "$@"; fi
root=$(cd "$(dirname "$0")/../.." && pwd -P)
exec docker run --rm --network none --user "$(id -u):$(id -g)" \
  --mount "type=bind,src=$root,dst=$root" \
  --workdir "$PWD" "${PB740_SDK_IMAGE:-dreader-sdk}" pb740-sdk-cc "$@"
