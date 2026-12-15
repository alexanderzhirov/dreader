#!/usr/bin/env bash
# Build DReader for the PocketBook PB740 in Docker from public sources.
#
#   docker/build.sh [OUTPUT_DIR]   the ready package (default: out/docker)
#   docker/build.sh --sdk          the SDK image dreader-sdk for the scripts
#
# OUTPUT_DIR receives dreader/ (copy dreader/applications to the reader's
# /mnt/ext1/applications) and dreader.zip with the same content.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
jobs=${JOBS:-$(nproc)}
# --output, COPY --chmod and RUN --network need BuildKit.
docker buildx version > /dev/null 2>&1 || {
    echo "Docker BuildKit is required (the docker-buildx plugin)" >&2; exit 2;
}
if [[ "${1:-}" == --sdk ]]; then
    [[ $# -eq 1 ]] || { echo "Usage: $0 --sdk" >&2; exit 2; }
    exec docker build -f "$root/docker/Dockerfile" --build-arg "JOBS=$jobs" --target sdk \
        -t "${PB740_SDK_IMAGE:-dreader-sdk}" "$root"
fi
[[ $# -le 1 ]] || { echo "Usage: $0 [OUTPUT_DIR] | $0 --sdk" >&2; exit 2; }
out=$(realpath -m "${1:-$root/out/docker}")
[[ ! -e "$out" ]] || { echo "Refusing to overwrite $out" >&2; exit 2; }
docker build -f "$root/docker/Dockerfile" --build-arg "JOBS=$jobs" \
    --output "type=local,dest=$out" "$root"
echo "Package: $out/dreader"
