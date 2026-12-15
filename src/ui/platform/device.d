/// Native display and event loop. All InkView interaction remains on the UI
/// thread. The host build exposes the same API without loading libinkview.
module ui.platform.device;

public import ui.platform.events : UiEvent, UiEventKind;
import ui.platform.events : InputMapper;
import ui.platform.diff : FrameHistory;
import ui.platform.bitmap : BitmapStorage;
import ui.platform.canvas : firstCanvasMismatch, repairCanvas, canvasUnavailable, canvasExact;
import pbengine.surface : GraySurface;
import ui.platform.abi;

version (DReaderPocketBook) import ui.platform.loader : InkViewApi;
import core.stdc.stdio : fprintf, stderr;
import std.algorithm.comparison : min;
import std.utf : validate;

private enum timerName = "dreader-render-poll";
private enum timerInterval = 200;
private enum keyboardBytes = 1024;

final class PocketBookDisplay {
	private InputMapper input;
	private FrameHistory history;
	private BitmapStorage bitmap;
	private void delegate(UiEvent) callback;
	private bool shown, started, exited, failed, keyboardActive, nativeLoopActive;
	private bool polling, timerArmed;
	private uint timerFires;
	private int orientation;
	private char[keyboardBytes + 1] keyboardBuffer;
	private string keyboardTitle;

	version (DReaderPocketBook) {
		private InkViewApi api;
	} else {
		private uint hostWidth = 1404, hostHeight = 1872;
	}

	this()
	{
		input = new InputMapper;
		history = new FrameHistory;
		bitmap = new BitmapStorage;
		version (DReaderPocketBook)
			api = new InkViewApi;
	}

	@property uint width() const nothrow
	{
		version (DReaderPocketBook) {
			const n = api.loaded ? api.ScreenWidth() : 0;
			return n > 0 ? cast(uint) n : 0;
		} else
			return hostWidth;
	}

	@property uint height() const nothrow
	{
		version (DReaderPocketBook) {
			const n = api.loaded ? api.ScreenHeight() : 0;
			return n > 0 ? cast(uint) n : 0;
		} else
			return hostHeight;
	}

	version (DReaderPocketBook) {
		private int nativePanelType() nothrow
		{
			return api.GetPanelType is null ? -1 : api.GetPanelType();
		}

		private int nativePanelOffset() nothrow
		{
			return api.PanelHeightFBOffset is null ? -1 : api.PanelHeightFBOffset();
		}

		private InkCanvas* nativeCanvas() nothrow
		{
			// Only inspect a canvas that can be reset to the default
			// screen. Never use an arbitrary application/keyboard canvas.
			if (api.SetCanvas is null || api.GetCanvas is null)
				return null;
			auto c = api.GetCanvas();
			return cast(size_t) c < 4096 ? null : c;
		}

		private void resetNativeCanvas(uint w, uint h) nothrow
		{
			if (api.SetCanvas !is null)
				api.SetCanvas(null);
			if (w && h)
				api.SetClip(0, 0, cast(int) w, cast(int) h);
		}

		/// The firmware panel normally reserves framebuffer rows. In
		/// this app the entire screen is owned by DReader, so explicitly
		/// disable the native panel through its public per-task API.
		/// The SDK implementation also clears fbinfo.fb_y_offset here;
		/// this is essential to avoid a cyclic shift at panel height.
		private void prepareNativeScreen(const(char)* reason)
		{
			if (!shown || keyboardActive || exited || !nativeLoopActive)
				return;
			const before = nativePanelType(), offsetBefore = nativePanelOffset();
			api.SetPanelType(panelDisabled);
			const w = width, h = height;
			resetNativeCanvas(w, h);
			auto c = nativeCanvas();
			const stride = c is null ? -1 : c.scanline;
			const depth = c is null ? -1 : c.depth;
			fprintf(stderr, "DREADER_SCREEN_SETUP reason=%s panel_before=%d offset_before=%d panel_after=%d offset_after=%d screen_w=%u screen_h=%u canvas_w=%d canvas_h=%d canvas_stride=%d canvas_depth=%d clip=%d,%d,%d,%d\n",
					reason, before, offsetBefore, nativePanelType(),
					nativePanelOffset(), w, h, c is null ? -1 : c.width, c is null
					? -1 : c.height, stride, depth, c is null ? -1 : c.clipx1,
					c is null ? -1 : c.clipy1, c is null ? -1 : c.clipx2, c is null ? -1 : c.clipy2);
			history.invalidate();
		}
	}

	/// Always blit a full viewport at the origin with the native panel
	/// disabled. Audit the vendor blit before submitting the E Ink update:
	/// when available, a default 8-bit canvas exposes exact logical rows.
	/// Skip unchanged frames and keep the configured full-waveform cadence.
	/// Never blit over the native system keyboard. Feedback callers may
	/// request a localized partial refresh only for a verified panel-less
	/// canvas; the vendor still receives the entire bitmap at the origin.
	void present(const(GraySurface)* frame, bool forceFull = false,
			uint fullEvery = 6, bool localizedFeedback = false)
	{
		if (frame is null || !frame.valid)
			throw new Exception("Missing UI surface");
		if (!shown || exited || keyboardActive)
			return;
		const w = width, h = height;
		if (frame.width != w || frame.height != h)
			throw new Exception("UI surface dimensions do not match the display");
		version (DReaderPocketBook) {
			if (nativePanelType() > 0 || nativePanelOffset() > 0)
				prepareNativeScreen("present");
		}
		auto update = history.plan(frame.pixels, w, h, forceFull, fullEvery);
		if (!update.changed)
			return;
		version (DReaderPocketBook) {
			resetNativeCanvas(w, h);
			const dirty = update.area;
			auto data = bitmap.encode(frame.pixels, w, h);
			api.DrawBitmap(0, 0, data);
			// DrawBitmap is the primary vendor rendering path. If its
			// bytes do not match in the verified, panel-less 8-bit screen
			// canvas, repair only the logical rows, never stride padding.
			const panel = nativePanelType(), offset = nativePanelOffset();
			auto c = nativeCanvas();
			const stride = c is null ? -1 : c.scanline;
			const depth = c is null ? -1 : c.depth;
			const mismatch = firstCanvasMismatch(c, frame.pixels, w, h);
			bool repaired = false;
			if (mismatch >= 0 && offset == 0 && panel <= 0)
				repaired = repairCanvas(c, frame.pixels, w, h);
			const verified = mismatch == canvasExact || repaired;
			const local = !update.full && localizedFeedback && verified && panel == panelDisabled
				&& offset == 0 && !dirty.empty && dirty.x >= 0 && dirty.y >= 0
				&& cast(long) dirty.x + dirty.width <= w && cast(long) dirty.y + dirty.height <= h;
			const x = local ? dirty.x : 0, y = local ? dirty.y : 0;
			const refreshW = local ? dirty.width : cast(int) w;
			const refreshH = local ? dirty.height : cast(int) h;
			if (update.full)
				api.FullUpdate();
			else
				api.PartialUpdate(x, y, refreshW, refreshH);
			fprintf(stderr, "DREADER_DISPLAY_REFRESH mode=%s x=%d y=%d w=%d h=%d dirty_x=%d dirty_y=%d dirty_w=%d dirty_h=%d panel_type=%d panel_offset=%d canvas_stride=%d canvas_depth=%d canvas_verified=%d canvas_mismatch_y=%d canvas_repaired=%d localized=%d\n",
					update.full ? "full".ptr : "partial".ptr, x, y, refreshW,
					refreshH, dirty.x, dirty.y, dirty.width, dirty.height,
					panel, offset, stride, depth, cast(int) verified, mismatch,
					cast(int) repaired, cast(int) local);
		}
		history.commit(frame.pixels, w, h, update, !localizedFeedback);
	}

	/// Firmware weak timers may be deferred while an E Ink screen is idle.
	/// Keep a hard, one-shot timer armed only while background work exists.
	/// Suspend, exit and the native keyboard disarm it.
	void setPolling(bool enabled)
	{
		if (polling == enabled)
			return;
		polling = enabled;
		if (enabled)
			timerFires = 0;
		version (DReaderPocketBook)
			fprintf(stderr, "DREADER_RENDER_POLL enabled=%d ticks=%u\n",
					cast(int) enabled, timerFires);
		scheduleTimer();
	}

	private void scheduleTimer() nothrow
	{
		version (DReaderPocketBook) {
			if (!nativeLoopActive)
				return;
			const want = shown && !exited && polling && !keyboardActive;
			if (want && !timerArmed) {
				timerArmed = true;
				api.SetHardTimer(timerName.ptr, &timerThunk, timerInterval);
			} else if (!want && timerArmed) {
				timerArmed = false;
				api.ClearTimer(&timerThunk);
			}
		}
	}

	/// A touch or key held while the screen changes on its own (the launch
	/// splash ending on its timer) must not act on the new screen.
	void discardHeldInput()
	{
		input.discardHeld();
	}

	/// Ask PocketBook's local keyboard for UTF-8 text. Buffer and title
	/// remain rooted for the duration of the asynchronous SDK call.
	void requestText(string title, string initial = "")
	{
		if (keyboardActive || exited || !shown)
			return;
		version (DReaderPocketBook) {
			const maxlen = keyboardBytes - 1;
			auto n = min(initial.length, cast(size_t) maxlen);
			// Don't truncate the existing query in the middle of UTF-8.
			while (n && n < initial.length && (cast(ubyte) initial[n] & 0xc0) == 0x80)
				--n;
			keyboardBuffer[] = '\0';
			keyboardBuffer[0 .. n] = initial[0 .. n];
			if (title.length > 128)
				title = "DReader";
			keyboardTitle = title ~ '\0';
			keyboardActive = true;
			input.reset();
			history.invalidate();
			scheduleTimer();
			api.OpenKeyboard(keyboardTitle.ptr, keyboardBuffer.ptr, maxlen,
					keyboardNormal, &keyboardThunk);
		} else {
			if (callback !is null)
				callback(UiEvent(UiEventKind.text, 0, 0, 0, 0, initial));
		}
	}

	void requestExit()
	{
		if (exited)
			return;
		version (DReaderPocketBook) {
			if (nativeLoopActive)
				api.CloseApp();
		} else
			handle(UiEvent(UiEventKind.exit));
	}

	/// Orientation change invalidates the previous frame. The app receives a
	/// rotate event so its viewport can be laid out at the new dimensions.
	void setLandscape(bool enabled)
	{
		const desired = enabled ? 1 : 0;
		if (orientation == desired)
			return;
		version (DReaderPocketBook) {
			api.SetOrientation(desired);
			// Some firmware emits EVT_ORIENTATION synchronously; only
			// synthesize the event when that did not already happen.
			const actual = api.GetOrientation();
			if (orientation != actual)
				handle(UiEvent(UiEventKind.rotate, actual));
		} else {
			hostWidth = enabled ? 1872 : 1404;
			hostHeight = enabled ? 1404 : 1872;
			handle(UiEvent(UiEventKind.rotate, desired));
		}
	}

	int run(void delegate(UiEvent) handler)
	{
		if (handler is null || activeDisplay !is null)
			return 2;
		version (DReaderPocketBook) {
			string error;
			if (!api.load(error)) {
				fprintf(stderr, "DREADER_INKVIEW_LOAD_ERROR %.*s\n",
						cast(int) min(error.length, 4096), error.ptr);
				return 1;
			}
		}
		callback = handler;
		activeDisplay = this;
		shown = started = exited = failed = false;
		polling = timerArmed = false;
		timerFires = 0;
		scope (exit) {
			scheduleTimer();
			activeDisplay = null;
			callback = null;
		}
		version (DReaderPocketBook) {
			nativeLoopActive = true;
			api.InkViewMain(&eventThunk);
			nativeLoopActive = false;
		} else {
			// Headless use is for contract tests, not a substitute UI.
			handle(UiEvent(UiEventKind.start));
			handle(UiEvent(UiEventKind.show));
		}
		if (!exited)
			handle(UiEvent(UiEventKind.exit));
		return failed ? 1 : 0;
	}

	private void handle(UiEvent event)
	{
		if (event.kind == UiEventKind.none || exited)
			return;
		switch (event.kind) {
		case UiEventKind.start:
			if (started)
				return;
			started = shown = true;
			version (DReaderPocketBook) {
				orientation = api.GetOrientation();
				prepareNativeScreen("start");
			}
			history.invalidate();
			scheduleTimer();
			break;
		case UiEventKind.show:
			shown = true;
			if (keyboardActive)
				return;
			version (DReaderPocketBook)
				prepareNativeScreen("show");
			history.invalidate();
			scheduleTimer();
			break;
		case UiEventKind.suspend:
			shown = false;
			history.invalidate();
			scheduleTimer();
			break;
		case UiEventKind.rotate:
			orientation = event.x;
			version (DReaderPocketBook)
				prepareNativeScreen("rotate");
			history.invalidate();
			break;
		case UiEventKind.exit:
			exited = true;
			shown = false;
			keyboardActive = false;
			scheduleTimer();
			break;
		default:
			if (keyboardActive && event.kind != UiEventKind.save)
				return;
			break;
		}
		if (callback !is null)
			callback(event);
	}

	private void handleNative(int type, int p1, int p2)
	{
		auto event = input.map(type, p1, p2);
		handle(event);
	}

	private void onTimer()
	{
		// InkView timers are one-shot. The callback may redraw and disable
		// polling (last job completed), so re-evaluate state after it returns.
		timerArmed = false;
		if (shown && !exited && !keyboardActive && polling) {
			++timerFires;
			version (DReaderPocketBook)
				if (timerFires == 1 || timerFires % 25 == 0)
					fprintf(stderr, "DREADER_RENDER_POLL tick=%u\n", timerFires);
			handle(UiEvent(UiEventKind.timer));
		}
		scheduleTimer();
	}

	private void onKeyboard(char* text)
	{
		if (!keyboardActive)
			return;
		keyboardActive = false;
		history.invalidate();
		if (exited)
			return;
		shown = true;
		version (DReaderPocketBook)
			prepareNativeScreen("keyboard");
		scheduleTimer();
		if (text is null) {
			handle(UiEvent(UiEventKind.show));
			return;
		}
		// SDK guarantees a C string but bound the read to the maximum
		// supplied buffer size in case the callback returns that buffer.
		size_t n;
		while (n < keyboardBytes && text[n] != '\0')
			++n;
		auto result = text[0 .. n].idup;
		try
			validate(result);
		catch (Exception) {
			// The session only accepts valid UTF-8.
			handle(UiEvent(UiEventKind.show));
			return;
		}
		handle(UiEvent(UiEventKind.text, 0, 0, 0, 0, result));
	}

	private void callbackFailure(Throwable error) nothrow
	{
		failed = true;
		const msg = error.msg;
		fprintf(stderr, "DREADER_INKVIEW_CALLBACK_ERROR %.*s\n",
				cast(int) min(msg.length, 1024), msg.ptr);
		version (DReaderPocketBook) {
			if (!exited)
				api.CloseApp();
		}
	}
}

// InkView delivers native events, timers and keyboard completion on the
// InkViewMain thread. Never dispatch these callbacks to rendering workers.
private PocketBookDisplay activeDisplay;

version (DReaderPocketBook) {
	private extern (C) int eventThunk(int type, int p1, int p2) nothrow
	{
		if (activeDisplay is null)
			return 0;
		try
			activeDisplay.handleNative(type, p1, p2);
		catch (Throwable error)
			activeDisplay.callbackFailure(error);
		return 0;
	}

	private extern (C) void timerThunk() nothrow
	{
		if (activeDisplay is null)
			return;
		try
			activeDisplay.onTimer();
		catch (Throwable error)
			activeDisplay.callbackFailure(error);
	}

	private extern (C) void keyboardThunk(char* text) nothrow
	{
		if (activeDisplay is null)
			return;
		try
			activeDisplay.onKeyboard(text);
		catch (Throwable error)
			activeDisplay.callbackFailure(error);
	}
}
