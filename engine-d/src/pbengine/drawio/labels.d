/// HTML labels are parsed as inert fragments, reduced to readable text and
/// simple weight/slant. No resource loading, links or scripts.
module pbengine.drawio.labels;
import pbengine.dom : Document, NodeId, NodeKind, asciiEqual;
import pbengine.html : parseHtml, HtmlDiagnostic, HtmlLimits;
import pbengine.drawio.buffer : Bytes, white, trim;
import pbengine.drawio.graph : Rect;
import pbengine.drawio.style : CellStyle, Alignment, Vertical;
import pbengine.canvas : Canvas2D, CanvasTextMetrics, TextAlign, TextBaseline, FontSlant;
import pbengine.vector : Point;
import std.algorithm.comparison : min, max;

private bool collect(const Document doc, NodeId id, ref Bytes out_, ref bool bold,
		ref bool italic, uint depth = 0) nothrow
{
	if (depth > 64)
		return false;
	auto n = doc.node(id);
	if (n.kind == NodeKind.text)
		return out_.append(doc.text(id));
	auto tag = doc.name(id);
	if (tag == "script" || tag == "style" || tag == "head")
		return true;
	if (tag == "br")
		return out_.put('\n');
	if (tag == "b" || tag == "strong")
		bold = true;
	if (tag == "i" || tag == "em")
		italic = true;
	const paragraph = tag == "div" || tag == "p";
	if (paragraph && out_.used && out_.text[$ - 1] != '\n' && !out_.put('\n'))
		return false;
	for (NodeId ch = n.firstChild; ch; ch = doc.node(ch).nextSibling)
		if (!collect(doc, ch, out_, bold, italic, depth + 1))
			return false;
	if (paragraph && out_.used && out_.text[$ - 1] != '\n')
		return out_.put('\n');
	return true;
}

private bool textWidth(ref Canvas2D c, const(char)[] s, out double width) nothrow
{
	CanvasTextMetrics m;
	if (!c.measureText(s, m))
		return false;
	width = m.width;
	return true;
}

private struct Lines {
	Bytes storage;
	size_t[128] starts, ends;
	uint count;
	bool line(const(char)[] s) nothrow
	{
		if (count == starts.length)
			return false;
		starts[count] = storage.used;
		if (!storage.append(s))
			return false;
		ends[count] = storage.used;
		++count;
		return true;
	}

	const(char)[] text(uint i) const nothrow
	{
		return storage.text[starts[i] .. ends[i]];
	}
}

private bool wrapLines(ref Canvas2D c, const(char)[] text, double width, bool wrap, ref Lines lines) nothrow
{
	while (text.length) {
		size_t newline;
		while (newline < text.length && text[newline] != '\n')
			++newline;
		auto para = trim(text[0 .. newline]);
		text = newline == text.length ? null : text[newline + 1 .. $];
		if (!wrap || !para.length) {
			if (!lines.line(para))
				return false;
			continue;
		}
		size_t start = 0, at = 0, previous = 0;
		while (at < para.length) {
			while (at < para.length && !white(para[at]))
				++at;
			double measured;
			if (!textWidth(c, para[start .. at], measured))
				return false;
			if (measured > width && previous > start) {
				if (!lines.line(para[start .. previous]))
					return false;
				start = previous;
				while (start < para.length && white(para[start]))
					++start;
			}
			previous = at;
			while (at < para.length && white(para[at]))
				++at;
		}
		if (start < para.length && !lines.line(trim(para[start .. $])))
			return false;
	}
	return true;
}

package bool paintLabel(ref Canvas2D c, const(char)[] source,
		const ref CellStyle style, Rect box, double scale, double offsetX, double offsetY) nothrow
{
	if (!source.length || !style.font.visible)
		return true;
	bool bold = style.bold, italic = style.italic;
	Bytes plain;
	if (style.html) {
		Document doc;
		scope (exit)
			doc = null;
		HtmlLimits limits;
		limits.maxInputBytes = 32 * 1024;
		limits.dom.maxNodes = 4096;
		limits.dom.maxAttributes = 8192;
		HtmlDiagnostic issue;
		if (!parseHtml(source, doc, issue, limits) || !collect(doc, doc.root, plain, bold, italic))
			return false;
	} else if (!plain.append(source))
		return false;
	auto text = trim(plain.text);
	if (!text.length)
		return true;
	if (!c.save())
		return false;
	scope (exit)
		c.restore();
	const r = Rect(box.x * scale + offsetX, box.y * scale + offsetY, box.w * scale, box.h * scale);
	const center = r.center;
	if (!c.resetTransform())
		return false;
	if (style.rotation != 0 && (!c.translate(center.x, center.y)
			|| !c.rotate(style.rotation * 3.141592653589793 / 180)
			|| !c.translate(-center.x, -center.y)))
		return false;
	const size = max(5.0, min(512.0, style.fontSize * scale));
	if (!c.setFont(size, bold ? 700u : 400u, italic ? FontSlant.italic
			: FontSlant.normal, style.mono) || !c.setFillStyle(style.font.gray)
			|| !c.setGlobalAlpha(style.opacity) || !c.setTextBaseline(TextBaseline.middle))
		return false;
	const pad = max(2.0, min(8.0, 3 * scale)), width = max(1.0, r.w - 2 * pad);
	Lines lines;
	if (!wrapLines(c, text, width, style.wrap, lines) || !lines.count)
		return false;
	const lineHeight = size * 1.2;
	const count = min(lines.count, max(1u, cast(uint) max(1.0, (r.h - 2 * pad) / lineHeight)));
	double x = center.x, y = center.y - (count - 1) * lineHeight / 2;
	TextAlign alignment = TextAlign.center;
	if (style.alignment == Alignment.left) {
		alignment = TextAlign.left;
		x = r.x + pad;
	} else if (style.alignment == Alignment.right) {
		alignment = TextAlign.right;
		x = r.x + r.w - pad;
	}
	if (style.vertical == Vertical.top)
		y = r.y + pad + lineHeight / 2;
	else if (style.vertical == Vertical.bottom)
		y = r.y + r.h - pad - (count - .5) * lineHeight;
	if (!c.setTextAlign(alignment) || !c.beginPath() || !c.rect(r.x, r.y, r.w, r.h) || !c.clip())
		return false;
	foreach (i; 0 .. count)
		if (!c.fillText(lines.text(i), x, y + i * lineHeight, width))
			return false;
	return true;
}
