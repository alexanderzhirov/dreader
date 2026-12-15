#!/usr/bin/env bash
# Cross-compile matching LDC Druntime and Phobos for ARM. The sources are
# fetched and patched here; the build itself runs in the SDK image.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
work="$root/build/full-d-runtime"
ldc=${PB740_LDC:-ldc2}
ldc=$(command -v "$ldc")
version=1.43.0
archive_sha=d655aad0daf0ce9a17b2ffffb947bb79ec6968bc7fb88bc918316dbe78c616e7
archive="$work/downloads/ldc-$version-src.tar.gz"
source_dir="$work/ldc-$version-src"
jobs=${PB740_RUNTIME_JOBS:-2}
build_dir="$work/arm-linkonce"
install_dir="$work/arm"
"$ldc" --version | grep -F "LDC - the LLVM D compiler ($version)" >/dev/null || {
  echo "Need LDC $version (same frontend/runtime release as downloaded sources)." >&2
  exit 2
}
mkdir -p "$work/downloads"
# The SDK image carries the archive; elsewhere it is downloaded once.
if [[ ! -f "$archive" && -f "/opt/ldc-src/ldc-$version-src.tar.gz" ]]; then
  cp "/opt/ldc-src/ldc-$version-src.tar.gz" "$archive"
fi
if [[ ! -f "$archive" ]]; then
  url="https://github.com/ldc-developers/ldc/releases/download/v$version/ldc-$version-src.tar.gz"
  curl --fail --location --retry 2 "$url" --output "$archive.tmp"
  mv "$archive.tmp" "$archive"
fi
# A damaged or changed archive is removed, so a rerun downloads it again.
echo "$archive_sha  $archive" | sha256sum --check || { rm -f "$archive"; exit 1; }
# Unpack into a temporary directory: an interrupted run leaves no half tree.
if [[ ! -d "$source_dir" ]]; then
  rm -rf "$work/unpack.tmp"
  mkdir "$work/unpack.tmp"
  tar -xzf "$archive" -C "$work/unpack.tmp"
  mv "$work/unpack.tmp/$(basename "$source_dir")" "$source_dir"
  rmdir "$work/unpack.tmp"
fi
# Correct descending-index termination in pinned ARM BigUint right shift.
# Verify exact source before/after patching, including repeat cache builds.
arm_biguint="$source_dir/runtime/phobos/std/internal/math/biguintarm.d"
arm_patch="$root/tools/full-d/patches/phobos-1.43.0-arm-shr-loop.patch"
arm_biguint_original=5b3137fad37af595c38a2766085d032285dd5ccf9a7f0afed4a094756ab60f60
arm_biguint_fixed=fe5a94af94e84584348f16f2e95f583532a631fcb5b7e96976e400e96af2a8e7
if printf '%s  %s\n' "$arm_biguint_original" "$arm_biguint" | sha256sum --check --status; then
  patch --batch --forward --fuzz=0 -p0 -d "$source_dir/runtime/phobos" < "$arm_patch"
fi
printf '%s  %s\n' "$arm_biguint_fixed" "$arm_biguint" | sha256sum --check
if [[ ${1:-} == --source-only ]]; then exit 0; fi
[[ $# == 0 ]] || { echo "Usage: $0 [--source-only]" >&2; exit 2; }
if [[ "${PB740_IN_SDK_CONTAINER:-}" != 1 ]]; then
  exec docker run --rm --network none --user "$(id -u):$(id -g)" -e PB740_RUNTIME_JOBS \
    --mount "type=bind,src=$root,dst=/app" --workdir /app "${PB740_SDK_IMAGE:-dreader-sdk}" \
    bash /app/tools/full-d/build-runtime.sh
fi
deps=${PB740_ARM_DEPS:-/deps/arm}
[[ -f "$deps/lib/libz.a" && -f "$deps/include/zlib.h" ]] || {
  echo "Missing ARM zlib in $deps" >&2
  exit 2
}
# The official LDC release does not register LLVM's -threads option (a
# distribution LDC does); compile single-threaded per module without it.
threads=
if "$ldc" --help-hidden 2>/dev/null | grep -- '--threads=' >/dev/null; then threads=";-threads=$jobs"; fi
# Keep template instantiations in the caller's object so the ELF linker can
# discard unused Phobos modules, particularly std.net.curl and std.socket.
cmake -S "$source_dir/runtime" -B "$build_dir" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$root/tools/full-d/arm-toolchain.cmake" \
  -DCMAKE_BUILD_TYPE=Release \
  -DLDC_EXE_FULL="$ldc" -DDMDFE_MINOR_VERSION=113 -DDMDFE_PATCH_VERSION=0 \
  -DBUILD_SHARED_LIBS=OFF -DBUILD_LTO_LIBS=OFF \
  '-DTARGET_SYSTEM=Linux;UNIX' \
  "-DD_EXTRA_FLAGS=-mtriple=armv7-unknown-linux-gnueabi;-mcpu=cortex-a7;-float-abi=softfp$threads;-linkonce-templates" \
  -DPHOBOS_SYSTEM_ZLIB=ON \
  -DZLIB_LIBRARY="$deps/lib/libz.a" \
  -DZLIB_INCLUDE_DIR="$deps/include" \
  -DRT_ARCHIVE_WITH_LDC=OFF
cmake --build "$build_dir" --target druntime-ldc phobos2-ldc --parallel "$jobs"
mkdir -p "$install_dir/lib"
for lib in libdruntime-ldc.a libphobos2-ldc.a; do
  if ! cmp -s "$build_dir/lib/$lib" "$install_dir/lib/$lib"; then
    cp "$build_dir/lib/$lib" "$install_dir/lib/$lib.tmp"
    mv "$install_dir/lib/$lib.tmp" "$install_dir/lib/$lib"
  fi
done
# License and provenance travel beside the package, outside applications/.
{
  printf 'LDC Druntime and Phobos, version %s (frontend 2.113.0)\n' "$version"
  printf 'Source: https://github.com/ldc-developers/ldc/releases/download/v%s/ldc-%s-src.tar.gz\n' "$version" "$version"
  printf 'Source SHA-256: %s\n' "$archive_sha"
  printf 'Local ARM BigUint correctness patch: %s\n' "$(basename "$arm_patch")"
  printf 'Patched source SHA-256: %s\n\n' "$arm_biguint_fixed"
  printf 'These runtime libraries are linked statically. Druntime and Phobos are distributed under the Boost Software License; see source files for authors.\n\n'
  cat "$source_dir/LICENSE"
} > "$install_dir/THIRD-PARTY-NOTICES.txt"
# A pre-fix cached ARM archive must not silently satisfy a new build. The
# marker is written last: ensure-runtime.sh treats it as a finished runtime.
(cd "$install_dir/lib" && sha256sum libphobos2-ldc.a) > "$install_dir/phobos-arm-shr-v1.sha256.tmp"
mv "$install_dir/phobos-arm-shr-v1.sha256.tmp" "$install_dir/phobos-arm-shr-v1.sha256"
