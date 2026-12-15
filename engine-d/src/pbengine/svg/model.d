module pbengine.svg.model;
import pbengine.dom : NodeId;
import pbengine.css : CssDiagnostic;
import pbengine.vector : Point, Matrix;
import std.algorithm.comparison : min, max;
import core.stdc.math : isfinite;

struct SvgViewport {
	double x = 0, y = 0, width = 0, height = 0;
}

struct SvgBounds {
	double x = 0, y = 0, width = 0, height = 0;
}

enum SvgError : ubyte {
	none,
	invalid,
	syntax,
	limit,
	allocation,
	css,
	font,
	raster
}

struct SvgResult {
	SvgError error;
	NodeId errorNode;
	CssDiagnostic css;
	size_t geometry, glyphs, markers, shadows, unsupportedElements, unsupportedProperties,
		unsupportedValues, skippedCssRules, skippedInlineDeclarations;
	NodeId firstUnsupportedNode;
	char[64] firstUnsupported = 0;
}

package struct BoundsBuilder {
	double left = 0, top = 0, right = 0, bottom = 0;
	bool hasPoint;
nothrow @nogc:
	bool add(Point p)
	{
		if (!isfinite(p.x) || !isfinite(p.y))
			return false;
		if (hasPoint) {
			left = min(left, p.x);
			right = max(right, p.x);
			top = min(top, p.y);
			bottom = max(bottom, p.y);
		} else {
			left = right = p.x;
			top = bottom = p.y;
			hasPoint = true;
		}
		return true;
	}

	bool rect(Matrix m, double x, double y, double w, double h)
	{
		return add(m.apply(Point(x, y))) && add(m.apply(Point(x + w, y)))
			&& add(m.apply(Point(x, y + h))) && add(m.apply(Point(x + w, y + h)));
	}

	SvgBounds result() const
	{
		return hasPoint ? SvgBounds(left, top, right - left, bottom - top) : SvgBounds.init;
	}
}

package void unsupported(ref SvgResult result, NodeId id, const(char)[] name,
		bool element = false, bool value = false) nothrow @nogc
{
	if (element)
		++result.unsupportedElements;
	else if (value)
		++result.unsupportedValues;
	else
		++result.unsupportedProperties;
	if (!result.firstUnsupportedNode) {
		result.firstUnsupportedNode = id;
		foreach (i, c; name[0 .. min(name.length, result.firstUnsupported.length - 1)])
			result.firstUnsupported[i] = c;
	}
}
