/// A conservative performance hint, not a Mermaid parser. Recognize an
/// unambiguous explicit ELK layout in simple frontmatter. All other or
/// ambiguous inputs retain the ordinary policy and are rendered unchanged
/// by the real upstream library, including directives and full YAML.
module reader.native_diagrams.gc_hint;

private const(char)[] nextLine(const(char)[] text, ref size_t offset) pure nothrow @nogc
{
	const start = offset;
	while (offset < text.length && text[offset] != '\n')
		++offset;
	auto line = text[start .. offset];
	if (offset < text.length)
		++offset;
	if (line.length && line[$ - 1] == '\r')
		line = line[0 .. $ - 1];
	return line;
}

private const(char)[] trimRight(const(char)[] line) pure nothrow @nogc
{
	while (line.length && (line[$ - 1] == ' ' || line[$ - 1] == '\t'))
		line = line[0 .. $ - 1];
	return line;
}

private bool begins(const(char)[] text, const(char)[] prefix) pure nothrow @nogc
{
	return text.length >= prefix.length && text[0 .. prefix.length] == prefix;
}

/// The small subset here deliberately rejects aliases, quoted keys,
/// duplicate layout/config keys or ambiguous declarations. It never rejects the
/// diagram itself or supplies an altered source to the worker.
bool explicitElkLayout(const(char)[] source) pure nothrow @nogc
{
	enum maxFrontmatterBytes = 64 * 1024;
	size_t offset;
	const front = source[0 .. $ < maxFrontmatterBytes ? $ : maxFrontmatterBytes];
	if (nextLine(front, offset) != "---")
		return false;
	bool seenConfig, inConfig, seenLayout, elk;
	size_t directIndent;
	while (offset < source.length && offset < maxFrontmatterBytes) {
		// Bound the amount of foreground work even for an unterminated
		// or unusually large frontmatter line.
		const rawLine = nextLine(front, offset);
		if (offset == maxFrontmatterBytes && source.length > maxFrontmatterBytes)
			return false;
		auto line = trimRight(rawLine);
		if (line == "---") {
			if (rawLine != "---")
				return false;
			if (!seenConfig || !seenLayout || !elk)
				return false;
			// A later init directive may override layout; do not guess.
			foreach (i; offset .. source.length)
				if (source.length - i >= 3 && source[i .. i + 3] == "%%{")
					return false;
			return true;
		}
		size_t indent;
		while (indent < line.length && line[indent] == ' ')
			++indent;
		auto content = line[indent .. $];
		if (!content.length || content[0] == '#')
			continue;
		if (content[0] == '\t')
			return false;
		if (!indent) {
			inConfig = false;
			if (begins(content, "config:")) {
				if (seenConfig || content != "config:")
					return false;
				seenConfig = inConfig = true;
			} else if (!begins(content, "title:"))
				return false;
			continue;
		}
		if (!inConfig)
			return false;
		if (!directIndent)
			directIndent = indent;
		if (indent < directIndent)
			return false;
		if (indent > directIndent)
			continue;
		size_t colon;
		while (colon < content.length && content[colon] != ':') {
			const c = content[colon++];
			if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0'
					&& c <= '9') || c == '_' || c == '-'))
				return false;
		}
		if (!colon || colon == content.length)
			return false;
		if (content[0 .. colon] != "layout")
			continue;
		if (seenLayout)
			return false;
		seenLayout = true;
		auto value = content[colon + 1 .. $];
		while (value.length && value[0] == ' ')
			value = value[1 .. $];
		elk = value == "elk" || value == "'elk'" || value == "\"elk\"";
	}
	return false;
}

unittest {
	assert(explicitElkLayout("---\nconfig:\n  layout: elk\n---\nflowchart LR\nA-->B"));
	assert(explicitElkLayout(
			"---\r\ntitle: Diagram\r\nconfig:\r\n    layout: 'elk'\r\n---\r\nflowchart TD\r\nA-->B"));
	assert(explicitElkLayout(
			"---\nconfig:\n  flowchart:\n    curve: linear\n  layout: \"elk\"\n---\nA-->B"));
	assert(!explicitElkLayout("flowchart TD\nA[\"layout: elk\"]-->B"));
	assert(!explicitElkLayout("---\nconfig:\n  flowchart:\n    layout: elk\n---\nA-->B"));
	assert(!explicitElkLayout("---\nconfig:\n  layout: elk\n  layout: dagre\n---\nA-->B"));
	assert(!explicitElkLayout("---\nconfig:\n  layout: elk\nconfig: {layout: dagre}\n---\nA-->B"));
	assert(!explicitElkLayout(
			"---\nconfig:\n  layout: elk\n---\n%%{init: {layout: 'dagre'}}%%\nA-->B"));
	assert(!explicitElkLayout("---\nconfig:\n  layout: elk\nA-->B"));
}
