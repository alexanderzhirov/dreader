module pbengine.css.syntax;

import pbengine.dom : asciiEqual, byteEqual;

package pure nothrow @nogc @safe bool whitespace(char c)
{
	return c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\f';
}

package pure nothrow @nogc @safe bool nameStart(char c)
{
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c == '_' || cast(ubyte) c >= 0x80;
}

package pure nothrow @nogc @safe bool nameChar(char c)
{
	return nameStart(c) || c == '-' || c >= '0' && c <= '9';
}

package pure nothrow @nogc @safe bool customProperty(const(char)[] name)
{
	return name.length >= 2 && name[0] == '-' && name[1] == '-';
}

package bool propertyEqual(const(char)[] a, const(char)[] b) nothrow @nogc
{
	return customProperty(a) || customProperty(b) ? byteEqual(a, b) : asciiEqual(a, b);
}
