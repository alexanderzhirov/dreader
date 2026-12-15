module pbengine.mathml.model;
import pbengine.dom : DocumentView, Document, NodeId;
import pbengine.mathml.fonts : MathFonts, MathFace;

enum MathError : ubyte {
	none,
	invalid,
	limit,
	allocation,
	unsupported,
	glyph,
	doesNotFit,
	paint
}

struct MathReport {
	MathError error;
	NodeId errorNode;
	uint measuredNodes, pixelSize;
	double width = 0, ascent = 0, descent = 0;
}
/// Exact raster dimensions and baseline; natural layout metrics/error remain
/// in math for diagnostics. Pixel baseline is at y=ascent.
struct MathInlineReport {
	MathReport math;
	uint width, ascent, descent;
	@property MathError error() const nothrow @nogc
	{
		return math.error;
	}
}

package enum Decoration : ubyte {
	none,
	fraction,
	radical,
	accentLine,
	accentHat,
	accentTilde,
	accentArrowRight,
	accentArrowLeft,
	accentDot,
	accentDoubleDot,
	accentBraceOver,
	accentBraceUnder
}

package struct Box {
	double width = 0, ascent = 0, descent = 0, x = 0, y = 0, ruleY = 0, ruleStart = 0;
	double inkLeft = 0, inkRight = 0;
	double tokenScaleX = 1, tokenScaleY = 1;
	double ruleWidth = 0, ruleHeight = 0, ruleThickness = 0, radicalStartX = 0;
	uint size;
	MathFace face;
	Decoration decoration;
	bool drawToken, hidden, hasInk, exactFace;
}

package struct MathContext {
	DocumentView doc;
	MathFonts* fonts;
	Box[] boxes;
	MathReport* report;
	bool inlineRaster;
	bool displayStyle = true;
nothrow @nogc:
	bool fail(MathError error, NodeId id)
	{
		report.error = error;
		report.errorNode = id;
		return false;
	}

	NodeId first(NodeId id)
	{
		return doc.node(id).firstChild;
	}

	NodeId next(NodeId id)
	{
		return doc.node(id).nextSibling;
	}
}

/// Shared owning-box placement helpers; sublayouts receive a measure callback
/// rather than cyclic imports into the main recursive dispatcher.
package alias MeasureNode = bool function(ref MathContext, NodeId, uint, uint) @nogc nothrow;
package void place(ref Box box, ref Box child, double x, double y) nothrow @nogc
{
	import std.algorithm.comparison : max;

	child.x = x;
	child.y = y;
	box.width = max(box.width, x + child.width);
	box.ascent = max(box.ascent, child.ascent - y);
	box.descent = max(box.descent, child.descent + y);
}

package uint reduced(uint size, double factor) nothrow @nogc
{
	import std.algorithm.comparison : max;

	return max(8u, cast(uint)(size * factor + 0.5));
}
