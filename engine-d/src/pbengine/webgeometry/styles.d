/// Live CSS author sheets from the same local DOM tree. The content hash
/// avoids reparsing Mermaid's generated stylesheet for every measurement.
module pbengine.webgeometry.styles;

import pbengine.dom : Document, NodeId, NodeKind, asciiEqual;
import pbengine.css : StyleSheet, CssDiagnostic, LocalCssReport, parseLocalStylesheet;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcpy;

struct DocumentStyles {
	StyleSheet sheet;
	LocalCssReport report;
	CssDiagnostic diagnostic;
	private ulong fingerprint;
	private size_t oldSize;
	private bool ready;
	size_t updates;
	@disable this(this);

	private bool collect(const Document doc, char* bytes, out size_t size, out ulong hash) nothrow
	{
		hash = 0xcbf29ce484222325UL;
		size = 0;
		for (NodeId id = doc.root; id; id = doc.nextInTree(id)) {
			auto node = doc.node(id);
			if (node is null || node.kind != NodeKind.element || !asciiEqual(doc.name(id), "style"))
				continue;
			for (NodeId child = node.firstChild; child; child = doc.node(child).nextSibling) {
				auto entry = doc.node(child);
				if (entry.kind != NodeKind.text)
					continue;
				auto text = doc.text(child);
				if (size >= 1024 * 1024 || text.length >= 1024 * 1024 - size)
					return false;
				foreach (c; text) {
					hash ^= cast(ubyte) c;
					hash *= 0x100000001b3UL;
				}
				hash ^= 10;
				hash *= 0x100000001b3UL;
				if (bytes !is null) {
					if (text.length)
						memcpy(bytes + size, text.ptr, text.length);
					bytes[size + text.length] = '\n';
				}
				size += text.length + 1;
			}
		}
		return true;
	}

	bool refresh(const Document doc) nothrow
	{
		size_t length;
		ulong hash;
		if (!collect(doc, null, length, hash))
			return false;
		if (ready && hash == fingerprint && length == oldSize)
			return true;
		auto bytes = cast(char*) malloc(length ? length : 1);
		if (bytes is null)
			return false;
		scope (exit)
			free(bytes);
		if (!collect(doc, bytes, length, hash)
				|| !parseLocalStylesheet(bytes[0 .. length], sheet, diagnostic, report))
			return false;
		ready = true;
		fingerprint = hash;
		oldSize = length;
		++updates;
		return true;
	}
}
