/// Explicit local application resources. Paths are data, never shell source.
module ui.paths;
import std.file : mkdirRecurse, exists, isDir;
import std.path : isAbsolute, buildPath, absolutePath;
import ui.screenshot : screenshotDirectory;

struct UiPaths {
	string home, documents, state, cache, screens;
	string regular, mono, mathFonts, mermaidPack, mediaPack, worker;
	static UiPaths fromRoot(string home, string documents)
	{
		home = home.absolutePath;
		documents = documents.absolutePath;
		UiPaths p;
		p.home = home;
		p.documents = documents;
		p.state = buildPath(home, ".state");
		p.cache = buildPath(home, ".cache");
		p.screens = screenshotDirectory(documents);
		const resources = buildPath(home, "resources");
		p.regular = buildPath(resources, "fonts", "OpenSans-Variable.ttf");
		p.mono = buildPath(resources, "fonts", "JetBrainsMono-Regular.ttf");
		p.mathFonts = buildPath(resources, "math-fonts");
		p.mermaidPack = buildPath(resources, "mermaid", "mermaid.pbm");
		p.mediaPack = buildPath(resources, "render-libs", "libraries.pbm");
		p.worker = buildPath(home, "bin", "pb740-native-media-worker");
		return p;
	}

	bool prepare() const
	{
		try {
			if (!documents.isAbsolute || !documents.isDir || !worker.exists
					|| !regular.exists || !mono.exists || !mermaidPack.exists
					|| !mediaPack.exists || !mathFonts.isDir)
				return false;
			mkdirRecurse(state);
			mkdirRecurse(cache);
			return state.isDir && cache.isDir;
		} catch (Exception) {
			return false;
		}
	}
}
