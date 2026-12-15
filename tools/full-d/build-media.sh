#!/usr/bin/env bash
# Production build. The reader uses D main() and statically linked
# Druntime/Phobos; only the media worker links QuickJS.
set -euo pipefail
mode=${1:-}
phase=${2:-all}
case "$mode" in host|arm);; *) echo "Usage: $0 host|arm [--reader-only|--session-only|--core-only|--markdown-reference-only]" >&2;exit 2;; esac
case "$phase" in all|--reader-only|--session-only|--core-only|--markdown-reference-only);; *) exit 2;; esac
[[ $# -le 2 ]] || exit 2
root=$(cd "$(dirname "$0")/../.." && pwd -P)
out="$root/build/full-d-media-$mode"
mkdir -p "$out"
ldc=${PB740_LDC:-ldc2}
"$ldc" --version | grep -F 'LDC - the LLVM D compiler (1.43.0)' >/dev/null || {
	echo 'Production Druntime/Phobos require LDC 1.43.0 (matching pinned sources)' >&2; exit 2;
}
flags=(-O2 -linkonce-templates -singleobj -c "-I$root/src" "-I$root/engine-d/src" "-J$root/engine-d/src" "-I$root/apps/native-reader" "-I$root/apps/native-media-diagnostic" "-I$root/apps/native-media-worker" "-I$root/apps/native-mermaid-worker")
[[ "$mode" != arm ]] || flags+=(-mtriple=armv7-unknown-linux-gnueabi -mcpu=cortex-a7 -float-abi=softfp)
"$root/tools/full-d/ensure-runtime.sh" "$mode"

# Source module sets keep rendering and test-only dependencies apart. The foreground excludes
# the JS binding implementation. Session and parser workloads share the
# same production modules but have independent test entry points.
mapfile -d '' engine < <(find "$root/engine-d/src/pbengine" -type f -name '*.d' -print0 | sort -z)
mapfile -d '' caches < <(find "$root/src/reader/native_diagrams" "$root/src/reader/native_media" -type f -name '*.d' -print0 | sort -z)
mapfile -d '' markdown < <(find "$root/src/reader/markdown" -type f -name '*.d' -print0 | sort -z)
mapfile -d '' navigation < <(find "$root/src/reader/navigation" -type f -name '*.d' -print0 | sort -z)
mapfile -d '' resources < <(find "$root/src/reader/resources" -type f -name '*.d' -print0 | sort -z)
mapfile -d '' workers < <(find "$root/apps/native-media-worker" -type f -name '*.d' -print0 | sort -z)
mapfile -d '' mermaidWorkers < <(find "$root/apps/native-mermaid-worker" -type f -name '*.d' ! -name main.d -print0 | sort -z)
mapfile -d '' diagnostic < <(find "$root/apps/native-media-diagnostic" -maxdepth 1 -type f -name '*.d' -print0 | sort -z)
mapfile -d '' readers < <(find "$root/apps/native-reader/dreader" -type f -name '*.d' -print0 | sort -z)
# Media providers without the session package (used by the headless diagnostic).
mapfile -d '' readerMedia < <(find "$root/apps/native-reader/dreader" -type f -name '*.d' ! -path '*/dreader/session/*' -print0 | sort -z)
mapfile -d '' mdReference < <(find "$root/tests/reference/reader/markdown" -type f -name '*.d' -print0 | sort -z)
esrc="$root/engine-d/src/pbengine"

compile() {
	local object=$1; shift
	echo "Full D $mode: $object"
	"$ldc" "${flags[@]}" "-of=$out/$object.o" "$@"
}
# Compile shared pieces only for the requested phase. Independent foreground
# builds do not compile QuickJS or the test-only MD4C reference.
if [[ "$phase" != --session-only ]]; then
	compile runtime-entry "$root/src/reader/runtime_entry.d"
fi
if [[ "$phase" == all || "$phase" == --reader-only || "$phase" == --core-only ]]; then
	compile cache "${caches[@]}" "$root/src/reader/js_engine.d"
fi
if [[ "$phase" == all || "$phase" == --reader-only ]]; then
	compile reader-engine "$esrc/"{surface,font}.d "$esrc/"{dom,html,css,layout,svg,vector,table,image,typography}/*.d \
		"$esrc/drawio/"{buffer,xml,compressed,document}.d "$esrc/highlight/"{cached,fragment,model,palette}.d
fi
if [[ "$phase" == all ]]; then
	python3 "$root/tools/full-d/check-resources.py"
	"$root/tools/quickjs/build.sh" "$mode"
	compile engine "${engine[@]}"
	compile worker "${workers[@]}" "${mermaidWorkers[@]}"
	compile script-quickjs-test "$root/engine-d/tests/script_quickjs_test.d"
	compile script-library-parity "-J$root/engine-d/tests/fixtures/highlight" \
		"$root/engine-d/tests/script_library_parity_test.d" "$root/engine-d/tests/highlight_corpus_fixtures.d"
	compile diagnostic "${markdown[@]}" "${resources[@]}" "${readerMedia[@]}" "${diagnostic[@]}"
fi
if [[ "$phase" == all || "$phase" == --reader-only || "$phase" == --session-only ]]; then
	if [[ "$phase" == --session-only ]]; then
		for name in runtime-entry cache reader-engine jpeg_bridge; do
			[[ -f "$out/$name.o" ]] || { echo 'Run tools/build-native-media.sh first' >&2; exit 1; }
		done
	fi
	compile session "${markdown[@]}" "${navigation[@]}" "${resources[@]}" "${readers[@]}"
	compile reader-main "$root/apps/native-reader/main.d"
fi
if [[ "$phase" == all || "$phase" == --session-only ]]; then
	compile session-test "$root/apps/native-media-diagnostic/tests/"{native_session_test,prerender_checks}.d
	compile session-profile "$root/apps/native-media-diagnostic/tests/native_session_profile.d"
	compile queue-concurrency "$root/apps/native-media-diagnostic/tests/native_queue_concurrency.d"
	compile warm-mermaid-test "$root/apps/native-media-diagnostic/tests/warm_mermaid_test.d"
	compile warm-highlight-test "$root/apps/native-media-diagnostic/tests/warm_highlight_test.d"
	compile provider-test "$root/apps/native-media-diagnostic/tests/provider_test.d"
	compile images-test "$root/apps/native-media-diagnostic/tests/images_test.d"
fi
if [[ "$phase" == all || "$phase" == --core-only ]]; then
	compile navigation "${navigation[@]}"
	for test in native_diagrams_test native_media_test warm_diagrams_test navigation_test; do
		compile "$test" "$root/tests/$test.d"
	done
fi
if [[ "$phase" == all || "$phase" == --core-only || "$phase" == --markdown-reference-only ]]; then
	compile markdown-model "${markdown[@]}"
	compile markdown_test "$root/tests/markdown_test.d"
fi
if [[ "$phase" == all || "$phase" == --markdown-reference-only ]]; then
	compile markdown-reference "-I$root/tests/reference" -d-version=MarkdownReference "${markdown[@]}" "${mdReference[@]}"
	for test in markdown_differential_test markdown_benchmark markdown_reference_test; do
		compile "$test" "-I$root/tests/reference" -d-version=MarkdownReference "$root/tests/$test.d"
	done
fi

if [[ "$mode" == host ]]; then
	PB740_LDC="$ldc" "$root/tools/full-d/link-media.sh" host "$phase"
elif [[ "${PB740_IN_SDK_CONTAINER:-}" == 1 ]]; then
	bash "$root/tools/full-d/link-media.sh" arm "$phase"
else
	docker run --rm --network none --user "$(id -u):$(id -g)" \
		--mount "type=bind,src=$root,dst=/app" \
		--workdir /app "${PB740_SDK_IMAGE:-dreader-sdk}" bash /app/tools/full-d/link-media.sh arm "$phase"
fi
python3 "$root/tools/full-d/audit-media.py" "$out" "$mode" "$phase"
printf 'Full D %s: %s\n' "$phase" "$out"
