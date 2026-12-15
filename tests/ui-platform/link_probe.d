/// Exercise the dynamic loader with the test-only InkView DSO. Do not run
/// against an actual firmware display library on the host or in QEMU.
module ui_platform_link_probe;
import ui.platform.device;
import pbengine.surface : GraySurface;
import std.stdio : writeln;

int main()
{
	auto display = new PocketBookDisplay;
	uint started, answered, exited;
	int status = display.run((UiEvent event) {
		if (event.kind == UiEventKind.start) {
			++started;
			assert(display.width == 100 && display.height == 80);
			GraySurface surface;
			assert(surface.create(display.width, display.height));
			display.present(&surface, true);
			surface.fillRect(7, 10, 8, 4, 0);
			display.present(&surface, false, 0, true);
			display.setPolling(true);
			display.requestText("Search");
			display.setLandscape(false);
			display.setPolling(false);
			display.requestExit();
		} else if (event.kind == UiEventKind.text) {
			assert(event.text == "текст");
			++answered;
		} else if (event.kind == UiEventKind.exit) {
			++exited;
		}
	});
	if (status)
		return status;
	assert(started == 1 && answered == 1 && exited == 1);
	writeln("INKVIEW_RUNTIME_LOAD_PASS");
	return 0;
}
