/// Inspection state for one real object from the current viewport.
/// A cached Mermaid diagram is painted from its vectors for the visible
/// window at the current zoom; other objects scale their preview raster.
module ui.reading.media;
import ui.contract : UiPage, UiView, UiAction;
import ui.reading.zoom : ZoomState;
import ui.widgets.geometry : Rect;
import dreader.session : NativeReaderSession, ViewObject, ViewObjectKind, VectorPreview;
import pbengine.surface : GraySurface;
import reader.native_diagrams.record : diagramFontPx;
import std.algorithm.comparison : min, max;
import std.math : floor, ceil, abs;
import ui.log : logLine;
import core.time : MonoTime;

/// Diagram text size in the cached SVG: at 100% it is drawn at reading size.
private enum double diagramTextPx = diagramFontPx;

final class InspectedObject {
	private GraySurface frame; // preview raster (all objects but vector diagrams)
	private VectorPreview vector;
	private GraySurface window; // the visible part of a vector diagram
	private GraySurface band; // a newly exposed strip while panning
	private struct WindowKey {
		double scale = 0;
		int left, top, width, height;
	}

	private WindowKey painted;
	private Rect area; // last laid out viewport
	private double fitLevel = 100, scaledW = 0, scaledH = 0;
	ViewObject object;
	string sourceText, language;
	bool wrap = true, sourceMode;
	ZoomState zoom;
	uint codeZoom = 100; // source text size
	int panX, panY; // source view: column and first line
	@property bool valid() const
	{
		return object.kind != ViewObjectKind.none;
	}

	@property bool isVector() const
	{
		return vector !is null;
	}

	@property UiPage page() const
	{
		if (sourceMode || object.kind == ViewObjectKind.code)
			return UiPage.code;
		return object.kind == ViewObjectKind.table ? UiPage.table : UiPage.diagram;
	}

	@property string title() const
	{
		final switch (object.kind) {
		case ViewObjectKind.none:
			return "Объект";
		case ViewObjectKind.code:
			return "Код";
		case ViewObjectKind.diagram:
			return "Mermaid";
		case ViewObjectKind.table:
			return "Таблица";
		case ViewObjectKind.image:
			return "Изображение";
		case ViewObjectKind.chart:
			return "Chart.js";
		case ViewObjectKind.math:
			return "Формула";
		case ViewObjectKind.drawio:
			return "Draw.io";
		}
	}

	bool open(NativeReaderSession session, ViewObject item)
	{
		close();
		object = item;
		return refresh(session);
	}
	/// Reloads after a background job published the object. A cached
	/// diagram needs no preview raster: its vectors are painted per view.
	bool refresh(NativeReaderSession session)
	{
		if (!valid || !session.isOpen)
			return false;
		vector = session.inspectVector(object);
		painted = WindowKey.init;
		if (vector !is null)
			frame.dispose();
		return session.inspectObject(object, frame, sourceText, language,
				vector is null) && (vector !is null || frame.valid
				|| object.kind == ViewObjectKind.code);
	}

	void close()
	{
		frame.dispose();
		window.dispose();
		band.dispose();
		vector = null;
		painted = WindowKey.init;
		object = ViewObject.init;
		sourceText = language = null;
		wrap = true;
		sourceMode = false;
		codeZoom = 100;
		fit();
	}

	void fit()
	{
		zoom.fit();
		panX = panY = 0;
	}

	bool showSource()
	{
		if (!sourceText.length)
			return false;
		sourceMode = true;
		fit();
		return true;
	}

	/// Natural size in screen pixels at 100%.
	private bool natural(NativeReaderSession session, out double w, out double h) const
	{
		if (vector !is null) {
			const k = session.textPixelSize / diagramTextPx;
			w = vector.width * k;
			h = vector.height * k;
			return true;
		}
		if (!frame.valid)
			return false;
		w = frame.width;
		h = frame.height;
		return true;
	}

	/// Lays the object out in `viewport` and, for a vector diagram,
	/// paints the visible window if the view changed.
	void prepare(NativeReaderSession session, Rect viewport)
	{
		area = viewport;
		if (page == UiPage.code || session is null || !session.isOpen)
			return;
		double w, h;
		if (!natural(session, w, h))
			return;
		fitLevel = ZoomState.fitPercent(w, h, area.w, area.h);
		double scale = zoom.effective(fitLevel) / 100;
		if (vector !is null) {
			// Keep the scaled canvas addressable by the SVG renderer.
			const limit = vector.maxScale / (session.textPixelSize / diagramTextPx);
			if (scale > limit)
				scale = limit;
		}
		scaledW = w * scale;
		scaledH = h * scale;
		zoom.clampTo(scaledW, scaledH, area.w, area.h);
		if (vector is null || area.empty)
			return;
		const ww = cast(int) min(cast(double) area.w, ceil(scaledW)),
			wh = cast(int) min(cast(double) area.h, ceil(scaledH));
		const left = cast(int) max(0.0, min(scaledW - ww, floor(zoom.centerX * scaledW - ww / 2.0)));
		const top = cast(int) max(0.0, min(scaledH - wh, floor(zoom.centerY * scaledH - wh / 2.0)));
		const key = WindowKey(scale, left, top, ww, wh);
		if (key == painted && window.valid)
			return;
		// A pan at the same zoom keeps the pixels still in view: shift them
		// and paint only the uncovered bands (a half-screen step paints
		// half the window, a swipe a thin strip).
		const dx = painted.left - left, dy = painted.top - top;
		bool shift = window.valid && painted.scale == scale
			&& painted.width == ww && painted.height == wh && abs(dx) < ww && abs(dy) < wh;
		if (!window.valid || window.width != ww || window.height != wh) {
			window.dispose();
			shift = false;
			if (!window.create(ww, wh))
				return;
		}
		const began = MonoTime.currTime;
		const k = session.textPixelSize / diagramTextPx;
		bool ok;
		long repainted;
		if (shift) {
			window.scroll(dx, dy);
			// Rows uncovered by the vertical move, then columns uncovered
			// by the horizontal move within the remaining rows.
			const rowTop = dy > 0 ? 0 : wh + dy, rows = abs(dy);
			const keptTop = dy > 0 ? dy : 0, keptRows = wh - abs(dy);
			const colLeft = dx > 0 ? 0 : ww + dx, cols = abs(dx);
			ok = (!rows || paintBand(session, k * scale, left, top, 0, rowTop, ww, rows)) && (!cols || !keptRows
					|| paintBand(session, k * scale, left, top, colLeft, keptTop, cols, keptRows));
			repainted = cast(long) rows * ww + cast(long) cols * keptRows;
		} else {
			ok = session.paintVector(vector, scale * k, left, top, window);
			repainted = cast(long) ww * wh;
		}
		if (ok)
			painted = key;
		else {
			window.dispose();
			painted = WindowKey.init;
		}
		logLine!"UI_MEDIA_VECTOR zoom=%s window=%sx%s at=%s,%s canvas=%sx%s paint_us=%s ok=%s shifted=%s repainted_px=%s"(
				cast(uint)(scale * 100 + 0.5), ww, wh, left, top, cast(long) scaledW,
				cast(long) scaledH, (MonoTime.currTime - began).total!"usecs",
				cast(uint) window.valid, cast(uint) shift, repainted);
	}
	/// Paints the window band at (`x`, `y`) of `w`×`h` pixels through a
	/// band-sized surface, so only that region is rasterized.
	private bool paintBand(NativeReaderSession session, double scale, int left,
			int top, int x, int y, int w, int h)
	{
		if (!band.valid || band.width != w || band.height != h) {
			band.dispose();
			if (!band.create(w, h))
				return false;
		}
		if (!session.paintVector(vector, scale, left + x, top + y, band))
			return false;
		window.copyFrom(band, x, y);
		return true;
	}

	void fill(ref UiView view) const
	{
		view.page = page;
		view.title = title;
		view.code = sourceText;
		view.language = language;
		view.wrap = wrap;
		view.panX = panX;
		view.panY = panY;
		if (page == UiPage.code) {
			view.zoom = codeZoom;
			return;
		}
		const level = zoom.effective(fitLevel);
		view.zoom = cast(uint) max(1.0, level + 0.5);
		view.fitted = zoom.fitted;
		if (vector !is null && window.valid) {
			view.mediaSurface = &window;
			view.mediaScale = 1;
			view.mediaCenterX = view.mediaCenterY = 0.5;
		} else {
			view.mediaSurface = frame.valid ? &frame : null;
			view.mediaScale = level / 100;
			view.mediaCenterX = zoom.centerX;
			view.mediaCenterY = zoom.centerY;
		}
	}

	void pan(int dx, int dy)
	{
		if (page == UiPage.code) {
			panX = max(0, min(4096, panX - dx));
			import std.algorithm.searching : count;

			panY = max(0, min(cast(int) sourceText.count('\n'), panY - dy));
		} else
			zoom.pan(dx, dy, scaledW, scaledH, area.w, area.h);
	}

	bool command(UiAction action, size_t index = 0)
	{
		const code = page == UiPage.code;
		// Buttons move the view by half a screen; swipes follow the finger.
		const stepX = code ? 8 : max(1, area.w / 2), stepY = code ? 8 : max(1, area.h / 2);
		switch (action) {
		case UiAction.zoomIn:
			if (code)
				codeZoom = min(400u, codeZoom + 25);
			else
				zoom.zoomIn(fitLevel);
			break;
		case UiAction.zoomOut:
			if (code)
				codeZoom = max(50u, codeZoom - 25);
			else
				zoom.zoomOut(fitLevel);
			break;
		case UiAction.zoomTo:
			if (code || !index)
				return false;
			zoom.set(cast(uint) min(index, 400));
			break;
		case UiAction.fit:
			fit();
			break;
		case UiAction.wrap:
			wrap = !wrap;
			panX = 0;
			break;
		case UiAction.panLeft:
			pan(stepX, 0);
			break;
		case UiAction.panRight:
			pan(-stepX, 0);
			break;
		case UiAction.panUp:
			pan(0, stepY);
			break;
		case UiAction.panDown:
			pan(0, -stepY);
			break;
		default:
			return false;
		}
		return true;
	}
}
