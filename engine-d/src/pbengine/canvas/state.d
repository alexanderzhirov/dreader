// Canvas drawing state, immutable ref-counted clip coverage and bounded stack.
module pbengine.canvas.state;

import pbengine.vector : Matrix, LineCap, LineJoin;
import pbengine.canvas.gradient : GradientData;
import core.stdc.stdlib : malloc, free;

enum CanvasError : ubyte {
	none,
	invalidTarget,
	invalidArgument,
	limit,
	allocation,
	geometry,
	raster,
	font,
	unsupported
}

enum TextAlign : ubyte {
	start,
	end,
	left,
	right,
	center
}

enum TextBaseline : ubyte {
	alphabetic,
	top,
	middle,
	bottom
}

enum FontSlant : ubyte {
	normal,
	italic,
	oblique
}

struct Paint {
	ubyte shade = 0, alpha = 255;
	package GradientData* gradient;
	package nothrow @nogc void retain()
	{
		if (gradient !is null)
			gradient.retain();
	}

	package nothrow @nogc void release()
	{
		if (gradient !is null) {
			gradient.release();
			gradient = null;
		}
	}
}

enum size_t maxSavedStates = 64, maxDashEntries = 32, maxClipBytes = 32 * 1024 * 1024;

package struct ClipMask {
	uint references;
	size_t size;
	package nothrow @nogc static ClipMask* create(size_t n)
	{
		if (!n || n > size_t.max - ClipMask.sizeof)
			return null;
		auto result = cast(ClipMask*) malloc(ClipMask.sizeof + n);
		if (result is null)
			return null;
		result.references = 1;
		result.size = n;
		return result;
	}

	package nothrow @nogc void retain()
	{
		++references;
	}

	package nothrow @nogc void release()
	{
		if (!--references)
			free(&this);
	}

	package nothrow @nogc ubyte[] bytes()
	{
		return (cast(ubyte*)(&this + 1))[0 .. size];
	}
}

package struct CanvasState {
	Matrix matrix;
	Paint fill, stroke;
	double opacity = 1;
	double width = 1;
	LineCap cap = LineCap.butt;
	LineJoin join = LineJoin.miter;
	double miterLimit = 10;
	double fontSize = 10;
	uint fontWeight = 400;
	FontSlant slant;
	bool mono;
	TextAlign alignment = TextAlign.start;
	TextBaseline baseline = TextBaseline.alphabetic;
	ClipMask* clip;
	double[maxDashEntries * 2] dash;
	uint dashCount;
	double dashOffset = 0;

	package nothrow @nogc void retainReferences()
	{
		if (clip !is null)
			clip.retain();
		fill.retain();
		stroke.retain();
	}

	package nothrow @nogc void releaseReferences()
	{
		releaseClip();
		fill.release();
		stroke.release();
	}

	package nothrow @nogc void releaseClip()
	{
		if (clip !is null) {
			clip.release();
			clip = null;
		}
	}

	package nothrow @nogc const(ubyte)[] coverage()
	{
		return clip is null ? null : clip.bytes;
	}

	package pure nothrow @nogc @safe ubyte alpha(Paint paint) const
	{
		return cast(ubyte)(paint.alpha * opacity + 0.5);
	}
}
