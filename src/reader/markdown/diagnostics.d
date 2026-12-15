/// Shared transactional Markdown diagnostic for this reader package.
module reader.markdown.diagnostics;

@nogc nothrow:

private const(char)* lastError;

const(char)* markdownError()
{
	return lastError is null ? "".ptr : lastError;
}

package(reader.markdown) void resetMarkdownError()
{
	lastError = null;
}

package(reader.markdown) void markdownErrorIfUnset(const(char)* message)
{
	if (lastError is null)
		lastError = message;
}

package(reader.markdown) bool error(const(char)* message)
{
	lastError = message;
	return false;
}

package(reader.markdown) int abort(const(char)* message)
{
	lastError = message;
	return -1;
}
