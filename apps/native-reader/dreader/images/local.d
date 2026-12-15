// Local Markdown images: bounded metadata during layout, full decode only
// inside a viewport-intersecting paint. No JavaScript or URL/file loader.
module dreader.images.local;

import reader.resources : BookResources, ResourceFile, ResourceBytes,
	ResourceStatus, ResourceIdentity, sameResource;
import pbengine.image : ImageInfo, ImageKind, ImageError, ImageReport, probeImage,
	renderImage, maxImageProbeBytes, maxRasterDimension, maxSvgImageBytes;
import pbengine.dom : Document, DocumentView, NodeId, NodeKind, DomNamespace, asciiEqual;
import pbengine.surface : GraySurface;
import pbengine.font : Font, TextMetrics, drawText;
import pbengine.layout : LayoutObjectProvider, LayoutObjectStatus, LayoutObjectBox, LayoutInlineStatus,
	LayoutInlineMetrics, LayoutInlineBox, BlockObjectProvider, InlineObjectProvider;
import std.algorithm.comparison : min, max;
import std.math : floor, sqrt;
import core.stdc.string : memcpy;
import core.stdc.stdio : printf;

private enum size_t maxMetadataEntries = 1024, maxMetadataReadBytes = 8 * 1024 * 1024;
private enum size_t maxDisplayPixels = 4 * 1024 * 1024;

struct ImageMetrics {
	size_t queried, metadataOk, reserved, visible, decoded, png, jpeg, svg, partialSvg;
	size_t inlineReserved, inlineVisible;
	size_t blocked, missing, invalid, unsupported, limit, ioErrors,
		allocationErrors, changed, decodeErrors;
	size_t metadataBytes, decodedBytes;
}

private struct Placement {
	NodeId node;
	ImageInfo info;
	ResourceIdentity identity;
	uint width, height, availableWidth; // actual image size centered inside layout's width
	bool handled, inlinePlacement;
	ResourceStatus resourceFailure;
	ImageError imageFailure;
}

private bool imageNode(const Document doc, NodeId id) nothrow @nogc
{
	auto n = doc.node(id);
	return n !is null && n.kind == NodeKind.element
		&& n.namespaceId == DomNamespace.html && asciiEqual(doc.name(id), "img");
}
// Generated Markdown standalone images are typically the only non-space
// child of a paragraph. Keep those as centered blocks. An image within
// real prose or neighboring inline content instead belongs to that line.
private bool inlineTag(const(char)[] tag) pure nothrow @nogc @safe
{
	static foreach (name; [
		"a", "span", "em", "strong", "b", "i", "small", "code", "kbd", "samp",
		"del", "s", "strike", "ins", "mark", "sub", "sup", "u", "abbr", "q",
		"cite", "var", "time", "ruby", "rt", "rp", "br", "img"
	])
		if (asciiEqual(tag, name))
			return true;
	return false;
}

private bool nonspace(const(char)[] text) pure nothrow @nogc @safe
{
	foreach (c; text)
		if (c != ' ' && c != '\t' && c != '\r' && c != '\n' && c != '\f')
			return true;
	return false;
}

private bool meaningfulInline(const Document doc, NodeId id, uint depth = 0) nothrow @nogc
{
	if (depth > 64)
		return false;
	auto n = doc.node(id);
	if (n is null)
		return false;
	if (n.kind == NodeKind.text)
		return nonspace(doc.text(id));
	if (n.kind != NodeKind.element || !inlineTag(doc.name(id)))
		return false;
	if (imageNode(doc, id))
		return true;
	for (NodeId child = n.firstChild; child; child = doc.node(child).nextSibling)
		if (meaningfulInline(doc, child, depth + 1))
			return true;
	return false;
}

private bool adjacentInline(const Document doc, NodeId id, bool previous) nothrow @nogc
{
	auto n = doc.node(id);
	if (n is null)
		return false;
	for (NodeId sibling = previous ? n.previousSibling : n.nextSibling; sibling;) {
		auto entry = doc.node(sibling);
		if (entry is null)
			return false;
		// A neighboring ordinary block ends this inline run. Whitespace,
		// comments and empty inline wrappers can be skipped.
		if (entry.kind == NodeKind.element && !inlineTag(doc.name(sibling)))
			return false;
		if (meaningfulInline(doc, sibling))
			return true;
		sibling = previous ? entry.previousSibling : entry.nextSibling;
	}
	return false;
}

private bool inProse(const Document doc, NodeId id) nothrow @nogc
{
	// Ascend Markdown formatting/link wrappers. Inspect siblings at each
	// level through the nearest block container, but never cross one.
	NodeId current = id;
	foreach (depth; 0 .. 65) {
		if (adjacentInline(doc, current, true) || adjacentInline(doc, current, false))
			return true;
		auto n = doc.node(current);
		if (n is null || !n.parent)
			return false;
		auto parent = doc.node(n.parent);
		if (parent is null || parent.kind != NodeKind.element || !inlineTag(doc.name(n.parent)))
			return false;
		current = n.parent;
	}
	return false;
}

private bool fit(const ref ImageInfo info, uint available, out uint width, out uint height) nothrow @nogc
{
	if (!info.width || !info.height || !available)
		return false;
	const maximumWidth = min(available, maxRasterDimension);
	const double scale = min(1.0, min(cast(double) maximumWidth / info.width,
			min(cast(double) maxRasterDimension / info.height,
			sqrt(cast(double) maxDisplayPixels / (cast(double) info.width * info.height)))));
	if (!(scale > 0))
		return false;
	width = max(1u, min(maximumWidth, cast(uint) floor(info.width * scale)));
	height = max(1u, min(maxRasterDimension, cast(uint) floor(info.height * scale)));
	return width <= maxRasterDimension && cast(ulong) width * height <= maxDisplayPixels;
}

final class LocalImages : BlockObjectProvider, InlineObjectProvider {
	private BookResources resources;
	private Font* regular;
	private Font* mono;
	private Placement[maxMetadataEntries] placements;
	private size_t used;
	private DocumentView passDocument;
	private ImageMetrics counters;

	this() nothrow
	{
		resources = new BookResources;
	}

nothrow:
	bool configure(const(char)* absoluteBookDir, ref Font regularFont, Font* monoFont = null)
	{
		close();
		if (!regularFont.pixelSize)
			return false;
		if (resources.configure(absoluteBookDir) != ResourceStatus.ok)
			return false;
		regular = &regularFont;
		mono = monoFont;
		return true;
	}

	void close()
	{
		resources.close();
		regular = mono = null;
		startPass();
	}

	bool configured() const
	{
		return resources.configured();
	}

	void startPass()
	{
		used = 0;
		passDocument = cast(const Document) null;
		counters = ImageMetrics.init;
	}
	/// Same document and geometry second paint: reuse metadata successes
	/// and failures. Actual visible pixels still reopen/verify the file.
	void startReplay()
	{
		counters = ImageMetrics.init;
	}

	@property const(ImageMetrics) stats() const
	{
		return counters;
	}

	LayoutObjectProvider provider()
	{
		return LayoutObjectProvider.of(this);
	}

	/// Block images; unhandled ones keep the honest alt-text fallback.
	LayoutObjectStatus queryBlock(const Document doc, NodeId id, uint width, out uint height)
	{
		if (!imageNode(doc, id) || inProse(doc, id))
			return LayoutObjectStatus.unhandled;
		uint actualWidth;
		return metadata(doc, id, width, false, actualWidth, height) ? LayoutObjectStatus.handled
			: LayoutObjectStatus.unhandled;
	}

	bool paintBlock(const Document doc, NodeId id, const ref LayoutObjectBox box,
			ref GraySurface surface)
	{
		return paintVisible(doc, id, box, surface);
	}

	/// Images inside prose sit on the text baseline. A void img never uses
	/// sourceFallback: the alt-attribute fallback is reached via unhandled.
	LayoutInlineStatus queryInline(const Document doc, NodeId id, uint fontPx,
			uint availableWidth, out LayoutInlineMetrics metrics)
	{
		if (!imageNode(doc, id) || !inProse(doc, id))
			return LayoutInlineStatus.unhandled;
		uint width, height;
		if (!metadata(doc, id, availableWidth, true, width, height))
			return LayoutInlineStatus.unhandled;
		metrics = LayoutInlineMetrics(width, height, 0); // bottom edge on text baseline
		return LayoutInlineStatus.handled;
	}

	bool paintInline(const Document doc, NodeId id,
			const ref LayoutInlineBox box, ref GraySurface target)
	{
		return paintInlineVisible(doc, id, box, target);
	}

	private void resourceError(ResourceStatus status)
	{
		final switch (status) {
		case ResourceStatus.ok:
			break;
		case ResourceStatus.blocked:
			++counters.blocked;
			break;
		case ResourceStatus.missing:
			++counters.missing;
			break;
		case ResourceStatus.invalid:
			++counters.invalid;
			break;
		case ResourceStatus.limit:
			++counters.limit;
			break;
		case ResourceStatus.ioError:
			++counters.ioErrors;
			break;
		case ResourceStatus.allocation:
			++counters.allocationErrors;
			break;
		case ResourceStatus.changed:
			++counters.changed;
			break;
		}
	}

	private void imageError(ImageError status)
	{
		final switch (status) {
		case ImageError.none:
			break;
		case ImageError.needMore:
		case ImageError.invalid:
			++counters.invalid;
			break;
		case ImageError.unsupported:
			++counters.unsupported;
			break;
		case ImageError.limit:
			++counters.limit;
			break;
		case ImageError.allocation:
			++counters.allocationErrors;
			break;
		case ImageError.decode:
			++counters.decodeErrors;
			break;
		}
	}

	private bool rememberResource(ref Placement entry, ResourceStatus status)
	{
		entry.resourceFailure = status;
		resourceError(status);
		return false;
	}

	private bool rememberImage(ref Placement entry, ImageError status)
	{
		entry.imageFailure = status;
		imageError(status);
		return false;
	}

	private void recordReservation(bool inlineMode)
	{
		++counters.metadataOk;
		if (inlineMode)
			++counters.inlineReserved;
		else
			++counters.reserved;
	}

	private bool metadata(const Document doc, NodeId id, uint available,
			bool inlineMode, out uint width, out uint height)
	{
		++counters.queried;
		if (!configured()) {
			++counters.blocked;
			return false;
		}
		if (passDocument.get !is doc) {
			used = 0;
			passDocument = doc;
		}
		if (auto cached = placement(id, available, inlineMode)) {
			if (!cached.handled) {
				resourceError(cached.resourceFailure);
				imageError(cached.imageFailure);
				return false;
			}
			width = cached.width;
			height = cached.height;
			recordReservation(inlineMode);
			return true;
		}
		if (used == placements.length) {
			++counters.limit;
			return false;
		}
		auto entry = &placements[used++];
		*entry = Placement.init;
		entry.node = id;
		entry.availableWidth = available;
		entry.inlinePlacement = inlineMode;
		ResourceFile file;
		const status = resources.openFile(doc.attribute(id, "src"), file);
		if (status != ResourceStatus.ok) {
			printf("IMAGE node=%u status=source-fallback resource=%u\n", id, cast(uint) status);
			return rememberResource(*entry, status);
		}
		ImageInfo info;
		ImageError error;
		auto maximum = min(cast(size_t) 4096, file.size());
		while (true) {
			if (maximum > maxMetadataReadBytes - counters.metadataBytes)
				return rememberImage(*entry, ImageError.limit);
			ResourceBytes prefix;
			const read = file.readPrefix(maximum, prefix);
			if (read != ResourceStatus.ok)
				return rememberResource(*entry, read);
			counters.metadataBytes += prefix.bytes.length;
			if (probeImage(prefix.bytes, info, error))
				break;
			if (error != ImageError.needMore || maximum >= file.size()
					|| maximum >= maxImageProbeBytes) {
				if (error == ImageError.needMore && maximum < file.size())
					error = ImageError.limit;
				printf("IMAGE node=%u status=source-fallback probe=%u\n", id, cast(uint) error);
				return rememberImage(*entry, error);
			}
			maximum = min(file.size(), min(maxImageProbeBytes, maximum * 2));
		}
		if (info.kind == ImageKind.svg && file.size() > maxSvgImageBytes)
			return rememberImage(*entry, ImageError.limit);
		if (!fit(info, available, width, height))
			return rememberImage(*entry, ImageError.limit);
		recordReservation(inlineMode);
		entry.info = info;
		entry.identity = file.identity();
		entry.width = width;
		entry.height = height;
		entry.handled = true;
		return true;
	}

	private const(Placement)* placement(NodeId id, uint available, bool inlineMode) const
	{
		foreach_reverse (ref entry; placements[0 .. used])
			if (entry.node == id && entry.availableWidth == available
					&& entry.inlinePlacement == inlineMode)
				return &entry;
		return null;
	}

	private const(Placement)* inlinePlacementFor(NodeId id, uint width, uint height) const
	{
		foreach_reverse (ref entry; placements[0 .. used])
			if (entry.node == id && entry.inlinePlacement && entry.handled
					&& entry.width == width && entry.height == height)
				return &entry;
		return null;
	}

	private bool fallbackImage(const Document doc, NodeId id, const ref Placement p,
			ref GraySurface rendered)
	{
		// Keep the measured image rectangle stable. Paint literal alt, not
		// a successful-looking substitute for the missing image.
		if (!rendered.create(p.width, p.height)) {
			++counters.allocationErrors;
			return false;
		}
		rendered.clear(247);
		auto text = doc.attribute(id, "alt");
		if (!text.length)
			text = "Изображение недоступно";
		auto length = min(text.length, cast(size_t) 512);
		while (length < text.length && length && (cast(ubyte) text[length] & 0xc0) == 0x80)
			--length;
		if (regular !is null && p.width >= 8 && p.height >= 8) {
			const old = regular.pixelSize;
			scope (exit)
				regular.setSize(old);
			const fontSize = max(8u, min(24u, min(old, p.height)));
			const margin = p.width >= 32 ? 4 : 1;
			if (regular.setSize(fontSize)) {
				TextMetrics metrics;
				drawText(rendered, *regular, text[0 .. length], margin,
						cast(int) min(p.height - 1, fontSize),
						cast(int) p.width - margin, 80, metrics);
			}
		}
		return true;
	}

	private bool decodeVisible(const Document doc, NodeId id, const ref Placement p,
			ref GraySurface rendered)
	{
		ResourceFile file;
		const status = resources.openFile(doc.attribute(id, "src"), file);
		if (status != ResourceStatus.ok) {
			resourceError(status);
			return false;
		}
		const current = file.identity();
		if (!sameResource(current, p.identity)) {
			++counters.changed;
			return false;
		}
		ResourceBytes bytes;
		const read = file.readAll(bytes);
		if (read != ResourceStatus.ok) {
			resourceError(read);
			return false;
		}
		counters.decodedBytes += bytes.bytes.length;
		ImageReport report;
		if (!renderImage(bytes.bytes, rendered, p.width, p.height, regular,
				report) || report.info.kind != p.info.kind
				|| report.info.width != p.info.width || report.info.height != p.info.height) {
			imageError(report.error);
			if (report.error != ImageError.decode)
				++counters.decodeErrors;
			printf("IMAGE node=%u status=decode-fallback kind=%u error=%u\n",
					id, cast(uint) p.info.kind, cast(uint) report.error);
			return false;
		}
		++counters.decoded;
		final switch (p.info.kind) {
		case ImageKind.png:
			++counters.png;
			break;
		case ImageKind.jpeg:
			++counters.jpeg;
			break;
		case ImageKind.svg:
			++counters.svg;
			if (report.partial)
				++counters.partialSvg;
			break;
		case ImageKind.unknown:
			return false;
		}
		printf("IMAGE node=%u status=hit kind=%u original=%ux%u display=%ux%u bytes=%zu partial=%u inline=%u\n",
				id, cast(uint) p.info.kind, p.info.width, p.info.height,
				p.width, p.height, bytes.bytes.length,
				cast(uint) report.partial, cast(uint) p.inlinePlacement);
		return true;
	}

	private bool paintVisible(const Document doc, NodeId id,
			const ref LayoutObjectBox box, ref GraySurface target)
	{
		++counters.visible;
		auto p = placement(id, box.width, false);
		if (p is null || !p.handled || p.height != box.height || p.width > box.width)
			return false;
		GraySurface rendered;
		if (!decodeVisible(doc, id, *p, rendered) && !fallbackImage(doc, id, *p, rendered))
			return true; // failure reported, preserve measured box
		return composite(rendered, *p, box, target);
	}

	private bool paintInlineVisible(const Document doc, NodeId id,
			const ref LayoutInlineBox box, ref GraySurface target)
	{
		++counters.inlineVisible;
		if (box.metrics.descent != 0)
			return false;
		auto p = inlinePlacementFor(id, box.metrics.width, box.metrics.ascent);
		if (p is null)
			return false;
		GraySurface rendered;
		if (!decodeVisible(doc, id, *p, rendered) && !fallbackImage(doc, id, *p, rendered))
			return true;
		return compositeInline(rendered, *p, box, target);
	}

}

private bool copyRegion(const ref GraySurface image, ref GraySurface target,
		uint targetX, uint targetY, uint sourceX, uint sourceY, uint width, uint height) nothrow @nogc
{
	if (!image.valid || targetX > target.width || width > target.width - targetX
			|| targetY > target.height || height > target.height - targetY || sourceX > image.width
			|| width > image.width - sourceX || sourceY > image.height
			|| height > image.height - sourceY)
		return false;
	foreach (row; 0 .. height) {
		auto src = image.pixels.ptr + cast(size_t)(sourceY + row) * image.width + sourceX;
		auto dst = target.pixels.ptr + cast(size_t)(targetY + row) * target.width + targetX;
		memcpy(dst, src, width);
	}
	return true;
}

private bool compositeInline(const ref GraySurface image, const ref Placement p,
		const ref LayoutInlineBox box, ref GraySurface target) nothrow @nogc
{
	if (!image.valid || image.width != p.width || image.height != p.height
			|| box.metrics.width != p.width || box.metrics.ascent != p.height
			|| box.metrics.descent || cast(long) box.y + p.height != box.baseline
			|| box.clipLeft < 0 || box.clipRight <= box.clipLeft)
		return false;
	const sourceX = cast(long) box.clipLeft - box.x;
	const sourceY = cast(long) box.visibleTop - box.y;
	const width = cast(uint)(box.clipRight - box.clipLeft);
	if (sourceX < 0 || sourceX > p.width || sourceY < 0 || sourceY > p.height)
		return false;
	return copyRegion(image, target, cast(uint) box.clipLeft, box.visibleTop,
			cast(uint) sourceX, cast(uint) sourceY, width, box.visibleHeight);
}

private bool composite(const ref GraySurface image, const ref Placement p,
		const ref LayoutObjectBox box, ref GraySurface target) nothrow @nogc
{
	if (!image.valid || image.width != p.width || image.height != p.height
			|| p.height != box.height || p.width > box.width || box.x < 0
			|| cast(uint) box.x > target.width || box.width > target.width - cast(uint) box.x
			|| box.visibleTop > target.height || box.visibleHeight > target.height - box.visibleTop)
		return false;
	const x = cast(uint) box.x + (box.width - p.width) / 2;
	const sourceTop = cast(long) box.visibleTop - box.y;
	if (sourceTop < 0 || sourceTop > p.height || box.visibleHeight > p.height - sourceTop)
		return false;
	return copyRegion(image, target, x, box.visibleTop, 0, cast(uint) sourceTop,
			p.width, box.visibleHeight);
}
