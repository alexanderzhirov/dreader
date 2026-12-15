/// Check cache limit arguments, immediate trimming and namespace-only clearing.
import core.sys.posix.stdlib : mkdtemp;
import std.file : write, mkdir, dirEntries, SpanMode, rmdirRecurse, symlink,
	isSymlink, exists, isDir;
import std.path : buildPath;
import std.string : fromStringz, toStringz;
import std.stdio : writeln;
import reader.native_diagrams : CacheLimits, DiagramCache, nativeDiagramVersion,
	SvgData, CacheStatus;
import reader.native_diagrams.limits_cli : CacheLimitArguments, parseCacheLimits;
import ui.settings.cache_control : clearCache, applyCacheLimits;

private enum string svg = `<svg xmlns="http://www.w3.org/2000/svg"><text>test</text></svg>`;

void main()
{
	CacheLimits limits = CacheLimits(1024 * 1024, 2);
	CacheLimitArguments arguments;
	CacheLimits decoded;
	assert(arguments.format(limits));
	assert(parseCacheLimits(arguments.bytes.ptr, arguments.entries.ptr, decoded));
	assert(decoded == limits);
	assert(!parseCacheLimits("0", "1", decoded));
	assert(!parseCacheLimits("18446744073709551616", "1", decoded));
	assert(!parseCacheLimits("1048576", "1025", decoded));
	assert(!parseCacheLimits("+1048576", "2", decoded));

	auto pattern = "/tmp/dreader-ui-cache-XXXXXX\0".dup;
	auto temporary = mkdtemp(pattern.ptr);
	assert(temporary !is null);
	auto directory = temporary.fromStringz.idup;
	scope (exit)
		rmdirRecurse(directory);
	auto privateDirectory = buildPath(directory, "cache");
	mkdir(privateDirectory);
	auto expected = ["first", "second", "third", "fourth"];
	auto cache = new DiagramCache;
	assert(cache.configure(privateDirectory.toStringz));
	foreach (source; expected)
		assert(cache.store(source, svg));
	assert(cache.limits == CacheLimits.init);

	auto outside = buildPath(directory, "outside.txt");
	write(outside, "untouched");
	auto unrelated = buildPath(privateDirectory, "README.txt");
	auto malformed = buildPath(privateDirectory, ".native-svg-0000000000000000.cache");
	auto link = buildPath(privateDirectory, ".native-svg-0000000000000001.cache");
	auto subdirectory = buildPath(privateDirectory, ".native-svg-0000000000000002.cache");
	auto directoryLink = buildPath(directory, "cache-link");
	write(unrelated, "unrelated");
	write(malformed, "not a record");
	symlink(outside, link);
	symlink(privateDirectory, directoryLink);
	mkdir(subdirectory);

	assert(applyCacheLimits(privateDirectory, limits));
	size_t remaining;
	foreach (source; expected) {
		SvgData result;
		if (cache.load(source, result, false) == CacheStatus.hit)
			++remaining;
	}
	assert(remaining == 2);
	size_t removed;
	assert(!clearCache(directoryLink, removed) && removed == 0);
	assert(clearCache(privateDirectory, removed) && removed == 2);
	foreach (source; expected) {
		SvgData result;
		assert(cache.load(source, result, false) == CacheStatus.miss);
	}
	assert(exists(outside) && exists(unrelated) && exists(malformed));
	assert(isSymlink(link) && isDir(subdirectory));
	assert(clearCache(privateDirectory, removed) && removed == 0);
	assert(cache.configure(privateDirectory.toStringz, nativeDiagramVersion, limits));
	assert(cache.limits == limits);
	foreach (source; expected)
		assert(cache.store(source, svg));
	remaining = 0;
	foreach (source; expected) {
		SvgData result;
		if (cache.load(source, result, false) == CacheStatus.hit)
			++remaining;
	}
	assert(remaining == 2);
	assert(applyCacheLimits(privateDirectory, CacheLimits(1, 2)));
	foreach (source; expected) {
		SvgData result;
		assert(cache.load(source, result, false) == CacheStatus.miss);
	}
	writeln("UI_CACHE_POLICY_TEST PASS");
}
