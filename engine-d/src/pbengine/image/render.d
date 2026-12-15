// Independent local image format selection, metadata, and rasterization.
module pbengine.image.render;

import pbengine.image.model;
import pbengine.image.png : pngSignature, probePng, decodePng;
import pbengine.image.jpeg : probeJpeg, decodeJpeg;
import pbengine.image.svg_image : probeSvg, decodeSvg;
import pbengine.image.resize : resizeGray;
import pbengine.surface : GraySurface;
import pbengine.font : Font;
import std.algorithm.comparison : equal;

bool probeImage(const(ubyte)[] prefix, out ImageInfo info, out ImageError error) nothrow
{
	if (!prefix.length) {
		error = ImageError.needMore;
		return false;
	}
	if (prefix.length >= pngSignature.length
			&& equal(prefix[0 .. pngSignature.length], pngSignature[]))
		return probePng(prefix, info, error);
	if (prefix.length < pngSignature.length && equal(prefix, pngSignature[0 .. prefix.length])) {
		error = ImageError.needMore;
		return false;
	}
	if (prefix[0] == 0xff) {
		if (prefix.length == 1) {
			error = ImageError.needMore;
			return false;
		}
		if (prefix[1] == 0xd8)
			return probeJpeg(prefix, info, error);
	}
	return probeSvg(prefix, info, error);
}

/// Render a validated complete local image to requested pixel dimensions.
/// PNG/JPEG use a grayscale decode and actual area filter; SVG renders at
/// the requested native viewport. Callers determine aspect-fitting placement.
bool renderImage(const(ubyte)[] data, ref GraySurface output, uint width,
		uint height, Font* svgFont, out ImageReport report) nothrow
{
	output.dispose();
	if (!data.length || data.length > maxImageFileBytes || !validRaster(width, height)) {
		report.error = ImageError.limit;
		return false;
	}
	if (!probeImage(data, report.info, report.error)) {
		if (report.error == ImageError.needMore)
			report.error = ImageError.invalid;
		return false;
	}
	if (report.info.kind == ImageKind.svg) {
		if (svgFont is null || !svgFont.pixelSize) {
			report.error = ImageError.unsupported;
			return false;
		}
		return decodeSvg(data, width, height, *svgFont, output, report);
	}
	const same = width == report.info.width && height == report.info.height;
	GraySurface natural;
	auto destination = same ? &output : &natural;
	const ok = report.info.kind == ImageKind.png ? decodePng(data, *destination,
			report.error) : decodeJpeg(data, *destination, report.error);
	if (!ok) {
		if (report.error == ImageError.needMore)
			report.error = ImageError.invalid;
		return false;
	}
	if (!same && !resizeGray(natural, output, width, height)) {
		report.error = ImageError.allocation;
		return false;
	}
	return true;
}
