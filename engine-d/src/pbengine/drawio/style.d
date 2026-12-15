/// Bounded mxGraph style parsing; unsupported stencil/style values are
/// reported, not silently advertised as browser-compatible.
module pbengine.drawio.style;
import pbengine.drawio.buffer : trim, hex;
import pbengine.vector : bounded;
import std.algorithm.comparison : min, max;

package enum Shape : ubyte {
	rectangle,
	ellipse,
	diamond,
	triangle,
	hexagon,
	parallelogram,
	cylinder,
	swimlane,
	text,
	group,
	unknown
}

package enum Arrow : ubyte {
	none,
	block,
	classic,
	open,
	unknown
}

package enum Alignment : ubyte {
	left,
	center,
	right
}

package enum Vertical : ubyte {
	top,
	middle,
	bottom
}

package struct Color {
	ubyte gray;
	bool visible = true;
}

package struct CellStyle {
	Shape shape = Shape.rectangle;
	Color fill = Color(255, true), stroke = Color(0, true), font = Color(0, true);
	double strokeWidth = 1, fontSize = 12, opacity = 1, rotation = 0;
	double exitX = -1, exitY = -1, entryX = -1, entryY = -1, startSize = 6, endSize = 6;
	bool rounded, dashed, bold, italic, mono, html, wrap = true, orthogonal;
	bool startFill = true, endFill = true;
	Arrow startArrow = Arrow.none, endArrow = Arrow.classic;
	Alignment alignment = Alignment.center;
	Vertical vertical = Vertical.middle;
	uint unsupported;
}

package bool number(const(char)[] text, out double value) pure nothrow @nogc @safe
{
	auto s = trim(text);
	if (!s.length || s.length > 64)
		return false;
	size_t i;
	bool minus;
	if (s[0] == '-' || s[0] == '+') {
		minus = s[0] == '-';
		++i;
	}
	double n = 0;
	bool digits;
	while (i < s.length && s[i] >= '0' && s[i] <= '9') {
		n = n * 10 + s[i++] - '0';
		digits = true;
		if (n > 1e12)
			return false;
	}
	if (i < s.length && s[i] == '.') {
		++i;
		double factor = 0.1;
		while (i < s.length && s[i] >= '0' && s[i] <= '9') {
			n += (s[i++] - '0') * factor;
			factor *= 0.1;
			digits = true;
		}
	}
	if (!digits)
		return false;
	if (i < s.length && (s[i] == 'e' || s[i] == 'E')) {
		++i;
		bool neg;
		if (i < s.length && (s[i] == '+' || s[i] == '-'))
			neg = s[i++] == '-';
		uint power;
		bool exponent;
		while (i < s.length && s[i] >= '0' && s[i] <= '9') {
			power = power * 10 + cast(uint)(s[i++] - '0');
			exponent = true;
			if (power > 12)
				return false;
		}
		if (!exponent)
			return false;
		foreach (j; 0 .. power)
			n *= neg ? 0.1 : 10.0;
	}
	if (i != s.length || !bounded(n))
		return false;
	value = minus ? -n : n;
	return true;
}

private bool color(const(char)[] s, out Color c) pure nothrow @nogc @safe
{
	if (s == "none" || s == "transparent") {
		c = Color(255, false);
		return true;
	}
	if (s == "black") {
		c = Color(0, true);
		return true;
	}
	if (s == "white") {
		c = Color(255, true);
		return true;
	}
	if (s.length != 7 || s[0] != '#')
		return false;
	uint[3] rgb;
	foreach (i; 0 .. 3) {
		const a = hex(s[1 + i * 2]), b = hex(s[2 + i * 2]);
		if (a < 0 || b < 0)
			return false;
		rgb[i] = cast(uint)(a * 16 + b);
	}
	c = Color(cast(ubyte)((299 * rgb[0] + 587 * rgb[1] + 114 * rgb[2] + 500) / 1000), true);
	return true;
}

private Shape shape(const(char)[] s) pure nothrow @nogc @safe
{
	switch (s) {
	case "rectangle":
	case "rect":
	case "process":
		return Shape.rectangle;
	case "ellipse":
	case "circle":
		return Shape.ellipse;
	case "rhombus":
	case "diamond":
	case "mxgraph.flowchart.decision":
		return Shape.diamond;
	case "triangle":
		return Shape.triangle;
	case "hexagon":
		return Shape.hexagon;
	case "parallelogram":
		return Shape.parallelogram;
	case "cylinder":
	case "cylinder3":
		return Shape.cylinder;
	case "swimlane":
		return Shape.swimlane;
	case "text":
		return Shape.text;
	case "group":
		return Shape.group;
	default:
		return Shape.unknown;
	}
}

private Arrow arrow(const(char)[] s) pure nothrow @nogc @safe
{
	switch (s) {
	case "none":
		return Arrow.none;
	case "block":
	case "blockThin":
		return Arrow.block;
	case "classic":
	case "classicThin":
		return Arrow.classic;
	case "open":
	case "openThin":
		return Arrow.open;
	default:
		return Arrow.unknown;
	}
}

private bool boolean(const(char)[] s, out bool value) pure nothrow @nogc @safe
{
	if (s == "1") {
		value = true;
		return true;
	}
	if (s == "0") {
		value = false;
		return true;
	}
	return false;
}

package CellStyle parseStyle(const(char)[] source) nothrow @nogc
{
	CellStyle s;
	while (source.length) {
		size_t n;
		while (n < source.length && source[n] != ';')
			++n;
		auto term = trim(source[0 .. n]);
		source = n == source.length ? null : source[n + 1 .. $];
		if (!term.length)
			continue;
		size_t eq;
		while (eq < term.length && term[eq] != '=')
			++eq;
		if (eq == term.length) {
			s.shape = shape(term);
			if (s.shape == Shape.unknown)
				++s.unsupported;
			continue;
		}
		auto key = trim(term[0 .. eq]), v = trim(term[eq + 1 .. $]);
		double d;
		bool ok = true;
		switch (key) {
		case "shape":
			s.shape = shape(v);
			ok = s.shape != Shape.unknown;
			break;
		case "fillColor":
			ok = color(v, s.fill);
			break;
		case "strokeColor":
			ok = color(v, s.stroke);
			break;
		case "fontColor":
			ok = color(v, s.font);
			break;
		case "strokeWidth":
			ok = number(v, d) && d > 0 && d <= 100;
			if (ok)
				s.strokeWidth = d;
			break;
		case "fontSize":
			ok = number(v, d) && d >= 5 && d <= 256;
			if (ok)
				s.fontSize = d;
			break;
		case "opacity":
			ok = number(v, d) && d >= 0 && d <= 100;
			if (ok)
				s.opacity = d / 100;
			break;
		case "rotation":
			ok = number(v, d) && d >= -360 && d <= 360;
			if (ok)
				s.rotation = d;
			break;
		case "rounded":
			ok = boolean(v, s.rounded);
			break;
		case "dashed":
			ok = boolean(v, s.dashed);
			break;
		case "html":
			ok = boolean(v, s.html);
			break;
		case "fontFamily":
			s.mono = v == "monospace" || v == "Courier New" || v == "JetBrains Mono";
			break;
		case "fontStyle":
			ok = number(v, d) && d >= 0 && d <= 15;
			if (ok) {
				s.bold = (cast(uint) d & 1) != 0;
				s.italic = (cast(uint) d & 2) != 0;
				if (cast(uint) d & 12)
					++s.unsupported;
			}
			break;
		case "whiteSpace":
			s.wrap = v == "wrap";
			ok = s.wrap || v == "nowrap";
			break;
		case "align":
			if (v == "left")
				s.alignment = Alignment.left;
			else if (v == "right")
				s.alignment = Alignment.right;
			else if (v == "center")
				s.alignment = Alignment.center;
			else
				ok = false;
			break;
		case "verticalAlign":
			if (v == "top")
				s.vertical = Vertical.top;
			else if (v == "bottom")
				s.vertical = Vertical.bottom;
			else if (v == "middle")
				s.vertical = Vertical.middle;
			else
				ok = false;
			break;
		case "edgeStyle":
			s.orthogonal = v == "orthogonalEdgeStyle" || v == "elbowEdgeStyle";
			ok = s.orthogonal || v == "none" || v == "segmentEdgeStyle";
			break;
		case "startArrow":
			s.startArrow = arrow(v);
			ok = s.startArrow != Arrow.unknown;
			break;
		case "endArrow":
			s.endArrow = arrow(v);
			ok = s.endArrow != Arrow.unknown;
			break;
		case "startFill":
			ok = boolean(v, s.startFill);
			break;
		case "endFill":
			ok = boolean(v, s.endFill);
			break;
		case "startSize":
			ok = number(v, d) && d >= 0 && d <= 100;
			if (ok)
				s.startSize = d;
			break;
		case "endSize":
			ok = number(v, d) && d >= 0 && d <= 100;
			if (ok)
				s.endSize = d;
			break;
		case "exitX":
		case "exitY":
		case "entryX":
		case "entryY":
			ok = number(v, d) && d >= 0 && d <= 1;
			if (ok) {
				if (key == "exitX")
					s.exitX = d;
				else if (key == "exitY")
					s.exitY = d;
				else if (key == "entryX")
					s.entryX = d;
				else
					s.entryY = d;
			}
			break;
			// Metadata not involved in a static reading snapshot.
		case "movable":
		case "resizable":
		case "editable":
		case "connectable":
		case "deletable":
		case "orthogonalLoop":
		case "jettySize":
		case "arcSize":
		case "perimeter":
		case "aspect":
		case "glass":
			break;
		default:
			ok = false;
			break;
		}
		if (!ok)
			++s.unsupported;
	}
	if (s.shape == Shape.text || s.shape == Shape.group) {
		s.fill.visible = false;
		s.stroke.visible = false;
	}
	return s;
}
