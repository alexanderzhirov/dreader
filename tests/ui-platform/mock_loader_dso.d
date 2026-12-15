/// BetterC test-only library for exercising the real dlopen/dlsym adapter.
/// Provides the SDK ABI, not a hardware emulation or production replacement.
module ui_platform_mock_loader_dso;
import ui.platform.abi : InkBitmapHeader, InkCanvas, panelDisabled,
	EventHandler, TimerHandler, KeyboardHandler, evtInit;
import core.stdc.string : memcpy;

private bool closed, inLoop;
private int draws, updates, orientation;
private int panelType = 2, panelOffset = 8;
private InkCanvas screenCanvas;
private InkCanvas* currentCanvas;
private ubyte[104 * 80] pixels;
private TimerHandler timer;

extern (C) nothrow {
	int ScreenWidth()
	{
		return 100;
	}

	int ScreenHeight()
	{
		return 80;
	}

	int GetOrientation()
	{
		return orientation;
	}

	void SetOrientation(int n)
	{
		orientation = n;
	}

	void SetPanelType(int n)
	{
		assert(n == panelDisabled && inLoop);
		panelType = panelOffset = 0;
	}

	version (NoCanvasDiagnostics) {
	} else {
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
	}
	void SetClip(int x, int y, int w, int h)
	{
		assert(x == 0 && y == 0 && w == 100 && h == 80);
		assert(currentCanvas is &screenCanvas);
		currentCanvas.clipx1 = x;
		currentCanvas.clipx2 = x + w - 1;
		currentCanvas.clipy1 = y;
		currentCanvas.clipy2 = y + h - 1;
	}

	void DrawBitmap(int x, int y, const(InkBitmapHeader)* b)
	{
		assert(x == 0 && y == 0);
		assert(b.width == 100 && b.height == 80 && b.depth == 8 && b.scanline == 100);
		assert(panelType == 0 && panelOffset == 0 && currentCanvas is &screenCanvas);
		auto source = cast(const(ubyte)*) b + InkBitmapHeader.sizeof;
		foreach (size_t row; 0 .. 80)
			memcpy(pixels.ptr + row * 104, source + row * 100, 100);
		assert(pixels[0] == 255 && pixels[79 * 104 + 99] == 255 && pixels[100] == 0xA5);
		++draws;
	}

	version (IncompleteInkView) {
	} else {
		void FullUpdate()
		{
			assert(draws == 1 && panelType == 0 && panelOffset == 0);
			assert(pixels[0] == 255 && pixels[79 * 104 + 99] == 255 && pixels[100] == 0xA5);
			++updates;
		}
	}
	void PartialUpdate(int x, int y, int width, int height)
	{
		// With optional canvas diagnostics unavailable, requested
		// feedback must safely use the old full-size partial refresh.
		version (NoCanvasDiagnostics) {
			assert(x == 0 && y == 0 && width == 100 && height == 80);
		} else {
			assert(x == 7 && y == 10 && width == 8 && height == 4);
		}
		assert(draws == 2 && updates == 1);
		assert(pixels[10 * 104 + 7] == 0 && pixels[13 * 104 + 14] == 0 && pixels[13 * 104 + 15] == 255);
		++updates;
	}

	void SetHardTimer(const(char)* name, TimerHandler cb, int interval)
	{
		assert(name !is null && interval > 0);
		timer = cb;
	}

	void ClearTimer(TimerHandler cb)
	{
		assert(inLoop); // no SDK timer functions after native loop returns
		assert(timer is null || timer == cb);
		timer = null;
	}

	void OpenKeyboard(const(char)* title, char* buffer, int maxlen, int flags, KeyboardHandler cb)
	{
		assert(title !is null && maxlen >= 10 && flags == 0 && buffer[0] == 0);
		assert(timer is null);
		enum answer = "текст";
		buffer[0 .. answer.length] = answer[];
		buffer[answer.length] = 0;
		cb(buffer);
	}

	void CloseApp()
	{
		closed = true;
	}

	void InkViewMain(EventHandler handler)
	{
		inLoop = true;
		pixels[] = 0xA5;
		screenCanvas = InkCanvas(100, 80, 104, 8, 0, 99, 8, 79, pixels.ptr);
		currentCanvas = &screenCanvas;
		handler(evtInit, 0, 0);
		assert(draws == 2 && updates == 2 && closed && timer is null);
		// Simulate a firmware loop which returns without delivering EXIT.
		// The adapter must synthesize shutdown, without touching SDK timers.
		inLoop = false;
	}
}
