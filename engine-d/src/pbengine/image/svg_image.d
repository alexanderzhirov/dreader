// Local static SVG input. Probe only the opening root element; full bounded
// native DOM parse/rasterization is performed after viewport intersection.
module pbengine.image.svg_image;

import pbengine.image.model;
import pbengine.dom : Document, NodeId, DomNamespace, NodeKind, byteEqual;
import pbengine.html : parseHtml, HtmlDiagnostic, HtmlLimits, HtmlError;
import pbengine.svg : SvgBounds, SvgViewport, SvgResult, SvgError, readSvgViewBox, renderSvg;
import pbengine.css : StyleSheet;
import pbengine.surface : GraySurface;
import pbengine.font : Font;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcpy;
import core.stdc.stdio : snprintf;
import std.math : ceil, isFinite;

private bool fail(out ImageError error, ImageError value) pure nothrow @safe
{
	error = value;
	return false;
}

private bool whitespace(char c) pure nothrow @safe
{
	return c == ' ' || c == '\t' || c == '\r' || c == '\n';
}

private bool starts(const(char)[] data, size_t at, const(char)[] token) pure nothrow @safe
{
	return at <= data.length && token.length <= data.length - at
		&& byteEqual(data[at .. at + token.length], token);
}

private bool possiblePrefix(const(char)[] data, size_t at, const(char)[] token) pure nothrow @safe
{
	return at <= data.length && data.length - at < token.length
		&& byteEqual(data[at .. $], token[0 .. data.length - at]);
}

private bool skipUntil(const(char)[] data, ref size_t at, const(char)[] end) pure nothrow @safe
{
	while (at < data.length) {
		if (starts(data, at, end)) {
			at += end.length;
			return true;
		}
		++at;
	}
	return false;
}

// Permit XML declaration and comments; do not process DTDs, entities,
// processing instructions, or any external resource declarations.
private bool locate(const(char)[] input, out size_t root, out size_t tagEnd, out ImageError error) pure nothrow @safe
{
	size_t at;
	enum bom = "\xef\xbb\xbf";
	if (starts(input, 0, bom))
		at = bom.length;
	else if (input.length && possiblePrefix(input, 0, bom))
		return fail(error, ImageError.needMore);
	bool declaration;
	while (true) {
		while (at < input.length && whitespace(input[at]))
			++at;
		if (at == input.length)
			return fail(error, ImageError.needMore);
		if (starts(input, at, "<!--")) {
			at += 4;
			if (!skipUntil(input, at, "-->"))
				return fail(error, ImageError.needMore);
			continue;
		}
		if (starts(input, at, "<?xml") && !declaration) {
			// XML declaration must be followed by whitespace, not an
			// arbitrary PI whose target merely starts with xml.
			if (at + 5 == input.length)
				return fail(error, ImageError.needMore);
			if (!whitespace(input[at + 5]))
				return fail(error, ImageError.unsupported);
			declaration = true;
			at += 5;
			if (!skipUntil(input, at, "?>"))
				return fail(error, ImageError.needMore);
			continue;
		}
		if (possiblePrefix(input, at, "<!--") || (!declaration
				&& possiblePrefix(input, at, "<?xml")))
			return fail(error, ImageError.needMore);
		break;
	}
	if (!starts(input, at, "<svg")) {
		return fail(error, possiblePrefix(input, at, "<svg")
				? ImageError.needMore : ImageError.unsupported);
	}
	if (at + 4 == input.length)
		return fail(error, ImageError.needMore);
	const boundary = input[at + 4];
	if (!whitespace(boundary) && boundary != '>' && boundary != '/')
		return fail(error, ImageError.unsupported);
	root = at;
	at += 4;
	char quote = 0;
	while (at < input.length) {
		const c = input[at++];
		if (quote) {
			if (c == quote)
				quote = 0;
			continue;
		}
		if (c == '\"' || c == '\'') {
			quote = c;
			continue;
		}
		if (c == '>') {
			tagEnd = at;
			return true;
		}
	}
	return fail(error, ImageError.needMore);
}

private enum LengthKind : ubyte {
	missing,
	absolute,
	relative,
	invalid
}

private LengthKind dimension(const(char)[] value, out double number) nothrow
{
	while (value.length && whitespace(value[0]))
		value = value[1 .. $];
	while (value.length && whitespace(value[$ - 1]))
		value = value[0 .. $ - 1];
	if (!value.length)
		return LengthKind.missing;
	if (value.length > 128)
		return LengthKind.invalid;
	size_t at;
	if (value[at] == '+')
		++at;
	bool hasDigit;
	double part = 0, divisor = 1;
	while (at < value.length && value[at] >= '0' && value[at] <= '9') {
		hasDigit = true;
		part = part * 10 + value[at++] - '0';
		if (part > 1e12)
			return LengthKind.invalid;
	}
	if (at < value.length && value[at] == '.') {
		++at;
		while (at < value.length && value[at] >= '0' && value[at] <= '9') {
			hasDigit = true;
			divisor *= 10;
			part += (value[at++] - '0') / divisor;
			if (!isFinite(divisor))
				return LengthKind.invalid;
		}
	}
	if (!hasDigit)
		return LengthKind.invalid;
	if (at < value.length && (value[at] == 'e' || value[at] == 'E')
			&& at + 1 < value.length && (value[at + 1] == '+'
				|| value[at + 1] == '-' || (value[at + 1] >= '0' && value[at + 1] <= '9'))) {
		++at;
		bool negative;
		if (value[at] == '+' || value[at] == '-') {
			negative = value[at] == '-';
			++at;
		}
		uint exponent;
		bool digit;
		while (at < value.length && value[at] >= '0' && value[at] <= '9') {
			digit = true;
			exponent = exponent * 10 + cast(uint)(value[at++] - '0');
			if (exponent > 12)
				return LengthKind.invalid;
		}
		if (!digit)
			return LengthKind.invalid;
		foreach (_; 0 .. exponent)
			part = negative ? part / 10 : part * 10;
	}
	if (!isFinite(part) || part <= 0)
		return LengthKind.invalid;
	const unit = value[at .. $];
	if (unit.length == 0 || byteEqual(unit, "px"))
		number = part;
	else if (byteEqual(unit, "%") || byteEqual(unit, "em") || byteEqual(unit,
			"ex") || byteEqual(unit, "rem") || byteEqual(unit, "vw") || byteEqual(unit, "vh"))
		return LengthKind.relative;
	else if (byteEqual(unit, "in"))
		number = part * 96;
	else if (byteEqual(unit, "cm"))
		number = part * (96.0 / 2.54);
	else if (byteEqual(unit, "mm"))
		number = part * (96.0 / 25.4);
	else if (byteEqual(unit, "pt"))
		number = part * (96.0 / 72.0);
	else if (byteEqual(unit, "pc"))
		number = part * 16;
	else
		return LengthKind.invalid;
	return isFinite(number) && number > 0 ? LengthKind.absolute : LengthKind.invalid;
}

private struct Intrinsic {
	double width = 0, height = 0;
	bool hasView;
}

private bool intrinsic(const Document doc, NodeId root, out Intrinsic answer, out ImageError error) nothrow
{
	auto n = doc.node(root);
	if (n is null || n.kind != NodeKind.element || n.namespaceId != DomNamespace.svg)
		return fail(error, ImageError.invalid);
	const namespace = doc.attribute(root, "xmlns");
	if (namespace.length && !byteEqual(namespace, "http://www.w3.org/2000/svg"))
		return fail(error, ImageError.unsupported);
	SvgBounds view;
	if (!readSvgViewBox(doc, root, view, answer.hasView))
		return fail(error, ImageError.invalid);
	auto wk = dimension(doc.attribute(root, "width"), answer.width);
	auto hk = dimension(doc.attribute(root, "height"), answer.height);
	if (wk == LengthKind.invalid || hk == LengthKind.invalid)
		return fail(error, ImageError.invalid);
	if (wk != LengthKind.absolute || hk != LengthKind.absolute) {
		if (!answer.hasView)
			return fail(error, ImageError.unsupported);
		if (wk == LengthKind.absolute)
			answer.height = answer.width * view.height / view.width;
		else if (hk == LengthKind.absolute)
			answer.width = answer.height * view.width / view.height;
		else {
			answer.width = view.width;
			answer.height = view.height;
		}
	}
	if (!isFinite(answer.width) || !isFinite(answer.height) || answer.width <= 0
			|| answer.height <= 0)
		return fail(error, ImageError.invalid);
	if (answer.width > maxSvgIntrinsicDimension || answer.height > maxSvgIntrinsicDimension)
		return fail(error, ImageError.limit);
	return true;
}

private ImageError parseError(HtmlError value) pure nothrow @safe
{
	if (value == HtmlError.allocation)
		return ImageError.allocation;
	if (value == HtmlError.inputLimit || value == HtmlError.nodeLimit
			|| value == HtmlError.attributeLimit
			|| value == HtmlError.stringLimit || value == HtmlError.depthLimit)
		return ImageError.limit;
	if (value == HtmlError.unsupportedDeclaration)
		return ImageError.unsupported;
	return ImageError.invalid;
}

package bool probeSvg(const(ubyte)[] data, out ImageInfo info, out ImageError error) nothrow
{
	auto bytes = cast(const(char)[]) data;
	size_t start, end;
	if (!locate(bytes, start, end, error))
		return false;
	if (end - start > maxImageProbeBytes)
		return fail(error, ImageError.limit);
	auto opening = bytes[start .. end];
	const selfClosing = opening.length >= 2 && opening[$ - 2] == '/';
	enum suffix = "</svg>";
	const total = opening.length + (selfClosing ? 0 : suffix.length);
	auto tag = cast(char*) malloc(total);
	if (tag is null)
		return fail(error, ImageError.allocation);
	scope (exit)
		free(tag);
	memcpy(tag, opening.ptr, opening.length);
	if (!selfClosing)
		memcpy(tag + opening.length, suffix.ptr, suffix.length);
	Document doc;
	scope (exit)
		doc = null;
	HtmlDiagnostic issue;
	HtmlLimits limits;
	limits.maxInputBytes = maxImageProbeBytes + suffix.length;
	limits.dom.maxNodes = 4;
	limits.dom.maxAttributes = 512;
	limits.dom.maxStringBytes = maxImageProbeBytes;
	if (!parseHtml(tag[0 .. total], doc, issue, limits))
		return fail(error, parseError(issue.error));
	if (issue.duplicateAttributes || issue.missingAttributeSpaces
			|| issue.invalidNumericEntities || issue.unknownEntities)
		return fail(error, ImageError.invalid);
	Intrinsic size;
	if (!intrinsic(doc, doc.firstElementByTag("svg"), size, error))
		return false;
	info = ImageInfo(ImageKind.svg, cast(uint) ceil(size.width), cast(uint) ceil(size.height));
	return true;
}

package bool decodeSvg(const(ubyte)[] data, uint width, uint height, ref Font font,
		ref GraySurface output, ref ImageReport report) nothrow
{
	output.dispose();
	if (data.length > maxSvgImageBytes)
		return fail(report.error, ImageError.limit);
	const bytes = cast(const(char)[]) data;
	size_t start, end;
	if (!locate(bytes, start, end, report.error))
		return false;
	Document doc;
	scope (exit)
		doc = null;
	HtmlLimits limits;
	limits.maxInputBytes = maxSvgImageBytes;
	limits.maxDepth = 128;
	limits.dom.maxNodes = 16384;
	limits.dom.maxAttributes = 65536;
	limits.dom.maxStringBytes = maxSvgImageBytes;
	HtmlDiagnostic issue;
	if (!parseHtml(bytes[start .. $], doc, issue, limits))
		return fail(report.error, parseError(issue.error));
	if (issue.implicitClosures || issue.unmatchedCloseTags || issue.unclosedElements || issue.duplicateAttributes
			|| issue.missingAttributeSpaces || issue.invalidNumericEntities || issue
				.unknownEntities)
		return fail(report.error, ImageError.invalid);
	const id = doc.firstElementByTag("svg");
	Intrinsic size;
	if (!intrinsic(doc, id, size, report.error))
		return false;
	auto top = doc.node(doc.root);
	if (top is null || doc.node(id).parent != doc.root)
		return fail(report.error, ImageError.invalid);
	for (NodeId child = top.firstChild; child; child = doc.node(child).nextSibling) {
		const n = doc.node(child);
		if (child == id || n.kind == NodeKind.comment)
			continue;
		if (n.kind != NodeKind.text)
			return fail(report.error, ImageError.invalid);
		foreach (ch; doc.text(child))
			if (!whitespace(ch))
				return fail(report.error, ImageError.invalid);
	}
	for (NodeId child = id; child; child = doc.nextInTree(child))
		if (doc.node(child).kind == NodeKind.doctype)
			return fail(report.error, ImageError.unsupported);
	// SVG without a viewBox uses intrinsic CSS pixel coordinates. Add the
	// equivalent local viewBox solely for correctly scaling that image.
	if (!size.hasView) {
		char[128] view;
		const n = snprintf(view.ptr, view.length, "0 0 %.12g %.12g", size.width, size.height);
		if (n <= 0 || n >= view.length || !doc.setAttribute(id, "viewBox", view[0 .. n]))
			return fail(report.error, ImageError.allocation);
	}
	if (!output.create(width, height))
		return fail(report.error, ImageError.allocation);
	bool success;
	scope (exit)
		if (!success)
			output.dispose();
	StyleSheet author;
	scope (exit)
		author = null;
	if (!renderSvg(doc, id, author, output, font, SvgViewport(0, 0, width,
			height), report.svg, true))
		return fail(report.error, report.svg.error == SvgError.allocation
				? ImageError.allocation : ImageError.decode);
	report.partial = report.svg.unsupportedElements || report.svg.unsupportedProperties
		|| report.svg.unsupportedValues || report.svg.skippedCssRules
		|| report.svg.skippedInlineDeclarations;
	if (report.partial && !report.svg.geometry && !report.svg.glyphs && !report.svg.markers)
		return fail(report.error, ImageError.unsupported);
	report.info = ImageInfo(ImageKind.svg, cast(uint) ceil(size.width),
			cast(uint) ceil(size.height));
	success = true;
	return true;
}
