/// View/command boundary. UI painting never owns a session or worker.
module ui.contract;
import pbengine.surface : GraySurface;

enum UiPage : ubyte {
	library,
	files,
	reading,
	menu,
	outline,
	search,
	bookmarks,
	appearance,
	diagram,
	code,
	table,
	settings
}

enum UiAction : ubyte {
	none,
	back,
	library,
	files,
	settings,
	menu,
	outline,
	search,
	bookmarks,
	appearance,
	addBookmark,
	removeBookmark,
	selectItem,
	leaveApp,
	previous,
	next,
	listPrevious,
	listNext,
	inputText,
	clearSearch,
	fontMinus,
	fontPlus,
	marginMinus,
	marginPlus,
	leading,
	contrast,
	apply,
	reset,
	togglePaged,
	toggleAutoSave,
	refreshEvery,
	parallelTasks,
	warmMermaid,
	cacheLimit,
	clearCache,
	mediaAt,
	zoomIn,
	zoomOut,
	fit,
	rotate,
	source,
	wrap,
	panLeft,
	panRight,
	panUp,
	panDown,
	libraryToggle,
	zoomTo, // index: the preset percent
	screenshot
}

struct UiItem {
	string label, detail;
	UiAction action = UiAction.selectItem;
	size_t index;
	bool selected;
	bool directory;
}

struct UiHit {
	UiAction action;
	size_t index;
}

/// Borrowed surface pointers live only until the foreground has next
/// navigated/repainted. Renderer must copy pixels, never retain pointers.
struct UiView {
	UiPage page = UiPage.library;
	string title, subtitle, status, message, query, code, language;
	string notice; // shown for one frame under the top panel
	UiItem[] items;
	size_t listOffset;
	double progress;
	bool busy, bookmarked, wrap = true, paged = true, landscape, allDocuments;
	const(GraySurface)* readerSurface, mediaSurface;
	// Object inspection: `zoom` is the percent of natural size (100% shows
	// diagram text at reading size), `fitted` while it follows the screen.
	// The surface is shown at `mediaScale` around the fractional center.
	uint zoom = 100;
	bool fitted = true;
	double mediaScale = 1, mediaCenterX = 0.5, mediaCenterY = 0.5;
	int panX, panY; // source view: horizontal offset and first line
	uint fontSize = 34, margin = 64;
	double lineHeight = 1.5;
	bool codeContrast = true, autoSave = true, warmMermaid = true;
	uint refreshEvery = 6, parallelTasks = 2, cacheMiB = 128;
}
