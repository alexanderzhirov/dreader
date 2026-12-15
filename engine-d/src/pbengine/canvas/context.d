// Native local Canvas2D context over a borrowed opaque grayscale surface.
module pbengine.canvas.context;

import pbengine.canvas.state;
import pbengine.canvas.gradient : CanvasGradient;
import pbengine.canvas.paint : paintPath;
import pbengine.canvas.arcs : appendEllipse, appendArcTo;
import pbengine.canvas.dashes : dashPath;
import pbengine.canvas.text : CanvasTextMetrics, measure, paintText;
import pbengine.vector;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import core.stdc.string : memcpy;

struct Canvas2D {
	private GraySurface* surface;
	private Font* regular;
	private Font* monospace;
	private uint width, height;
	private CanvasState state;
	private CanvasState[maxSavedStates] saved;
	private size_t depth;
	private Path path;
	private CanvasError failure;

	@disable this(this);
	~this() nothrow @nogc
	{
		dispose();
	}

nothrow @nogc:
	@property CanvasError lastError() const
	{
		return failure;
	}

	@property Matrix currentTransform() const
	{
		return state.matrix;
	}

	@property size_t savedStates() const
	{
		return depth;
	}

	@property const(double)[] lineDash() const
	{
		return state.dash[0 .. state.dashCount];
	}

	@property double lineDashOffset() const
	{
		return state.dashOffset;
	}

	@property Paint fillStyle() const
	{
		return Paint(state.fill.shade, state.fill.alpha);
	}

	@property Paint strokeStyle() const
	{
		return Paint(state.stroke.shade, state.stroke.alpha);
	}

	@property const(void)* fillGradientIdentity() const
	{
		return cast(const(void)*) state.fill.gradient;
	}

	@property const(void)* strokeGradientIdentity() const
	{
		return cast(const(void)*) state.stroke.gradient;
	}

	@property double globalAlpha() const
	{
		return state.opacity;
	}

	@property double lineWidth() const
	{
		return state.width;
	}

	@property LineCap lineCap() const
	{
		return state.cap;
	}

	@property LineJoin lineJoin() const
	{
		return state.join;
	}

	@property double miterLimit() const
	{
		return state.miterLimit;
	}

	@property double fontSize() const
	{
		return state.fontSize;
	}

	@property uint fontWeight() const
	{
		return state.fontWeight;
	}

	@property FontSlant fontSlant() const
	{
		return state.slant;
	}

	@property bool isMonospace() const
	{
		return state.mono;
	}

	@property TextAlign textAlign() const
	{
		return state.alignment;
	}

	@property TextBaseline textBaseline() const
	{
		return state.baseline;
	}
	// Count distinct owned masks across the current and saved states.
	@property size_t allocatedClipBytes() const
	{
		size_t bytes = state.clip is null ? 0 : state.clip.size;
		foreach (i, ref slot; saved[0 .. depth]) {
			if (slot.clip is null || slot.clip is state.clip)
				continue;
			bool counted = false;
			foreach (ref prior; saved[0 .. i])
				if (prior.clip is slot.clip) {
					counted = true;
					break;
				}
			if (!counted)
				bytes += slot.clip.size;
		}
		return bytes;
	}

	// Surface and fonts must outlive this context and not be moved or resized
	// while attached. No allocation or implicit clear at attachment.
	bool initialize(ref GraySurface target, Font* regularFont = null, Font* monoFont = null)
	{
		dispose();
		if (!target.valid)
			return fail(CanvasError.invalidTarget);
		surface = &target;
		width = target.width;
		height = target.height;
		regular = regularFont;
		monospace = monoFont;
		return true;
	}

	void dispose()
	{
		state.releaseReferences();
		foreach (ref s; saved[0 .. depth])
			s.releaseReferences();
		depth = 0;
		state = CanvasState.init;
		path.dispose();
		surface = null;
		regular = null;
		monospace = null;
		width = height = 0;
		failure = CanvasError.none;
	}

	bool save()
	{
		if (!ready())
			return false;
		if (depth == saved.length)
			return fail(CanvasError.limit);
		saved[depth] = state;
		saved[depth].retainReferences();
		++depth;
		return true;
	}

	bool restore()
	{
		if (!ready())
			return false;
		if (!depth)
			return true;
		state.releaseReferences();
		state = saved[--depth];
		saved[depth] = CanvasState.init;
		return true;
	}

	bool setTransform(Matrix matrix)
	{
		if (!ready())
			return false;
		if (!matrix.valid)
			return fail(CanvasError.invalidArgument);
		state.matrix = matrix;
		return true;
	}

	bool resetTransform()
	{
		return setTransform(Matrix.init);
	}

	bool transform(Matrix matrix)
	{
		if (!ready())
			return false;
		if (!matrix.valid)
			return fail(CanvasError.invalidArgument);
		return setTransform(state.matrix.multiply(matrix));
	}

	bool translate(double x, double y)
	{
		return transform(Matrix.translation(x, y));
	}

	bool scale(double x, double y)
	{
		return transform(Matrix.scaling(x, y));
	}

	bool rotate(double radians)
	{
		if (!ready())
			return false;
		return bounded(radians) ? transform(rotation(radians)) : fail(CanvasError.invalidArgument);
	}

	bool setFillStyle(ubyte gray, ubyte alpha = 255)
	{
		if (!ready())
			return false;
		state.fill.release();
		state.fill = Paint(gray, alpha);
		return true;
	}

	bool setStrokeStyle(ubyte gray, ubyte alpha = 255)
	{
		if (!ready())
			return false;
		state.stroke.release();
		state.stroke = Paint(gray, alpha);
		return true;
	}

	bool createLinearGradient(double x0, double y0, double x1, double y1, ref CanvasGradient output)
	{
		if (!ready())
			return false;
		return checked(output.createLinear(x0, y0, x1, y1), CanvasError.invalidArgument);
	}

	bool createRadialGradient(double x0, double y0, double r0, double x1, double y1,
			double r1, ref CanvasGradient output)
	{
		if (!ready())
			return false;
		return checked(output.createRadial(x0, y0, r0, x1, y1, r1), CanvasError.invalidArgument);
	}

	bool createConicGradient(double angle, double x, double y, ref CanvasGradient output)
	{
		if (!ready())
			return false;
		return checked(output.createConic(angle, x, y), CanvasError.invalidArgument);
	}

	bool setFillGradient(ref CanvasGradient gradient)
	{
		if (!ready() || !gradient.valid)
			return fail(CanvasError.invalidArgument);
		gradient.data.retain();
		state.fill.release();
		state.fill.gradient = gradient.data;
		return true;
	}

	bool setStrokeGradient(ref CanvasGradient gradient)
	{
		if (!ready() || !gradient.valid)
			return fail(CanvasError.invalidArgument);
		gradient.data.retain();
		state.stroke.release();
		state.stroke.gradient = gradient.data;
		return true;
	}

	bool setGlobalAlpha(double alpha)
	{
		if (!ready())
			return false;
		if (!(alpha >= 0 && alpha <= 1))
			return fail(CanvasError.invalidArgument);
		state.opacity = alpha;
		return true;
	}

	bool setLineWidth(double w)
	{
		if (!ready())
			return false;
		if (!(w > 0 && bounded(w)))
			return fail(CanvasError.invalidArgument);
		state.width = w;
		return true;
	}

	bool setLineCap(LineCap value)
	{
		if (!ready())
			return false;
		if (value > LineCap.square)
			return fail(CanvasError.invalidArgument);
		state.cap = value;
		return true;
	}

	bool setLineJoin(LineJoin value)
	{
		if (!ready())
			return false;
		if (value > LineJoin.bevel)
			return fail(CanvasError.invalidArgument);
		state.join = value;
		return true;
	}

	bool setMiterLimit(double value)
	{
		if (!ready())
			return false;
		if (!(value > 0 && bounded(value)))
			return fail(CanvasError.invalidArgument);
		state.miterLimit = value;
		return true;
	}

	bool setLineDash(const(double)[] pattern)
	{
		if (!ready())
			return false;
		if (pattern.length > maxDashEntries)
			return fail(CanvasError.limit);
		double total = 0;
		foreach (v; pattern) {
			if (!(v >= 0 && bounded(v)))
				return fail(CanvasError.invalidArgument);
			total += v;
		}
		state.dashCount = 0;
		if (total == 0)
			return true;
		foreach (v; pattern)
			state.dash[state.dashCount++] = v;
		if (pattern.length % 2)
			foreach (v; pattern)
				state.dash[state.dashCount++] = v;
		return true;
	}

	bool setLineDashOffset(double offset)
	{
		if (!ready())
			return false;
		if (!bounded(offset))
			return fail(CanvasError.invalidArgument);
		state.dashOffset = offset;
		return true;
	}

	bool beginPath()
	{
		if (!ready())
			return false;
		path.clear();
		return true;
	}

	bool closePath()
	{
		if (!ready())
			return false;
		return path.close();
	}

	bool moveTo(double x, double y)
	{
		if (!ready())
			return false;
		return checked(path.moveTo(state.matrix.apply(Point(x, y))), CanvasError.geometry);
	}

	bool lineTo(double x, double y)
	{
		if (!ready())
			return false;
		return checked(path.lineTo(state.matrix.apply(Point(x, y))), CanvasError.geometry);
	}

	bool quadraticCurveTo(double cx, double cy, double x, double y)
	{
		if (!ready())
			return false;
		return checked(path.quadraticTo(state.matrix.apply(Point(cx, cy)),
				state.matrix.apply(Point(x, y))), CanvasError.geometry);
	}

	bool bezierCurveTo(double c1x, double c1y, double c2x, double c2y, double x, double y)
	{
		if (!ready())
			return false;
		return checked(path.cubicTo(state.matrix.apply(Point(c1x, c1y)),
				state.matrix.apply(Point(c2x, c2y)), state.matrix.apply(Point(x, y))),
				CanvasError.geometry);
	}

	bool rect(double x, double y, double w, double h)
	{
		if (!ready())
			return false;
		return checked(appendRect(path, x, y, w, h), CanvasError.geometry);
	}

	bool arc(double x, double y, double radius, double start, double end, bool anticlockwise = false)
	{
		return ellipse(x, y, radius, radius, 0, start, end, anticlockwise);
	}

	bool ellipse(double x, double y, double rx, double ry, double angle,
			double start, double end, bool anticlockwise = false)
	{
		if (!ready())
			return false;
		return checked(appendEllipse(path, state.matrix, Point(x, y), Point(rx,
				ry), angle, start, end, anticlockwise), CanvasError.geometry);
	}

	bool arcTo(double x1, double y1, double x2, double y2, double radius)
	{
		if (!ready())
			return false;
		return checked(appendArcTo(path, state.matrix, Point(x1, y1), Point(x2,
				y2), radius), CanvasError.geometry);
	}

	bool fill(FillRule rule = FillRule.nonzero)
	{
		if (!ready())
			return false;
		return paintFill(path, state.fill, rule);
	}

	bool stroke()
	{
		if (!ready())
			return false;
		return paintStroke(path);
	}

	bool fillRect(double x, double y, double w, double h)
	{
		if (!ready())
			return false;
		Path temporary;
		if (!appendRect(temporary, x, y, w, h))
			return fail(CanvasError.geometry);
		return paintFill(temporary, state.fill, FillRule.nonzero);
	}

	bool strokeRect(double x, double y, double w, double h)
	{
		if (!ready())
			return false;
		Path temporary;
		if (!appendRect(temporary, x, y, w, h))
			return fail(CanvasError.geometry);
		return paintStroke(temporary);
	}
	// Opaque e-ink target: clear to white, independent of paint and alpha.
	// Path transforms and clip coverage still apply.
	bool clearRect(double x, double y, double w, double h)
	{
		if (!ready())
			return false;
		Path temporary;
		if (!appendRect(temporary, x, y, w, h))
			return fail(CanvasError.geometry);
		return checked(fillPath(*surface, temporary, 255, 255,
				FillRule.nonzero, state.coverage), CanvasError.raster);
	}

	bool clip(FillRule rule = FillRule.nonzero)
	{
		if (!ready())
			return false;
		// Bound distinct stored masks, not just the stack depth. A save
		// shares the current clip; a new intersection allocates one mask.
		size_t retained = 0;
		foreach (i, ref slot; saved[0 .. depth]) {
			if (slot.clip is null)
				continue;
			bool counted = false;
			foreach (ref prior; saved[0 .. i])
				if (prior.clip is slot.clip) {
					counted = true;
					break;
				}
			if (!counted)
				retained += slot.clip.size;
		}
		const newSize = cast(size_t) width * height;
		if (retained > maxClipBytes || newSize > maxClipBytes - retained)
			return fail(CanvasError.limit);
		GraySurface mask;
		if (!mask.create(width, height))
			return fail(CanvasError.allocation);
		mask.clear(0);
		if (!fillPath(mask, path, 255, 255, rule, state.coverage))
			return fail(CanvasError.raster);
		auto replacement = ClipMask.create(mask.pixels.length);
		if (replacement is null)
			return fail(CanvasError.allocation);
		memcpy(replacement.bytes.ptr, mask.pixels.ptr, mask.pixels.length);
		state.releaseClip();
		state.clip = replacement;
		return true;
	}

	bool setFontSize(double size)
	{
		if (!ready())
			return false;
		if (!(size >= 1 && size <= 512))
			return fail(CanvasError.invalidArgument);
		state.fontSize = size;
		return true;
	}

	bool setFont(double size, uint weight, FontSlant slant, bool mono)
	{
		if (!ready())
			return false;
		if (!(size >= 1 && size <= 512) || !weight || weight > 1000 || slant > FontSlant.oblique)
			return fail(CanvasError.invalidArgument);
		state.fontSize = size;
		state.fontWeight = weight;
		state.slant = slant;
		state.mono = mono;
		return true;
	}

	bool setMonospace(bool value)
	{
		if (!ready())
			return false;
		state.mono = value;
		return true;
	}

	bool setTextAlign(TextAlign alignment)
	{
		if (!ready())
			return false;
		if (alignment > TextAlign.center)
			return fail(CanvasError.invalidArgument);
		state.alignment = alignment;
		return true;
	}

	bool setTextBaseline(TextBaseline baseline)
	{
		if (!ready())
			return false;
		if (baseline > TextBaseline.bottom)
			return fail(CanvasError.invalidArgument);
		state.baseline = baseline;
		return true;
	}

	bool measureText(const(char)[] text, out CanvasTextMetrics metrics)
	{
		if (!ready())
			return false;
		auto font = state.mono ? monospace : regular;
		if (font is null || !measure(*font, state, text, metrics))
			return fail(CanvasError.font);
		// Metrics are relative to the selected text alignment/baseline,
		// while the advance width itself is independent of those settings.
		double horizontal = 0, vertical = 0;
		if (state.alignment == TextAlign.center)
			horizontal = metrics.width / 2;
		else if (state.alignment == TextAlign.right || state.alignment == TextAlign.end)
			horizontal = metrics.width;
		if (state.baseline == TextBaseline.top)
			vertical = metrics.fontBoundingBoxAscent;
		else if (state.baseline == TextBaseline.middle)
			vertical = (metrics.fontBoundingBoxAscent - metrics.fontBoundingBoxDescent) / 2;
		else if (state.baseline == TextBaseline.bottom)
			vertical = -metrics.fontBoundingBoxDescent;
		metrics.actualBoundingBoxLeft += horizontal;
		metrics.actualBoundingBoxRight -= horizontal;
		metrics.actualBoundingBoxAscent -= vertical;
		metrics.actualBoundingBoxDescent += vertical;
		metrics.fontBoundingBoxAscent -= vertical;
		metrics.fontBoundingBoxDescent += vertical;
		return true;
	}

	bool fillText(const(char)[] text, double x, double y, double maxWidth = double.infinity)
	{
		if (!ready())
			return false;
		if (!Point(x, y).valid || !(maxWidth >= 0))
			return fail(CanvasError.invalidArgument);
		auto font = state.mono ? monospace : regular;
		return checked(font !is null && paintText(*surface, *font, state, text,
				Point(x, y), maxWidth), CanvasError.font);
	}

	private bool ready()
	{
		failure = CanvasError.none;
		if (surface is null || !surface.valid || surface.width != width || surface.height != height)
			return fail(CanvasError.invalidTarget);
		return true;
	}

	private bool fail(CanvasError code)
	{
		failure = code;
		return false;
	}

	private bool checked(bool result, CanvasError code)
	{
		return result ? true : fail(code);
	}

	private bool appendRect(ref Path destination, double x, double y, double w, double h)
	{
		const p0 = state.matrix.apply(Point(x, y)),
			p1 = state.matrix.apply(Point(x + w, y)), p2 = state.matrix.apply(Point(x + w,
					y + h)), p3 = state.matrix.apply(Point(x, y + h));
		if (!p0.valid || !p1.valid || !p2.valid || !p3.valid)
			return false;
		return destination.moveTo(p0) && destination.lineTo(p1)
			&& destination.lineTo(p2) && destination.lineTo(p3) && destination.close();
	}

	private bool paintFill(const ref Path source, Paint paint, FillRule rule)
	{
		return checked(paintPath(*surface, source, paint, state.matrix,
				state.opacity, rule, state.coverage), CanvasError.raster);
	}

	private bool paintStroke(const ref Path source)
	{
		// Geometry is stored in device coordinates; line styles use the
		// transform at paint time. Outline in current user space, then map
		// back to device space (supports nonuniform scale and rotation).
		Matrix inverse;
		if (!state.matrix.inverse(inverse))
			return checked(state.matrix.a * state.matrix.d - state.matrix.b * state.matrix.c == 0,
					CanvasError.geometry);
		Path user, dashed, outline, transformed;
		if (!source.transformed(inverse, user))
			return fail(CanvasError.geometry);
		const(Path)* toStroke = &user;
		if (state.dashCount) {
			if (!dashPath(user, state.dash[0 .. state.dashCount], state.dashOffset, dashed))
				return fail(CanvasError.geometry);
			toStroke = &dashed;
		}
		if (!strokeOutline(*toStroke, state.width, state.cap, state.join,
				state.miterLimit, outline) || !outline.transformed(state.matrix, transformed))
			return fail(CanvasError.geometry);
		return paintFill(transformed, state.stroke, FillRule.nonzero);
	}
}
