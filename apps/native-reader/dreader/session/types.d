// Headless reading-session options and explicit result/status vocabulary.
module dreader.session.types;

import dreader.media.controller : QueueOptions;

enum string defaultReaderStylesheet = "h1 { font-size:54px; margin-bottom:28px; }"
	~ "h2 { font-size:44px; margin-bottom:22px; }"
	~ "pre { margin-left:16px; white-space:pre-wrap; }" ~ "a { color:#555; }";

struct NativeSessionOptions {
	const(char)* regularFontPath;
	const(char)* monoFontPath;
	const(char)* cacheDirectory; // dedicated existing local directory
	const(char)* stateDirectory; // optional existing bookmark directory
	QueueOptions queue;
	bool background = false;
	bool continuous = false; // stitch visible adjacent sections, no page boundary
	bool restoreBookmark = true;
	bool localImages = true;
	uint width = 1404, height = 1872, margin = 64, fontSize = 34;
	uint minLineHeightPercent = 0;
	bool codeContrast = true;
	const(char)[] stylesheet = defaultReaderStylesheet;
	bool deferBackground = false; // validate a linked destination before replacing active workers
}

enum NativeSessionError : ubyte {
	none,
	invalidOptions,
	path,
	markdown,
	font,
	css,
	cache,
	queue,
	allocation,
	sectionParse,
	layout,
	navigation,
	bookmark,
	search
}

enum NativeSessionTick : ubyte {
	idle,
	running,
	repainted,
	jobFailed,
	error
}
