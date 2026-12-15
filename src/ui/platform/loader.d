/// Resolve the verified InkView ABI from the firmware at runtime. The SDK's
/// shared library depends on firmware-only DSOs; the reader must not bind
/// their references to its own private static JPEG/FT/zlib archives.
module ui.platform.loader;

version (DReaderPocketBook)  : import sdk = ui.platform.abi;
import ui.platform.abi : InkBitmapHeader, InkCanvas, EventHandler, TimerHandler, KeyboardHandler;
import core.sys.posix.dlfcn : dlopen, dlsym, dlclose, dlerror, RTLD_NOW, RTLD_LOCAL;
import std.string : fromStringz;

extern (C) {
	alias MainFn = void function(EventHandler) nothrow @nogc;
	alias VoidFn = void function() nothrow @nogc;
	alias QueryFn = int function() nothrow @nogc;
	alias OrientationFn = void function(int) nothrow @nogc;
	alias BitmapFn = void function(int, int, const(InkBitmapHeader)*) nothrow @nogc;
	alias UpdateFn = void function(int, int, int, int) nothrow @nogc;
	alias TimerFn = void function(const(char)*, TimerHandler, int) nothrow @nogc;
	alias ClearTimerFn = void function(TimerHandler) nothrow @nogc;
	alias KeyboardFn = void function(const(char)*, char*, int, int, KeyboardHandler) nothrow @nogc;
	alias SetCanvasFn = void function(InkCanvas*) nothrow @nogc;
	alias GetCanvasFn = InkCanvas* function() nothrow @nogc;
}

final class InkViewApi {
	MainFn InkViewMain;
	VoidFn CloseApp, FullUpdate;
	QueryFn ScreenWidth, ScreenHeight, GetOrientation;
	OrientationFn SetOrientation;
	OrientationFn SetPanelType;
	QueryFn GetPanelType, PanelHeightFBOffset;
	UpdateFn SetClip;
	SetCanvasFn SetCanvas;
	GetCanvasFn GetCanvas;
	BitmapFn DrawBitmap;
	UpdateFn PartialUpdate;
	TimerFn SetHardTimer;
	ClearTimerFn ClearTimer;
	KeyboardFn OpenKeyboard;

	private bool ready;
	private void* library;

	private enum symbols = [
		"InkViewMain", "CloseApp", "ScreenWidth", "ScreenHeight",
		"GetOrientation", "SetOrientation", "SetPanelType", "SetClip",
		"DrawBitmap", "FullUpdate", "PartialUpdate", "SetHardTimer", "ClearTimer",
		"OpenKeyboard"
	];
	// Diagnostic/readback helpers may be unavailable on older firmware.
	private enum optionalSymbols = [
		"GetPanelType", "PanelHeightFBOffset", "SetCanvas", "GetCanvas"
	];

	@property bool loaded() const nothrow @nogc
	{
		return ready;
	}

	bool load(out string error)
	{
		if (ready)
			return true;
		version (DReaderInkViewMock) {
			static foreach (name; symbols)
				__traits(getMember, this, name) = &__traits(getMember, sdk, name);
			static foreach (name; optionalSymbols)
				__traits(getMember, this, name) = &__traits(getMember, sdk, name);
		} else {
			// Only the trusted firmware loader search path, not a document
			// or application-provided resource path.
			library = dlopen("libinkview.so", RTLD_NOW | RTLD_LOCAL);
			if (library is null) {
				error = "Cannot load firmware libinkview.so: " ~ errorMessage();
				return false;
			}
			// Failure before entering InkViewMain is safe to release.
			scope (failure) {
				if (!ready) {
					dlclose(library);
					library = null;
				}
			}
			static foreach (name; symbols) {
				__traits(getMember, this, name) = cast(typeof(__traits(getMember, this, name))) dlsym(library,
						name.ptr);
				if (__traits(getMember, this, name) is null) {
					error = "Missing InkView ABI function " ~ name ~ ": " ~ errorMessage();
					dlclose(library);
					library = null;
					return false;
				}
			}
			static foreach (name; optionalSymbols)
				__traits(getMember, this, name) = cast(typeof(__traits(getMember, this, name))) dlsym(library,
						name.ptr);
		}
		ready = true;
		// Keep the DSO resident for process lifetime after starting InkView:
		// firmware teardown may keep process-global callbacks/resources.
		return true;
	}

	private static string errorMessage()
	{
		const p = dlerror();
		return p is null ? "unknown dynamic loader error" : p.fromStringz.idup;
	}
}
