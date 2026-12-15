/// Immutable validated payload, owned by the D GC. A copied result shares
/// immutable bytes; clear() only releases this value's reference.
module reader.native_diagrams.record_data;

enum CacheStatus : ubyte {
	hit,
	miss,
	invalid,
	ioError
}

struct SvgData {
	private immutable(char)[] bytesZ;
@nogc nothrow:
	void clear()
	{
		bytesZ = null;
	}

	const(char)[] text() const
	{
		return bytesZ.length ? bytesZ[0 .. $ - 1] : null;
	}

	const(char)* cString() const
	{
		return bytesZ.length ? bytesZ.ptr : null;
	}

	package void accept(immutable(char)[] validatedZ)
	{
		bytesZ = validatedZ;
	}
}
