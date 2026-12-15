/// Native InkView reader entry. No JavaScript VM in the foreground.
module dreader_ui_main;
import reader.runtime_entry : RuntimeEntry;
import reader.js_engine : jsEngineName;

mixin RuntimeEntry!applicationMain;
import ui.controller : UiController;
import ui.paths : UiPaths;
import ui.platform.device : PocketBookDisplay;
import std.stdio : stderr;
import std.path : isAbsolute;
import std.string : fromStringz;
import core.stdc.stdio : setvbuf, stdout, _IOLBF, printf;

private int applicationMain(int argc, char** argv)
{
	setvbuf(stdout, null, _IOLBF, 0);
	printf("DREADER_JS_ENGINE=%s\n", jsEngineName.ptr);
	if (argc < 3 || argc > 4) {
		stderr.writeln("Usage: pb740-dreader APPLICATION_DIR DOCUMENT_ROOT [MARKDOWN_FILE]");
		return 2;
	}
	auto home = argv[1].fromStringz.idup, docs = argv[2].fromStringz.idup;
	if (!home.isAbsolute || !docs.isAbsolute)
		return 2;
	auto display = new PocketBookDisplay;
	auto app = new UiController(UiPaths.fromRoot(home, docs), display,
			argc == 4 ? argv[3].fromStringz.idup : null);
	scope (exit)
		app.shutdown();
	return display.run(&app.event);
}
