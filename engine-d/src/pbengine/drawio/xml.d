/// Strict local XML subset for mxGraph documents: quoted attributes, balanced
/// names, exact predefined/numeric entities, comments and XML declaration.
/// No DTD, external entities, processing of scripts, or external resources.
module pbengine.drawio.xml;
import core.exception : OutOfMemoryError;
import pbengine.dom : Document, NodeId, NodeKind, DomNamespace, DomLimits, byteEqual;
import pbengine.drawio.buffer : Bytes, maxDrawioBytes, validUtf8, white, trim, hex;

package enum XmlError : ubyte {
	none,
	syntax,
	limit,
	forbidden,
	allocation
}

package struct XmlDiagnostic {
	XmlError error;
	size_t offset;
}

private bool nameStart(char c) pure nothrow @safe
{
	return c == '_' || c == ':' || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z');
}

private bool namePart(char c) pure nothrow @safe
{
	return nameStart(c) || (c >= '0' && c <= '9') || c == '-' || c == '.';
}

private bool entity(const(char)[] s, ref Bytes out_) nothrow
{
	if (s == "amp")
		return out_.put('&');
	if (s == "lt")
		return out_.put('<');
	if (s == "gt")
		return out_.put('>');
	if (s == "quot")
		return out_.put('"');
	if (s == "apos")
		return out_.put('\'');
	if (s.length < 2 || s[0] != '#')
		return false;
	uint base = 10, cp = 0;
	size_t start = 1;
	if (s[1] == 'x') {
		base = 16;
		start = 2;
	}
	if (start == s.length)
		return false;
	foreach (c; s[start .. $]) {
		const n = hex(c);
		if (n < 0 || n >= base || cp > (0x10ffff - n) / base)
			return false;
		cp = cp * base + cast(uint) n;
	}
	if (cp < 0x20 && cp != 9 && cp != 10 && cp != 13 || cp == 0xfffe || cp == 0xffff)
		return false;
	return out_.scalar(cp);
}

private bool decode(const(char)[] s, ref Bytes out_) nothrow
{
	size_t start, i;
	while (i < s.length) {
		if (s[i] != '&') {
			++i;
			continue;
		}
		if (!out_.append(s[start .. i]))
			return false;
		const begin = ++i;
		while (i < s.length && s[i] != ';' && i - begin <= 16)
			++i;
		if (i == s.length || s[i] != ';' || !entity(s[begin .. i], out_))
			return false;
		start = ++i;
	}
	return out_.append(s[start .. $]);
}

private struct Parser {
	const(char)[] input;
	size_t at;
	Document doc;
	XmlDiagnostic* diag;
	NodeId[129] stack;
	size_t depth = 1;
	bool rootSeen, rootClosed;
nothrow:
	bool fail(XmlError e)
	{
		diag.error = e;
		diag.offset = at;
		return false;
	}

	bool starts(const(char)[] s) const
	{
		return s.length <= input.length - at && byteEqual(input[at .. at + s.length], s);
	}

	void skip()
	{
		while (at < input.length && white(input[at]))
			++at;
	}

	const(char)[] name()
	{
		const start = at;
		if (at == input.length || !nameStart(input[at]))
			return null;
		++at;
		while (at < input.length && namePart(input[at]))
			++at;
		return input[start .. at];
	}

	bool upto(const(char)[] end, out const(char)[] value)
	{
		const start = at;
		while (at < input.length && !starts(end))
			++at;
		if (at == input.length)
			return false;
		value = input[start .. at];
		at += end.length;
		return true;
	}

	bool text()
	{
		const start = at;
		while (at < input.length && input[at] != '<')
			++at;
		auto raw = input[start .. at];
		if (depth == 1)
			return !trim(raw).length || fail(XmlError.syntax);
		Bytes decoded;
		if (!decode(raw, decoded))
			return fail(XmlError.syntax);
		NodeId id;
		return doc.appendNode(NodeKind.text, stack[depth - 1], "", decoded.text,
				id) || fail(XmlError.allocation);
	}

	bool tag()
	{
		if (starts("<!--")) {
			at += 4;
			const(char)[] ignored;
			if (!upto("-->", ignored))
				return fail(XmlError.syntax);
			foreach (i; 0 .. ignored.length)
				if (i + 1 < ignored.length && ignored[i .. i + 2] == "--")
					return fail(XmlError.syntax);
			return true;
		}
		if (starts("<![CDATA[")) {
			if (depth == 1)
				return fail(XmlError.syntax);
			at += 9;
			const(char)[] value;
			NodeId id;
			return upto("]]>", value) && doc.appendNode(NodeKind.text,
					stack[depth - 1], "", value, id) || fail(XmlError.syntax);
		}
		if (starts("<?xml") && !rootSeen && depth == 1) {
			at += 5;
			const(char)[] ignored;
			return upto("?>", ignored) || fail(XmlError.syntax);
		}
		if (starts("<!") || starts("<?"))
			return fail(XmlError.forbidden);
		++at;
		if (at < input.length && input[at] == '/') {
			++at;
			auto n = name();
			skip();
			if (depth <= 1 || !n.length || at == input.length || input[at] != '>'
					|| !byteEqual(doc.name(stack[depth - 1]), n))
				return fail(XmlError.syntax);
			++at;
			--depth;
			if (depth == 1)
				rootClosed = true;
			return true;
		}
		auto n = name();
		if (!n.length || n.length > 256 || rootClosed)
			return fail(XmlError.syntax);
		if (depth >= stack.length)
			return fail(XmlError.limit);
		NodeId id;
		if (!doc.createNode(NodeKind.element, DomNamespace.none, n, "", id)
				|| !doc.appendChild(stack[depth - 1], id))
			return fail(XmlError.allocation);
		if (depth == 1)
			rootSeen = true;
		while (at < input.length) {
			const boundary = at;
			skip();
			if (starts("/>")) {
				at += 2;
				if (depth == 1)
					rootClosed = true;
				return true;
			}
			if (starts(">")) {
				++at;
				stack[depth++] = id;
				return true;
			}
			if (boundary == at)
				return fail(XmlError.syntax);
			auto key = name();
			if (!key.length || key.length > 256)
				return fail(XmlError.syntax);
			skip();
			if (at == input.length || input[at++] != '=')
				return fail(XmlError.syntax);
			skip();
			if (at == input.length || !(input[at] == '"' || input[at] == '\''))
				return fail(XmlError.syntax);
			const quote = input[at++], start = at;
			while (at < input.length && input[at] != quote) {
				if (input[at] == '<')
					return fail(XmlError.syntax);
				++at;
			}
			if (at == input.length)
				return fail(XmlError.syntax);
			Bytes decoded;
			if (!decode(input[start .. at], decoded))
				return fail(XmlError.syntax);
			++at;
			const(char)[] old;
			if (doc.getAttribute(id, key, old) || !doc.appendAttribute(id, key, decoded.text))
				return fail(XmlError.syntax);
		}
		return fail(XmlError.syntax);
	}

	bool run()
	{
		stack[0] = doc.root;
		while (at < input.length) {
			if (input[at] == '<') {
				if (!tag())
					return false;
			} else if (!text())
				return false;
		}
		return rootSeen && rootClosed && depth == 1 || fail(XmlError.syntax);
	}
}

package bool parseXml(const(char)[] source, ref Document output, out XmlDiagnostic diagnostic) nothrow
{
	if (!source.length || source.length > maxDrawioBytes) {
		diagnostic.error = XmlError.limit;
		return false;
	}
	if (source.length >= 3 && source[0 .. 3] == "\xEF\xBB\xBF")
		source = source[3 .. $];
	if (!validUtf8(source)) {
		diagnostic.error = XmlError.syntax;
		return false;
	}
	Document doc;
	try
		doc = new Document;
	catch (OutOfMemoryError) {
		diagnostic.error = XmlError.allocation;
		return false;
	}
	DomLimits limits;
	limits.maxNodes = 32768;
	limits.maxAttributes = 65536;
	limits.maxStringBytes = 8 * 1024 * 1024;
	if (!doc.initialize(limits)) {
		diagnostic.error = XmlError.allocation;
		return false;
	}
	Parser parser;
	parser.input = source;
	parser.doc = doc;
	parser.diag = &diagnostic;
	if (!parser.run())
		return false;
	output = doc;
	return true;
}
