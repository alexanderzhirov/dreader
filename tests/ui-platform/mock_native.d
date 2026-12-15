/// Simulate the InkView callback ABI without a display server. Compile the
/// real adapter with DReaderPocketBook, providing this test-only ABI surface.
module ui_platform_mock_native;
import ui.platform.device : PocketBookDisplay, UiEvent, UiEventKind;
import ui.platform.abi : InkBitmapHeader, InkCanvas, panelDisabled,
	EventHandler, TimerHandler, KeyboardHandler, evtInit,
	evtShow, evtKeyUp, keyMenu, keyBack, evtPointerDown, evtPointerUp, evtPointerLong,
	evtPointerMove, evtPointerDrag, evtPointerCancel, evtOrientation, evtSaveState, evtHide;
import pbengine.surface : GraySurface;
import std.stdio : writeln;

private EventHandler events;
private TimerHandler timer;
private KeyboardHandler keyboard;
private char* keyboardBuffer;
// Odd-sized scanline and a padded physical framebuffer model: the native
// application must supply a full logical frame and leave padding to InkView.
private int w = 101, h = 81, orient = 0;
private int draws, fulls, partials, localizedPartials, drawX, drawY, drawW, drawH;
private bool expectLocalized;
private ubyte feedbackColor;
private bool allowRotation, inLoop;
private bool corruptBlit;
private int panelType, panelOffset, panelDisables;
private InkCanvas screenCanvas, overlayCanvas;
private InkCanvas* currentCanvas;
private ubyte[104 * 104 + 2] canvasBytes;
private ubyte[8] overlayBytes;

// InkView's screen Y offset is associated with its built-in panel. The
// mock also starts with a nondefault overlay canvas and restricted clip.
private void firmwarePanel() nothrow
{
	panelType = 2;
	panelOffset = 7;
	screenCanvas = InkCanvas(w, h, (w + 3) & ~3, 8, 0, w - 1, panelOffset,
			h - 1, canvasBytes.ptr + 1);
	overlayCanvas = InkCanvas(2, 2, 4, 8, 0, 1, 0, 1, overlayBytes.ptr);
	currentCanvas = &overlayCanvas;
	canvasBytes[] = 0xA5;
}

private void verifyCanvas() nothrow
{
	assert(panelType == 0 && panelOffset == 0);
	assert(currentCanvas is &screenCanvas);
	assert(currentCanvas.width == w && currentCanvas.height == h && currentCanvas.depth == 8
			&& currentCanvas.clipx1 == 0 && currentCanvas.clipy1 == 0
			&& currentCanvas.clipx2 == w - 1 && currentCanvas.clipy2 == h - 1);
	const stride = currentCanvas.scanline;
	assert(currentCanvas.addr[0] == 17 && currentCanvas.addr[(h - 1) * stride + w - 1] == 42,
			"First and last logical rows must stay on their own screen rows");
	assert(canvasBytes[0] == 0xA5 && canvasBytes[1 + h * stride] == 0xA5);
	foreach (y; 0 .. h)
		foreach (x; w .. stride)
			assert(currentCanvas.addr[y * stride + x] == 0xA5);
}

extern (C) nothrow {
	int ScreenWidth()
	{
		return w;
	}

	int ScreenHeight()
	{
		return h;
	}

	int GetOrientation()
	{
		return orient;
	}

	void SetOrientation(int n)
	{
		orient = n;
		if (allowRotation) {
			const oldW = w;
			w = h;
			h = oldW;
			firmwarePanel();
			events(evtOrientation, n, 0);
		}
	}

	void SetPanelType(int value)
	{
		assert(value == panelDisabled && inLoop);
		panelType = panelOffset = 0;
		++panelDisables;
	}

	int GetPanelType()
	{
		return panelType;
	}

	int PanelHeightFBOffset()
	{
		return panelOffset;
	}

	void SetCanvas(InkCanvas* c)
	{
		currentCanvas = c is null ? &screenCanvas : c;
	}

	InkCanvas* GetCanvas()
	{
		return currentCanvas;
	}

	void SetClip(int x, int y, int width, int height)
	{
		assert(x == 0 && y == 0 && width == w && height == h);
		assert(currentCanvas is &screenCanvas);
		currentCanvas.clipx1 = x;
		currentCanvas.clipx2 = x + width - 1;
		currentCanvas.clipy1 = y;
		currentCanvas.clipy2 = y + height - 1;
	}

	void DrawBitmap(int x, int y, const(InkBitmapHeader)* b)
	{
		assert(b.depth == 8 && b.scanline == b.width);
		assert(x == 0 && y == 0 && b.width == w && b.height == h,
				"Do not send a cropped bitmap to firmware");
		drawX = x;
		drawY = y;
		drawW = b.width;
		drawH = b.height;
		const pixels = (cast(const(ubyte)*) b + InkBitmapHeader.sizeof)[0 .. cast(size_t) w * h];
		assert(panelType == 0 && panelOffset == 0);
		assert(currentCanvas is &screenCanvas);
		const stride = currentCanvas.scanline;
		foreach (row; 0 .. h)
			currentCanvas.addr[row * stride .. row * stride + w] = pixels[row * w .. (row + 1) * w];
		// One deliberately corrupt blit exercises the guarded readback+repair
		// path. On a correct blit no extra copy should be required.
		if (corruptBlit) {
			currentCanvas.addr[0] = 42;
			currentCanvas.addr[(h - 1) * stride + w - 1] = 17;
			corruptBlit = false;
		}
		++draws;
	}

	void FullUpdate()
	{
		assert(drawX == 0 && drawY == 0 && drawW == w && drawH == h);
		verifyCanvas();
		++fulls;
	}

	void PartialUpdate(int x, int y, int width, int height)
	{
		// Only the refresh bounds may be smaller; DrawBitmap must remain
		// a full logical image at the origin for the firmware's canvas.
		assert(drawX == 0 && drawY == 0 && drawW == w && drawH == h);
		verifyCanvas();
		if (expectLocalized) {
			assert(x == 18 && y == 9 && width == 5 && height == 3);
			foreach (row; y .. y + height)
				foreach (col; x .. x + width)
					assert(currentCanvas.addr[row * currentCanvas.scanline + col] == feedbackColor);
			++localizedPartials;
		} else
			assert(x == 0 && y == 0 && width == w && height == h);
		const offset = (h - 3) * currentCanvas.scanline + 7;
		assert(currentCanvas.addr[offset] == 0 && currentCanvas.addr[offset + 2] == 0
				&& currentCanvas.addr[offset + 3] == 255, "Footer must stay at its original row");
		++partials;
	}

	void SetHardTimer(const(char)* name, TimerHandler cb, int interval)
	{
		assert(interval > 0 && cb !is null);
		assert(timer is null);
		timer = cb;
	}

	void ClearTimer(TimerHandler cb)
	{
		assert(inLoop); // the SDK has already torn down timers after return
		assert(timer is null || timer == cb);
		timer = null;
	}

	void OpenKeyboard(const(char)* title, char* buffer, int maxlen, int flags, KeyboardHandler cb)
	{
		assert(title !is null && buffer !is null && cb !is null);
		assert(maxlen >= 20 && flags == 0);
		assert(buffer[0] == 'q' && buffer[1] == 0);
		keyboardBuffer = buffer;
		keyboard = cb;
		assert(timer is null); // leave native keyboard untouched
	}

	void CloseApp()
	{
		events(22, 0, 0);
	}

	void InkViewMain(EventHandler handler)
	{
		inLoop = true;
		events = handler;
		firmwarePanel();
		events(evtInit, 0, 0);
		firmwarePanel();
		events(evtShow, 0, 0);
		assert(fulls == 2 && partials == 0 && draws == 2);
		corruptBlit = true;
		events(evtKeyUp, keyMenu, 0);
		assert(fulls == 2 && partials == 1 && draws == 3);
		// Model three one-shot firmware wakeups without any input events.
		// The third polling callback completes the work and disarms polling.
		foreach (_; 0 .. 3) {
			assert(timer !is null);
			auto fired = timer;
			timer = null;
			fired();
		}
		assert(timer is null);
		assert(draws == 3); // repeated frame causes no E Ink request
		// Firmware may independently enable the panel. Even unchanged
		// application content must force a full repaint in this case.
		firmwarePanel();
		events(evtKeyUp, keyMenu, 0);
		assert(fulls == 3 && partials == 1 && draws == 4);
		expectLocalized = true;
		feedbackColor = 0;
		events(evtPointerDown, 20, 10);
		assert(localizedPartials == 1 && fulls == 3 && partials == 2);
		feedbackColor = 255;
		events(evtPointerUp, 20, 10);
		assert(localizedPartials == 2 && fulls == 3 && partials == 3);
		expectLocalized = false;
		assert(timer !is null); // new work arms polling again
		// Feedback is cancelled exactly once during a drag. Returning to
		// the initial coordinates must not activate an accidental tap.
		events(evtPointerDown, 20, 10);
		events(evtPointerMove, 20, 30);
		events(evtPointerDrag, 20, 50);
		events(evtPointerMove, 20, 70);
		events(evtPointerUp, 20, 10);
		events(evtPointerDown, 20, 10);
		events(evtPointerCancel, 20, 10);
		events(evtPointerUp, 20, 10);
		events(evtPointerDown, 30, 30);
		events(evtPointerLong, 30, 30);
		events(evtPointerUp, 30, 30);
		assert(keyboard !is null);
		immutable string answer = "текст";
		keyboardBuffer[0 .. answer.length] = answer[];
		keyboardBuffer[answer.length] = '\0';
		firmwarePanel();
		keyboard(keyboardBuffer);
		assert(fulls == 4);
		assert(timer !is null); // keyboard completion resumes pending polls
		allowRotation = true;
		events(evtPointerDown, 10, 70);
		events(evtPointerMove, 55, 70);
		events(evtPointerUp, 70, 70);
		assert(w == 81 && h == 101 && fulls == 5);
		events(evtSaveState, 0, 0);
		events(evtHide, 0, 0);
		assert(timer is null);
		firmwarePanel();
		events(evtShow, 0, 0);
		assert(timer !is null && fulls == 6);
		events(evtKeyUp, keyBack, 0);
		assert(timer is null);
		inLoop = false;
	}
}

int main()
{
	auto display = new PocketBookDisplay;
	GraySurface surface;
	uint starts, shows, menus, polls, taps, longTaps, swipes, texts, rotations,
		saves, exits, suspends;
	uint presses, pressCancels;
	bool down;
	auto result = display.run((UiEvent event) {
		switch (event.kind) {
		case UiEventKind.start:
			++starts;
			assert(surface.create(display.width, display.height));
			surface.fillRect(0, 0, 1, 1, 17);
			surface.fillRect(display.width - 1, display.height - 1, 1, 1, 42);
			display.present(&surface);
			display.setPolling(true);
			break;
		case UiEventKind.show:
			++shows;
			display.present(&surface);
			break;
		case UiEventKind.menu:
			++menus;
			surface.fillRect(7, display.height - 3, 3, 1, 0);
			// The second invocation requests feedback with the panel
			// re-enabled; screen recovery must still force a full refresh.
			display.present(&surface, false, 6, menus == 2);
			break;
		case UiEventKind.timer:
			++polls;
			if (polls == 3)
				display.setPolling(false);
			display.present(&surface);
			break;
		case UiEventKind.tap:
			assert(down);
			down = false;
			++taps;
			assert(event.x == 20 && event.y == 10);
			surface.fillRect(18, 9, 5, 3, 255);
			display.present(&surface, false, 0, true);
			display.setPolling(true);
			break;
		case UiEventKind.longTap:
			assert(down);
			down = false;
			++longTaps;
			display.requestText("Search", "q");
			// If the callback renders here, the keyboard must not be painted over.
			display.present(&surface, true);
			break;
		case UiEventKind.swipe:
			assert(!down);
			++swipes;
			assert(event.dx == 60 && event.dy == 0);
			display.setLandscape(true);
			break;
		case UiEventKind.press:
			assert(!down);
			down = true;
			++presses;
			if (presses == 1) {
				surface.fillRect(18, 9, 5, 3, 0);
				display.present(&surface, false, 0, true);
			}
			break;
		case UiEventKind.pressCancel:
			assert(down);
			down = false;
			++pressCancels;
			break;
		case UiEventKind.rotate:
			++rotations;
			assert(event.x == 1);
			assert(surface.create(display.width, display.height));
			surface.fillRect(0, 0, 1, 1, 17);
			surface.fillRect(display.width - 1, display.height - 1, 1, 1, 42);
			display.present(&surface);
			break;
		case UiEventKind.text:
			++texts;
			assert(event.text == "текст");
			display.present(&surface);
			break;
		case UiEventKind.save:
			++saves;
			break;
		case UiEventKind.suspend:
			++suspends;
			break;
		case UiEventKind.back:
			display.requestExit();
			break;
		case UiEventKind.exit:
			++exits;
			break;
		default:
			break;
		}
	});
	assert(result == 0);
	assert(starts == 1 && shows == 2 && menus == 2 && polls == 3 && taps == 1
			&& longTaps == 1 && swipes == 1 && texts == 1 && rotations == 1
			&& saves == 1 && exits == 1 && suspends == 1);
	assert(presses == 5 && pressCancels == 3 && !down);
	assert(panelDisables == 6 && localizedPartials == 2);
	writeln("INKVIEW_CALLBACK_MOCK_PASS draws=", draws, " full=", fulls,
			" partial=", partials, " stationary_polls=", polls, " suspended=",
			suspends, " panel_disables=", panelDisables, " presses=", presses,
			" press_cancels=", pressCancels, " localized_partials=", localizedPartials);
	return 0;
}
