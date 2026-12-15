/// Public Markdown document API; implementation split into bounded independent
/// model, parsing, serialization, resource policy and file loading modules.
module reader.markdown;

public import reader.markdown.model : Document, Section, Heading,
	maxMarkdownBytes, maxSections, maxHeadings, destroyDocument;
public import reader.markdown.diagnostics : markdownError;
public import reader.markdown.io : loadMarkdown;
public import reader.markdown.parser : parseMarkdown;
