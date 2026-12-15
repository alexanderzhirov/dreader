/// Narrow binding to the installed PB740 SDK's inkview.h. No dependence
/// on a hardware framebuffer layout. The native loader resolves only these
/// fixed functions against the device-provided shared library.
module ui.platform.abi;

enum int evtInit = 21, evtExit = 22, evtShow = 23, evtHide = 24, evtKeyPress = 25,
		evtKeyUp = 26, evtKeyPressExt = 40, evtKeyReleaseExt = 41, evtPointerUp = 29, evtPointerDown = 30,
		evtPointerMove = 31, evtOrientation = 32, evtPointerLong = 34, evtPointerHold = 35, evtRepaint = 43,
		evtPointerDrag = 44, evtPointerCancel = 45, evtPrevPage = 91,
		evtNextPage = 92, evtSaveState = 155;
enum int keyOk = 0x0a, keyUp = 0x11, keyDown = 0x12, keyLeft = 0x13,
		keyRight = 0x14, keyMenu = 0x17, keyPrev = 0x18, keyNext = 0x19,
		keyHome = 0x1a, keyBack = 0x1b, keyPrev2 = 0x1c, keyNext2 = 0x1d;
enum int keyboardNormal = 0;
/// PANEL_FLAGS from inkview.h. DReader owns its entire application screen.
enum int panelDisabled = 0;

// C ibitmap: four uint16_t fields followed by flexible uint8_t pixels.
// Both the header and the scanline tightly packed for a depth-8 bitmap.
// Keep C-specific details out of the presentation or application model.
struct InkBitmapHeader {
	ushort width, height, depth, scanline;
}

static assert(InkBitmapHeader.sizeof == 8 && InkBitmapHeader.alignof == 2);
static assert(InkBitmapHeader.scanline.offsetof == 6);

/// Public SDK icanvas. Its storage belongs to InkView; never allocate,
/// free, or retain the pointer across events.
struct InkCanvas {
	int width, height, scanline, depth;
	int clipx1, clipx2, clipy1, clipy2;
	ubyte* addr;
}

static assert(InkCanvas.width.offsetof == 0);
static assert(InkCanvas.height.offsetof == 4);
static assert(InkCanvas.scanline.offsetof == 8);
static assert(InkCanvas.depth.offsetof == 12);
static assert(InkCanvas.clipx1.offsetof == 16);
static assert(InkCanvas.clipx2.offsetof == 20);
static assert(InkCanvas.clipy1.offsetof == 24);
static assert(InkCanvas.clipy2.offsetof == 28);
static assert(InkCanvas.addr.offsetof == 32);
static assert(InkCanvas.sizeof == 32 + (void*).sizeof);

extern (C) alias EventHandler = int function(int, int, int) nothrow;
extern (C) alias TimerHandler = void function() nothrow;
extern (C) alias KeyboardHandler = void function(char*) nothrow;

version (DReaderInkViewMock) extern (C) nothrow @nogc {
	void InkViewMain(EventHandler);
	void CloseApp();
	int ScreenWidth();
	int ScreenHeight();
	int GetOrientation();
	void SetOrientation(int orientation);
	void SetPanelType(int type);
	int GetPanelType();
	int PanelHeightFBOffset();
	void SetClip(int x, int y, int w, int h);
	void SetCanvas(InkCanvas* canvas);
	InkCanvas* GetCanvas();
	void DrawBitmap(int x, int y, const(InkBitmapHeader)* bitmap);
	void FullUpdate();
	void PartialUpdate(int x, int y, int width, int height);
	void SetHardTimer(const(char)* name, TimerHandler callback, int ms);
	void ClearTimer(TimerHandler callback);
	void OpenKeyboard(const(char)* title, char* buffer, int maxlen, int flags,
			KeyboardHandler callback);
}
