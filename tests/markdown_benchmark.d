/// Measure parser/model work only, not file IO or rendering.
module markdown_benchmark;

import reader.runtime_entry : RuntimeEntry;

mixin RuntimeEntry!applicationMain;
import reader.markdown;
import reader.markdown.parser : parseMarkdownReference;
import reader.markdown.native.parser : parseMarkdownNative;
import core.stdc.stdio : printf, fopen, fclose, fseek, ftell, fread, SEEK_END, SEEK_SET;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : strcmp;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC, CLOCK_PROCESS_CPUTIME_ID;
import core.sys.posix.sys.resource : rusage, getrusage, RUSAGE_SELF;

nothrow:
private double ms(int clock)
{
	timespec t;
	if (clock_gettime(clock, &t))
		return 0;
	return t.tv_sec * 1000.0 + t.tv_nsec / 1e6;
}

private int applicationMain(int argc, char** argv)
{
	if (argc != 3)
		return 2;
	const native = strcmp(argv[1], "native") == 0;
	if (!native && strcmp(argv[1], "reference") != 0)
		return 2;
	auto f = fopen(argv[2], "rb");
	if (f is null)
		return 1;
	scope (exit)
		fclose(f);
	if (fseek(f, 0, SEEK_END))
		return 1;
	const len = ftell(f);
	if (len < 0 || len > maxMarkdownBytes || fseek(f, 0, SEEK_SET))
		return 1;
	auto input = cast(char*) malloc(cast(size_t) len + 1);
	if (input is null)
		return 1;
	scope (exit)
		free(input);
	if (fread(input, 1, cast(size_t) len, f) != cast(size_t) len)
		return 1;
	Document doc;
	scope (exit)
		destroyDocument(doc);
	foreach (n; 0 .. 11) {
		const wall = ms(CLOCK_MONOTONIC), cpu = ms(CLOCK_PROCESS_CPUTIME_ID);
		const ok = native ? parseMarkdownNative(input[0 .. len], doc) : parseMarkdownReference(
				input[0 .. len], doc);
		const duration = ms(CLOCK_MONOTONIC) - wall, cpuDuration = ms(CLOCK_PROCESS_CPUTIME_ID)
			- cpu;
		if (!ok) {
			printf("FAIL %s\n", markdownError());
			return 1;
		}
		if (n)
			printf("BENCH backend=%s sample=%d wall_ms=%.3f cpu_ms=%.3f sections=%zu headings=%zu source=%zu\n",
					argv[1], n, duration,
					cpuDuration, doc.sectionCount, doc.headingCount, doc.sourceBytes);
		destroyDocument(doc);
	}
	rusage rss;
	if (!getrusage(RUSAGE_SELF, &rss))
		printf("PEAK_RSS_KIB %lld\n", cast(long) rss.ru_maxrss);
	return 0;
}
