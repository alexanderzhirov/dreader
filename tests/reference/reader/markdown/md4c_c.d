/// Test-only narrow ABI for the pinned MD4C 0.5.3 differential oracle.
/// Never compiled into the production reader.
module reader.markdown.md4c_c;

version (MarkdownReference) {
	public import reader.markdown.events;

package(reader.markdown):
extern (C) nothrow:

	struct Attribute {
		const(char)* text;
		uint size;
		const(Text)* substrTypes;
		const(uint)* substrOffsets;
	}

	struct OrderedListDetail {
		uint start;
		int isTight;
		char delimiter;
	}

	struct ListItemDetail {
		int isTask;
		char taskMark;
		uint taskMarkOffset;
	}

	struct HeadingDetail {
		uint level;
	}

	struct CodeDetail {
		Attribute info, lang;
		char fenceChar;
	}

	struct CellDetail {
		Align alignment;
	}

	struct LinkDetail {
		Attribute href, title;
		int isAutolink;
	}

	struct ImageDetail {
		Attribute src, title;
	}

	alias BlockCallback = int function(Block, void*, void*);
	alias SpanCallback = int function(Span, void*, void*);
	alias TextCallback = int function(Text, const(char)*, uint, void*);
	alias DebugCallback = void function(const(char)*, void*);
	alias ReservedCallback = void function();
	struct Parser {
		uint abiVersion, flags;
		BlockCallback enterBlock, leaveBlock;
		SpanCallback enterSpan, leaveSpan;
		TextCallback text;
		DebugCallback debugLog;
		ReservedCallback syntax;
	}

	enum flagNoHtml = 0x0020 | 0x0040;
	enum flagLatexMath = 0x1000;
	enum flagGfm = 0x0004 | 0x0008 | 0x0100 | 0x0200 | 0x0400 | 0x0800;

	int md_parse(const(char)* text, uint size, const(Parser)* parser, void* userdata);

	static assert(int.sizeof == 4 && uint.sizeof == 4);
	static assert(Attribute.text.offsetof == 0);
	static assert(Attribute.size.offsetof == (void*).sizeof);
	static assert(Attribute.sizeof == (void*).sizeof * 3 + (void*).sizeof);
	static assert(ListItemDetail.taskMarkOffset.offsetof == 8);
	static assert(Parser.enterBlock.offsetof == 8);
	static assert(Parser.sizeof == 8 + (void*).sizeof * 7);

}
