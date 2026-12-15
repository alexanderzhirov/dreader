// Pure request identity for native local media. No renderer/JS dependency.
module reader.native_media.spec;

import reader.native_diagrams : maxDiagramSourceBytes, maxDiagramSvgBytes;
import core.stdc.stdio : snprintf;

enum MediaKind : ubyte {
	chart,
	math,
	highlight,
	inlineMath,
	drawio
}

struct MediaSpec {
	MediaKind kind;
	uint width, height;
	const(char)[] language; // empty = automatic highlight; must be empty for raster
	uint fontSize; // inlineMath only; width is the available line width
	bool displayMath; // inlineMath only; KaTeX displayMode
}

enum size_t maxMediaSourceBytes = maxDiagramSourceBytes;
enum size_t maxMediaRasterBytes = maxDiagramSvgBytes;
enum size_t maxMediaMarkupBytes = maxDiagramSvgBytes - 1;
/// Version of the language set tried by automatic highlighting (a code
/// block without a language); it keys cached automatic results only. Must
/// equal `pbengine.highlight.automaticLanguageSet` (checked in the worker).
enum string automaticHighlightSet = "common-v1";

enum uint maxMediaDimension = 4096;
enum size_t maxMediaLanguageBytes = 95;
enum size_t maxMediaFingerprintBytes = 512;

private enum string mediaVersion = "native-media-v4;pack=e98b305ce4fda05b72bb764fc339c2bc50a1565cc678ee5f3f57641c4484c70d;" ~ "regular=36643644f318a812aab2d2ed3bb98f8cf0872527f835fe9398d95fe6b9adb878;" ~ "mono=a0bf60ef0f83c5ed4d7a75d45838548b1f6873372dfac88f71804491898d138f;" ~ "math-font-manifest=b4529bccd6659d5d2c257682b4bb8510b782a439d828369fc738bb080bb3ad41;" ~ "gray-z1-chart-math-v2-stretch-drawio-v1-highlight";

private enum string scriptMediaVersion = "quickjs-media-v1"
	~ mediaVersion["native-media-v4".length .. $];

pure nothrow @nogc @safe bool validMediaSpec(MediaSpec spec)
{
	if (spec.kind > MediaKind.drawio)
		return false;
	if (spec.kind == MediaKind.inlineMath) {
		return !spec.language.length && !spec.height && spec.width
			&& spec.width <= maxMediaDimension && spec.fontSize >= 8 && spec.fontSize <= 256;
	}
	// Existing media identities remain byte-for-byte compatible and must
	// not silently ignore newly added inline-only parameters.
	if (spec.fontSize || spec.displayMath)
		return false;
	if (spec.kind == MediaKind.highlight) {
		if (spec.width || spec.height || spec.language.length > maxMediaLanguageBytes)
			return false;
		foreach (c; spec.language)
			if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0'
					&& c <= '9') || c == '_' || c == '-' || c == '+' || c == '#' || c == '.'))
				return false;
		return true;
	}
	return !spec.language.length && spec.width && spec.height && spec.width <= maxMediaDimension
		&& spec.height <= maxMediaDimension && cast(ulong) spec.width * spec.height
		<= maxMediaRasterBytes && (spec.kind != MediaKind.math
				|| (spec.width >= 24 && spec.height >= 24))
		&& (spec.kind != MediaKind.drawio || (spec.width >= 48 && spec.height >= 48));
}

pure nothrow @nogc @safe bool validMediaSource(MediaSpec spec, const(char)[] source)
{
	return validMediaSpec(spec) && source.length && source.length <= maxMediaSourceBytes
		&& ((spec.kind != MediaKind.math && spec.kind != MediaKind.inlineMath)
				|| source.length <= 64 * 1024);
}

pure nothrow @nogc @safe const(char)[] mediaKindName(MediaKind kind)
{
	final switch (kind) {
	case MediaKind.chart:
		return "chart";
	case MediaKind.math:
		return "math";
	case MediaKind.highlight:
		return "highlight";
	case MediaKind.inlineMath:
		return "inline-math";
	case MediaKind.drawio:
		return "drawio";
	}
}

bool makeMediaFingerprint(MediaSpec spec, char[] output, out size_t used) nothrow @nogc
{
	if (!validMediaSpec(spec) || !output.length)
		return false;
	auto name = mediaKindName(spec.kind);
	const cacheVersion = spec.kind == MediaKind.drawio ? mediaVersion : scriptMediaVersion;
	const n = snprintf(output.ptr, output.length, "%.*s;kind=%.*s;w=%u;h=%u;lang=%.*s",
			cast(int) cacheVersion.length, cacheVersion.ptr, cast(int) name.length,
			name.ptr, spec.width, spec.height, cast(int) spec.language.length,
			spec.language.ptr is null ? "".ptr : spec.language.ptr);
	if (n < 0 || cast(size_t) n >= output.length)
		return false;
	used = cast(size_t) n;
	if (spec.kind == MediaKind.highlight && !spec.language.length) {
		// Automatic detection over a restricted language set: results of
		// the earlier unrestricted detection are not reused.
		const extra = snprintf(output.ptr + used, output.length - used, ";auto=%.*s",
				cast(int) automaticHighlightSet.length, automaticHighlightSet.ptr);
		if (extra < 0 || cast(size_t) extra >= output.length - used)
			return false;
		used += cast(size_t) extra;
	}
	if (spec.kind == MediaKind.inlineMath) {
		// New typed record and pixel-size/display semantics. Old cache
		// fingerprints are intentionally left unchanged.
		const extra = snprintf(output.ptr + used, output.length - used,
				";font=%u;display=%u;inline-record=v1", spec.fontSize, cast(uint) spec.displayMath);
		if (extra < 0 || cast(size_t) extra >= output.length - used)
			return false;
		used += cast(size_t) extra;
	}
	return true;
}
