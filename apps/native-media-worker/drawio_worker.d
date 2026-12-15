/// Multi-page fenced Draw.io XML renderer. The worker is entirely local and
/// uses the same native D Canvas as Chart.js (no Draw.io JS or editor).
module drawio_worker;
import reader.native_media : MediaCache, MediaSpec;
import renderers : WorkerAssets;
import pbengine.drawio : DrawioDocument, DrawioReport, renderDrawio;
import pbengine.surface : GraySurface;
import pbengine.font : Font, drawText, TextMetrics;
import core.stdc.string : memcpy;
import core.stdc.stdio : printf, fprintf, stderr;
import std.algorithm.comparison : min, max;

bool renderDrawioBlock(WorkerAssets assets, MediaSpec spec, const(char)[] source, MediaCache cache)
{
	DrawioDocument document;
	if (!document.open(source) || !document.pageCount || document.pageCount > 8) {
		fprintf(stderr, "native.media drawio ERROR unsupported XML or page limit error=%u pages=%u\n",
				cast(uint) document.error, document.pageCount);
		return false;
	}
	const count = document.pageCount;
	const pageHeight = spec.height / count;
	if (pageHeight < 72)
		return false;
	Font regular, mono;
	if (!regular.open(assets.regular, 20) || !mono.open(assets.mono, 20))
		return false;
	GraySurface total, page;
	if (!total.create(spec.width, spec.height) || !page.create(spec.width, pageHeight))
		return false;
	foreach (i; 0 .. count) {
		DrawioReport report;
		if (!renderDrawio(document, i, page, regular, &mono, report)) {
			fprintf(stderr, "native.media drawio ERROR page=%u error=%u offset=%zu\n",
					i + 1, cast(uint) report.error, document.xmlOffset);
			return false;
		}
		if (report.partial) {
			// The cached raster itself carries a warning: never silently
			// present a missing stencil/edge as fully supported.
			const old = regular.pixelSize;
			TextMetrics text;
			const pad = 8;
			if (!regular.setSize(max(12u, min(22u, pageHeight / 12))))
				return false;
			page.fillRect(0, cast(int) page.height - 30, cast(int) page.width, 30, 235);
			const ok = drawText(page, regular,
					"Draw.io: часть элементов не поддерживается",
					pad, cast(int) page.height - 7, cast(int) page.width - pad, 45, text);
			regular.setSize(old);
			if (!ok)
				return false;
		}
		memcpy(total.pixels.ptr + cast(size_t) i * pageHeight * spec.width,
				page.pixels.ptr, page.pixels.length);
		if (i + 1 < count)
			total.fillRect(0, cast(int)((i + 1) * pageHeight) - 1, cast(int) spec.width, 1, 190);
		printf("native.media drawio page=%u/%u cells=%zu vertices=%zu edges=%zu labels=%zu partial=%u\n",
				i + 1, count, report.cells,
				report.vertices, report.edges, report.labels, cast(uint) report.partial);
	}
	return cache.storeRaster(spec, source, total.pixels);
}
