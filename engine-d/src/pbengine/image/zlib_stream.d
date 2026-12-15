// Narrow Linux zlib ABI for row-at-a-time PNG inflation. zlib is already
// independently linked by the engine's PNG writer.
module pbengine.image.zlib_stream;

import core.stdc.config : c_ulong;

package struct ZStream {
	const(ubyte)* nextIn;
	uint availIn;
	c_ulong totalIn;
	ubyte* nextOut;
	uint availOut;
	c_ulong totalOut;
	char* message;
	void* state;
	void* allocate;
	void* release;
	void* opaque;
	int dataType;
	c_ulong adler, reserved;
}

package enum int Z_OK = 0, Z_STREAM_END = 1, Z_NO_FLUSH = 0;
extern (C) nothrow @nogc {
	private const(char)* zlibVersion();
	private int inflateInit_(ZStream*, const(char)*, int);
	package int inflate(ZStream*, int flush);
	package int inflateEnd(ZStream*);
	package c_ulong crc32(c_ulong, const(ubyte)*, uint);
}
package int initInflate(ref ZStream stream) nothrow @nogc
{
	return inflateInit_(&stream, zlibVersion(), cast(int) ZStream.sizeof);
}
