#!/usr/bin/env bash
# A shell or a command inside the SDK image (docker/Dockerfile, target sdk)
# with the repository mounted at /app. The container has no network.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
if [[ $# -eq 0 ]]; then set -- bash; fi
tty=()
if [[ -t 0 && -t 1 ]]; then tty=(-it); fi
exec docker run --rm "${tty[@]}" --network none --user "$(id -u):$(id -g)" \
  --mount "type=bind,src=$root,dst=/app" --workdir /app "${PB740_SDK_IMAGE:-dreader-sdk}" "$@"
