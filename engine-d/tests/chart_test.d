// Integration test of unmodified upstream Chart.js through D Canvas2D.
module chart_test;

import pbengine.chart : ChartSession, ChartStage;
import pbengine.script : Interpreter, parse, ValueKind, closeScriptRealm;
import pbengine.dom : byteEqual;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import core.stdc.stdio : printf, fprintf, stderr, snprintf;
import core.stdc.string : strcmp;
import core.sys.posix.time : timespec, clock_gettime, CLOCK_MONOTONIC;
import core.sys.posix.sys.resource : rusage, getrusage, RUSAGE_SELF;

private enum string barConfig = q"JSON
{
  "type":"bar",
  "data":{"labels":["Январь","Февраль","Март","Апрель"],"datasets":[
    {"label":"План","data":[3,8,5,7],"backgroundColor":"#444444","borderColor":"#111111","borderWidth":1},
    {"label":"Факт","data":[4,6,7,5],"backgroundColor":"#b0b0b0","borderColor":"#333333","borderWidth":1}
  ]},
  "options":{"plugins":{"title":{"display":true,"text":"Столбчатая диаграмма"},"legend":{"display":true}},
             "scales":{"y":{"beginAtZero":true}}}
}
JSON";
private enum string lineConfig = q"JSON
{
  "type":"line",
  "data":{"labels":["Пн","Вт","Ср","Чт","Пт"],"datasets":[
    {"label":"Значения","data":[3,7,4,9,6],"borderColor":"#222222","backgroundColor":"#444444",
      "borderWidth":3,"borderDash":[6,4],"pointRadius":5,"tension":0.24,"fill":false}
  ]},
  "options":{"plugins":{"title":{"display":true,"text":"Линейная диаграмма"},"legend":{"display":true}},
             "scales":{"y":{"beginAtZero":true}}}
}
JSON";
private enum string pieConfig = q"JSON
{
  "type":"pie",
  "data":{"labels":["Чтение","Теория","Практика","Повторение"],"datasets":[
    {"data":[18,35,22,25],"backgroundColor":["#292929","#666666","#a1a1a1","#d4d4d4"],
      "borderColor":"#ffffff","borderWidth":2}
  ]},
  "options":{"plugins":{"title":{"display":true,"text":"Круговая диаграмма"},"legend":{"display":true}}}
}
JSON";

private double now() @nogc nothrow
{
	timespec t;
	if (clock_gettime(CLOCK_MONOTONIC, &t) != 0)
		return 0;
	return cast(double) t.tv_sec * 1000 + t.tv_nsec / 1_000_000.0;
}

private struct ImageStats {
	size_t ink, dark, mid;
	ulong hash = 14695981039346656037UL;
}

private ImageStats statistics(const ref GraySurface surface) @nogc nothrow
{
	ImageStats stats;
	foreach (px; surface.pixels()) {
		if (px < 245)
			++stats.ink;
		if (px < 100)
			++stats.dark;
		if (px >= 100 && px < 220)
			++stats.mid;
		stats.hash = (stats.hash ^ px) * 1099511628211UL;
	}
	return stats;
}

private bool run(ChartSession session, const(char)[] config, const(char)* name,
		const(char)* outputDirectory, out ImageStats stats) nothrow
{
	GraySurface* surface;
	const start = now();
	if (!session.render(config, surface)) {
		fprintf(stderr, "FAIL render=%s stage=%u error=%s\n", name,
				cast(uint) session.stage, session.errorCString);
		return false;
	}
	const rendered = now();
	if (surface.width != 760 || surface.height != 500)
		return false;
	stats = statistics(*surface);
	if (stats.ink < 1000 || stats.dark < 100 || stats.mid < 100)
		return false;
	char[4096] output;
	const n = snprintf(output.ptr, output.length, "%s/%s.png", outputDirectory, name);
	if (n <= 0 || n >= output.length || !surface.writePng(output.ptr))
		return false;
	printf("CHART type=%s width=%u height=%u render_ms=%.3f png_ms=%.3f ink=%zu dark=%zu mid=%zu hash=%016llx jobs=%u geometry=%zu failures=%zu\n",
			name, surface.width, surface.height, rendered - start,
			now() - rendered, stats.ink, stats.dark, stats.mid, stats.hash,
			session.lastJsJobs, session.geometryQueries, session.geometryFailures);
	return true;
}

private bool numberFormatTest() nothrow
{
	enum script = q"JS
JSON.stringify([
 new Intl.NumberFormat('en-US',{maximumFractionDigits:2}).format(1.005),
 new Intl.NumberFormat('ru-RU',{minimumFractionDigits:2,maximumFractionDigits:2}).format(12345.67),
 new Intl.NumberFormat('en',{notation:'scientific',maximumFractionDigits:2}).format(0.00001234),
 new Intl.NumberFormat('ru',{style:'percent',maximumFractionDigits:1}).format(.125),
 new Intl.NumberFormat('en',{notation:'engineering',maximumFractionDigits:1}).format(999999),
 new Intl.NumberFormat('en',{signDisplay:'always'}).format(NaN),
 (()=>{try{new Intl.NumberFormat('zz-ZZ');return false}catch(e){return e instanceof RangeError}})()
])
JS";
	try {
		auto vm = new Interpreter;
		scope (exit)
			closeScriptRealm(vm);
		auto result = vm.execute(parse(script));
		return result.kind == ValueKind.text
			&& result.asText == `["1.01","12 345,67","1.23E-5","12,5 %","1E6","+NaN",true]`w;
	} catch (Exception)
		return false;
}

private bool fallbackTest(const(char)* original, const(char)* outputDirectory,
		ref Font regular, ref Font mono, ulong expectedHash)
{
	import std.file : read, write, remove;
	import std.path : buildPath;
	import std.string : fromStringz, toStringz;

	// Change one byte of trailing whitespace, not Chart.js semantics. This
	// triggers the digest mismatch while preserving the pinned pack layout.
	auto packed = cast(ubyte[]) read(original.fromStringz);
	if (packed.length < 20)
		return false;
	static uint read32(const(ubyte)[] bytes)
	{
		return cast(uint) bytes[0] | cast(uint) bytes[1] << 8 | cast(
				uint) bytes[2] << 16 | cast(uint) bytes[3] << 24;
	}

	const count = read32(packed[8 .. 12]);
	const end = 20UL + read32(packed[12 .. 16]) + read32(packed[16 .. 20]);
	if (count != 4 || end > packed.length || packed[cast(size_t) end - 1] != '\n')
		return false;
	packed[cast(size_t) end - 1] = ' ';
	const file = buildPath(outputDirectory.fromStringz, "changed-pack.pbm");
	write(file, packed);
	scope (exit)
		remove(file);
	auto session = new ChartSession;
	scope (exit)
		session.close();
	GraySurface* surface;
	if (!session.prepare(file.toStringz, regular, mono, 760, 500)
			|| session.pack.modules != count || session.pack.sourceBytes != 1_567_351
			|| !session.loadLibrary() || !session.render(barConfig, surface)
			|| statistics(*surface).hash != expectedHash)
		return false;
	printf("PASS Chart changed-source fallback, full registry, identical pixels\n");
	return true;
}

private int run(int argc, char** argv)
{

	if (argc != 5) {
		fprintf(stderr, "Usage: chart-test PACK REGULAR_FONT MONO_FONT OUTPUT_DIRECTORY\n");
		return 1;
	}
	if (!numberFormatTest()) {
		fprintf(stderr, "FAIL local numeric formatting regression\n");
		return 9;
	}
	Font regular, mono;
	if (!regular.open(argv[2], 16) || !mono.open(argv[3], 16))
		return 2;
	auto session = new ChartSession;
	scope (exit)
		session.close();
	const start = now();
	if (!session.prepare(argv[1], regular, mono, 760, 500)) {
		fprintf(stderr, "FAIL prepare stage=%u pack=%u offset=%zu error=%s\n", cast(uint) session.stage,
				cast(uint) session.packError.problem,
				session.packError.byteOffset, session.errorCString);
		return 3;
	}
	if (session.pack.modules != 2 || session.pack.sourceBytes != 209_529) {
		fprintf(stderr, "FAIL expected pinned Chart dependency closure\n");
		return 10;
	}
	const prepared = now();
	if (!session.loadLibrary()) {
		fprintf(stderr, "FAIL import stage=%u error=%s\n",
				cast(uint) session.stage, session.errorCString);
		return 4;
	}
	if (strcmp(session.chartVersion, "4.6.2") != 0) {
		fprintf(stderr, "FAIL unexpected Chart.js version %s\n", session.chartVersion);
		return 5;
	}
	printf("CHART version=%s modules=%u source_bytes=%zu prepare_ms=%.3f import_ms=%.3f\n", session.chartVersion,
			session.pack.modules, session.pack.sourceBytes, prepared - start, now() - prepared);
	ImageStats a, b, c;
	if (!run(session, barConfig, "bar", argv[4], a) || !run(session, lineConfig,
			"line", argv[4], b) || !run(session, pieConfig, "pie", argv[4], c))
		return 6;
	if (a.hash == b.hash || a.hash == c.hash || b.hash == c.hash || a.ink <= b.ink || c.ink <= b
			.ink) {
		fprintf(stderr, "FAIL charts do not contain distinct plotted pixels\n");
		return 7;
	}
	// Data is JSON, not executable code; invalid input cannot be passed to
	// the evaluator by concatenating an arbitrary JavaScript expression.
	GraySurface* bad;
	if (session.render("(() => {throw Error('not data')})()", bad) || bad !is null)
		return 8;
	// Run the fallback separately after reporting the pinned-path timings.
	rusage usage;
	getrusage(RUSAGE_SELF, &usage);
	printf("CHART_TEST PASS peak_rss_kib=%ld total_ms=%.3f\n", usage.ru_maxrss, now() - start);
	session.close();
	if (!fallbackTest(argv[1], argv[4], regular, mono, a.hash)) {
		fprintf(stderr, "FAIL changed-source Chart pack fallback\n");
		return 11;
	}
	return 0;
}

int main(string[] args)
{
	import std.string : toStringz;

	auto argv = new char*[args.length + 1];
	foreach (i, arg; args)
		argv[i] = cast(char*) arg.toStringz();
	return run(cast(int) args.length, argv.ptr);
}
