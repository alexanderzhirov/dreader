/// The UI owns one real reading session. All worker lifecycles remain in
/// NativeReaderSession; presentation only borrows the published pixels.
module ui.reading.session;
import ui.paths : UiPaths;
import ui.settings.preferences : Preferences;
import ui.settings.cache_control : applyCacheLimits;
import ui.widgets.geometry : readerRect;
import ui.reading.progress : documentProgress;
import dreader.session;
import dreader.media.queue.types : QueueOptions;
import reader.navigation : Position;
import reader.native_diagrams : CacheLimits;
import std.string : toStringz, fromStringz;
import std.algorithm.comparison : min, max;
import std.path : baseName;
import std.format : format;
import ui.log : logLine;

final class ReadingSession {
	private UiPaths paths;
	private NativeReaderSession native;
	private string openedPath;
	private uint pixelWidth, pixelHeight;
	private Preferences prefs;
	private string detail;

	this(UiPaths paths)
	{
		this.paths = paths;
		native = new NativeReaderSession;
	}

	@property NativeReaderSession session()
	{
		return native;
	}

	@property bool isOpen() const
	{
		return native.isOpen;
	}

	@property string path() const
	{
		return openedPath;
	}

	@property string error() const
	{
		return detail;
	}

	@property double progress() const
	{
		if (!native.isOpen)
			return 0;
		return documentProgress(native.model, native.position,
				native.maxScroll, native.atDocumentEnd);
	}

	private NativeSessionOptions options(uint width, uint height, Preferences preferences)
	{
		const rect = readerRect(width, height);
		NativeSessionOptions o;
		o.regularFontPath = paths.regular.toStringz;
		o.monoFontPath = paths.mono.toStringz;
		o.cacheDirectory = paths.cache.toStringz;
		o.stateDirectory = paths.state.toStringz;
		o.width = cast(uint) rect.w;
		o.height = cast(uint) rect.h;
		o.margin = min(preferences.margin, min(o.width, o.height) / 4);
		o.fontSize = preferences.fontSize;
		// Heading proportions follow the chosen document size. A code block
		// is not indented: its frame spans the text column like a table.
		// The headless engine's established diagnostic CSS remains untouched.
		const n = o.fontSize;
		o.stylesheet = format("h1 { font-size:%dpx; margin-bottom:%dpx; } h2 { font-size:%dpx; margin-bottom:%dpx; } pre { white-space:pre-wrap; } a { color:#555; }",
				n * 54 / 34, n * 28 / 34, n * 44 / 34, n * 22 / 34);
		o.minLineHeightPercent = cast(uint)(preferences.lineHeight * 100 + .5);
		o.codeContrast = preferences.codeContrast;
		o.continuous = !preferences.paged;
		o.background = true;
		o.restoreBookmark = preferences.autoSave;
		o.queue.maxWorkers = preferences.parallelTasks;
		o.queue.warmMermaid = preferences.warmMermaid;
		o.queue.warmHighlight = preferences.warmMermaid; // "Переиспользовать JS" covers every warm child
		o.queue.cacheLimits = CacheLimits(cast(ulong) preferences.cacheMiB * 1024 * 1024, 512);
		o.queue.mermaid.executable = paths.worker.toStringz;
		o.queue.mermaid.packPath = paths.mermaidPack.toStringz;
		o.queue.mermaid.fontPath = paths.mono.toStringz;
		// Complex real diagrams need a longer isolated-worker deadline:
		// one guide diagram took 105s in standalone ARM/QEMU and crossed
		// 120s under UI load. Keep a bounded Mermaid-only watchdog; normal
		// media timeouts and immediate cancellation remain unchanged.
		o.queue.mermaid.timeoutMs = 300_000;
		o.queue.localMedia.executable = paths.worker.toStringz;
		o.queue.localMedia.packPath = paths.mediaPack.toStringz;
		o.queue.localMedia.regularFontPath = paths.regular.toStringz;
		o.queue.localMedia.monoFontPath = paths.mono.toStringz;
		o.queue.localMedia.mathFontDirectory = paths.mathFonts.toStringz;
		return o;
	}

	bool open(string filename, uint width, uint height, Preferences preferences)
	{
		if (native.isOpen)
			close();
		const o = options(width, height, preferences);
		if (!native.open(filename.toStringz, o)) {
			detail = native.error.fromStringz.idup;
			return false;
		}
		openedPath = native.documentPath.fromStringz.idup;
		pixelWidth = width;
		pixelHeight = height;
		prefs = preferences;
		detail = null;
		logLine!"UI_READING_MODE mode=%s viewport=%sx%s"(preferences.paged
				? "paged" : "scroll", o.width, o.height);
		return true;
	}
	/// Transactional cross-document link. A failed file/fragment leaves
	/// the current document and page intact; the candidate starts no
	/// workers until the previous session has been shut down.
	bool openLinked(string filename, const(char)[] fragment, uint width,
			uint height, Preferences preferences)
	{
		auto o = options(width, height, preferences);
		o.restoreBookmark = false;
		o.deferBackground = true;
		auto candidate = new NativeReaderSession;
		bool committed;
		scope (exit)
			if (!committed)
				candidate.close();
		if (!candidate.open(filename.toStringz, o) || fragment.length
				&& !candidate.gotoFragment(fragment)) {
			detail = candidate.error.fromStringz.idup;
			return false;
		}
		save();
		native.close();
		native = candidate;
		committed = true;
		openedPath = native.documentPath.fromStringz.idup;
		pixelWidth = width;
		pixelHeight = height;
		prefs = preferences;
		detail = null;
		native.startPreparedBackground();
		logLine!"UI_READING_MODE mode=%s viewport=%sx%s"(preferences.paged
				? "paged" : "scroll", o.width, o.height);
		return true;
	}

	bool save()
	{
		if (native.isOpen && prefs.autoSave && !native.saveBookmark()) {
			detail = native.error.fromStringz.idup;
			return false;
		}
		return true;
	}

	void close()
	{
		save();
		native.close();
		openedPath = null;
	}

	/// The settings in effect while no document is open: reconfigure()
	/// compares against them, and open() replaces them with its own.
	void adopt(Preferences preferences)
	{
		if (!native.isOpen)
			prefs = preferences;
	}

	bool reconfigure(uint width, uint height, Preferences preferences)
	{
		if (!native.isOpen) {
			if (preferences.cacheMiB != prefs.cacheMiB && !applyCacheLimits(paths.cache,
					CacheLimits(cast(ulong) preferences.cacheMiB * 1024 * 1024, 512))) {
				detail = "Не удалось установить лимит кеша";
				return false;
			}
			pixelWidth = width;
			pixelHeight = height;
			prefs = preferences;
			return true;
		}
		const file = openedPath, position = native.position;
		const anchor = native.metrics.firstVisibleAnchor;
		const hash = native.model.contentHash;
		const oldPrefs = prefs, oldW = pixelWidth, oldH = pixelHeight;
		if (preferences.cacheMiB != oldPrefs.cacheMiB) {
			close();
			if (!applyCacheLimits(paths.cache,
					CacheLimits(cast(ulong) preferences.cacheMiB * 1024 * 1024, 512))) {
				if (open(file, oldW, oldH, oldPrefs))
					native.gotoSection(position.section, position.offset);
				detail = "Не удалось установить лимит кеша";
				return false;
			}
		}
		if (!open(file, width, height, preferences)) {
			const why = detail;
			if (open(file, oldW, oldH, oldPrefs))
				native.gotoSection(position.section, position.offset);
			detail = why;
			return false;
		}
		if (native.model.contentHash == hash) {
			native.gotoSection(position.section, position.offset);
			if (anchor.node)
				native.jump(SearchHit(hash, position.section, anchor.node, anchor.byteOffset));
		}
		return true;
	}

	private bool navigate(bool paged, int direction, double delta, string source)
	{
		if (!native.isOpen)
			return false;
		const before = native.position;
		const ok = paged ? native.page(direction) : native.scrollBy(delta);
		const after = native.position;
		logLine!"UI_NAV mode=%s input=%s direction=%s delta_px=%.1f from_section=%s from_offset=%.1f to_section=%s to_offset=%.1f ok=%s"(
				paged ? "paged" : "scroll", source, direction, delta, before.section,
				before.offset, after.section, after.offset, cast(uint) ok);
		detail = ok ? null : native.error.fromStringz.idup;
		return ok;
	}

	/// Physical keys, edge taps and horizontal swipes use the chosen mode.
	/// Scroll mode advances a quarter of the visible reading area, not a
	/// fixed page or section. Each release still paints exactly one frame.
	bool step(int direction)
	{
		if (!native.isOpen)
			return false;
		if (!direction)
			return true;
		const extent = max(1, readerRect(pixelWidth, pixelHeight).h);
		const sign = direction > 0 ? 1 : -1;
		if (prefs.paged)
			return navigate(true, direction, sign * (extent >= 50 ? extent * .9 : extent), "step");
		const scrollStep = max(1, extent / 4);
		return navigate(false, direction, sign * scrollStep, "step");
	}

	/// Vertical swipe: the native session consumes the exact displacement,
	/// including any section boundary crossed. No implicit page step.
	bool scroll(double delta)
	{
		if (!native.isOpen)
			return false;
		return navigate(false, delta > 0 ? 1 : delta < 0 ? -1 : 0, delta, "swipe");
	}
}
