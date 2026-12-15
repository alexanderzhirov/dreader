/// Bounded trusted JS snippet builder with escaped UTF-8 data literals.
module pbengine.modules.script;

import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcpy;

struct ScriptText {
	private char* bytes;
	private size_t count, capacity;
	@disable this(this);
	~this() @nogc nothrow
	{
		free(bytes);
	}

nothrow @nogc:
	bool initialize(size_t maximum)
	{
		if (bytes !is null || !maximum || maximum > 8 * 1024 * 1024)
			return false;
		bytes = cast(char*) malloc(maximum);
		if (bytes is null)
			return false;
		capacity = maximum;
		return true;
	}

	bool append(const(char)[] text)
	{
		if (bytes is null || text.length > capacity - count)
			return false;
		if (text.length)
			memcpy(bytes + count, text.ptr, text.length);
		count += text.length;
		return true;
	}

	bool jsonString(const(char)[] value)
	{
		if (!append("\""))
			return false;
		enum hex = "0123456789abcdef";
		foreach (c; value) {
			if (c == '"' || c == '\\') {
				char[2] escaped = ['\\', c];
				if (!append(escaped))
					return false;
			} else if (cast(ubyte) c < 32) {
				char[6] escaped = [
					'\\', 'u', '0', '0', hex[cast(ubyte) c >> 4],
					hex[cast(ubyte) c & 15]
				];
				if (!append(escaped))
					return false;
			} else {
				char[1] item = [c];
				if (!append(item))
					return false;
			}
		}
		return append("\"");
	}

	const(char)[] text() const
	{
		return bytes[0 .. count];
	}
}
