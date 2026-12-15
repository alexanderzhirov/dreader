#!/usr/bin/env bash
# Pinned static libraries of DReader, built from their upstream sources.
#
#   tools/deps.sh fetch SOURCE_DIR
#       Download the four archives, check their SHA-512 and unpack them.
#   tools/deps.sh build host|arm SOURCE_DIR PREFIX
#       Build static PIC libraries into PREFIX/{include,lib}.
#
# arm builds zlib, FreeType (with zlib; no PNG, BZip2, Brotli or HarfBuzz),
# HarfBuzz (with FreeType; no subset, ICU, GLib or tools) and libjpeg-turbo
# (NEON, no TurboJPEG API or tools) with the PocketBook SDK compilers
# pb740-sdk-cc and pb740-sdk-cxx, i.e. inside the SDK image. host builds only
# HarfBuzz and libjpeg-turbo: the host link uses the system FreeType and zlib.
# The host scripts read ${PB740_CACHE_ROOT:-${XDG_CACHE_HOME:-$HOME/.cache}/dreader}/deps/host;
# the SDK image keeps the arm libraries in /deps/arm.
set -euo pipefail

# name version url sha512
libraries=(
	"zlib 1.4 https://codeload.github.com/madler/zlib/tar.gz/refs/tags/v1.4 67f3ce120210a69aa05cece6f76d5f45b50d947c095169f0d699732d0182d7d04aec1af56a3fc6bbcc2af91a57e099cd73980b17f7d96ad90aeabbeaafbf1cbc"
	"freetype 2.13.3 https://gitlab.freedesktop.org/freetype/freetype/-/archive/VER-2-13-3/freetype-VER-2-13-3.tar.gz fccfaa15eb79a105981bf634df34ac9ddf1c53550ec0b334903a1b21f9f8bf5eb2b3f9476e554afa112a0fca58ec85ab212d674dfd853670efec876bacbe8a53"
	"harfbuzz 10.2.0 https://codeload.github.com/harfbuzz/harfbuzz/tar.gz/refs/tags/10.2.0 697205a571bb3d52d83598e8511e2e21e7cd15630aac32d8deb4354e462efda6a5ce46510cf4a1c18365dffe935cf2e4f1fda65d1779f17c9bb60c503315bf5c"
	"libjpeg-turbo 3.2.1 https://codeload.github.com/libjpeg-turbo/libjpeg-turbo/tar.gz/refs/tags/3.2.1 680b97652a51846e1965e70b5498f74ebf9e6eaa31c122546ba7b8eff9fa6b6eb85972802970e94cce4f539518ad421395eaffe121bce7ad7b8f23a9ab9731ef"
)

usage() {
	echo "Usage: $0 fetch SOURCE_DIR | $0 build host|arm SOURCE_DIR PREFIX" >&2
	exit 2
}

fetch() {
	local src=$1 name version url sha archive
	mkdir -p "$src"
	for entry in "${libraries[@]}"; do
		read -r name version url sha <<<"$entry"
		archive="$src/$name-$version.tar.gz"
		if [[ ! -f "$archive" ]]; then
			curl --fail --location --retry 3 --silent --show-error "$url" --output "$archive.tmp"
			mv "$archive.tmp" "$archive"
		fi
		# A damaged or changed archive is removed, so a rerun downloads it again.
		if ! echo "$sha  $archive" | sha512sum --check --quiet; then
			rm -f "$archive"
			echo "SHA-512 mismatch: $url" >&2
			exit 1
		fi
		rm -rf "$src/$name-$version" "$src/$name-$version.tmp"
		mkdir "$src/$name-$version.tmp"
		tar -xzf "$archive" -C "$src/$name-$version.tmp" --strip-components=1 --no-same-owner
		mv "$src/$name-$version.tmp" "$src/$name-$version"
	done
}

source_of() {
	local src=$1 wanted=$2 name version url sha
	for entry in "${libraries[@]}"; do
		read -r name version url sha <<<"$entry"
		if [[ "$name" == "$wanted" ]]; then
			[[ -d "$src/$name-$version" ]] || { echo "Missing $src/$name-$version; run fetch" >&2; exit 1; }
			printf '%s\n' "$src/$name-$version"
			return
		fi
	done
	exit 1
}

build() {
	local mode=$1 src prefix work jobs
	src=$(realpath "$2")
	prefix=$(realpath -m "$3")
	work="$prefix.work"
	jobs=${PB740_DEPS_JOBS:-$(nproc)}
	rm -rf "$work"
	mkdir -p "$work" "$prefix"
	common=(-G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_INSTALL_LIBDIR=lib
		-DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_SHARED_LIBS=OFF)
	if [[ "$mode" == arm ]]; then
		[[ -n "${PBMD_SDK:-}" ]] || { echo 'ARM libraries are built inside the SDK image' >&2; exit 2; }
		local sysroot="$PBMD_SDK/usr/arm-obreey-linux-gnueabi/sysroot"
		cat >"$work/arm.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR armv7-a)
set(CMAKE_C_COMPILER pb740-sdk-cc)
set(CMAKE_CXX_COMPILER pb740-sdk-cxx)
set(CMAKE_ASM_COMPILER pb740-sdk-cc)
set(CMAKE_AR $PBMD_SDK/usr/bin/arm-obreey-linux-gnueabi-ar)
set(CMAKE_RANLIB $PBMD_SDK/usr/bin/arm-obreey-linux-gnueabi-ranlib)
set(CMAKE_FIND_ROOT_PATH $prefix $sysroot)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
EOF
		common+=(-DCMAKE_TOOLCHAIN_FILE="$work/arm.cmake")

		cmake -S "$(source_of "$src" zlib)" -B "$work/zlib" "${common[@]}" \
			-DZLIB_BUILD_TESTING=OFF -DZLIB_BUILD_SHARED=OFF -DZLIB_BUILD_STATIC=ON
		cmake --build "$work/zlib" --parallel "$jobs"
		cmake --install "$work/zlib"

		cmake -S "$(source_of "$src" freetype)" -B "$work/freetype" "${common[@]}" \
			-DFT_REQUIRE_ZLIB=ON -DFT_DISABLE_BZIP2=ON -DFT_DISABLE_PNG=ON \
			-DFT_DISABLE_HARFBUZZ=ON -DFT_DISABLE_BROTLI=ON \
			-DZLIB_LIBRARY="$prefix/lib/libz.a" -DZLIB_INCLUDE_DIR="$prefix/include"
		cmake --build "$work/freetype" --parallel "$jobs"
		cmake --install "$work/freetype"
		freetype=(-DFREETYPE_LIBRARY="$prefix/lib/libfreetype.a"
			-DFREETYPE_INCLUDE_DIR_ft2build="$prefix/include/freetype2"
			-DFREETYPE_INCLUDE_DIR_freetype2="$prefix/include/freetype2"
			# The function checks link a test program: static FreeType needs zlib.
			"-DCMAKE_REQUIRED_LIBRARIES=$prefix/lib/libz.a")
	else
		freetype=()
	fi

	cmake -S "$(source_of "$src" harfbuzz)" -B "$work/harfbuzz" "${common[@]}" \
		-DHB_HAVE_FREETYPE=ON -DHB_HAVE_GLIB=OFF -DHB_HAVE_GOBJECT=OFF -DHB_HAVE_ICU=OFF \
		-DHB_HAVE_GRAPHITE2=OFF -DHB_HAVE_CAIRO=OFF -DHB_BUILD_SUBSET=OFF -DHB_BUILD_UTILS=OFF \
		"${freetype[@]}"
	cmake --build "$work/harfbuzz" --parallel "$jobs"
	cmake --install "$work/harfbuzz"

	cmake -S "$(source_of "$src" libjpeg-turbo)" -B "$work/libjpeg-turbo" "${common[@]}" \
		-DENABLE_SHARED=OFF -DENABLE_STATIC=ON -DWITH_TURBOJPEG=OFF -DWITH_TOOLS=OFF -DWITH_TESTS=OFF \
		-DREQUIRE_SIMD=$([[ "$mode" == arm ]] && echo ON || echo OFF)
	cmake --build "$work/libjpeg-turbo" --parallel "$jobs"
	cmake --install "$work/libjpeg-turbo"

	# HarfBuzz must have found FreeType's variable-font API, as the
	# reader's variable fonts depend on it.
	local undefined
	undefined=$(nm -u "$prefix/lib/libharfbuzz.a")
	for symbol in FT_Get_Var_Blend_Coordinates FT_Done_MM_Var; do
		grep -qw "$symbol" <<<"$undefined" || { echo "HarfBuzz was built without $symbol" >&2; exit 1; }
	done
	rm -rf "$work"
	echo "DReader libraries ($mode): $prefix"
}

case "${1:-}" in
fetch)
	[[ $# == 2 ]] || usage
	fetch "$2"
	;;
build)
	[[ $# == 4 && ("$2" == host || "$2" == arm) ]] || usage
	build "$2" "$3" "$4"
	;;
*) usage ;;
esac
