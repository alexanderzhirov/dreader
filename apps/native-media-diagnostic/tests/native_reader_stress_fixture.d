/// Deterministic, large local Markdown fixture used by the headless reader
/// stress test. No generated source or image is shipped in the application.
module native_reader_stress_fixture;

import dreader.media.controller : QueueKind;
import std.array : appender;
import std.conv : to;
import std.file : copy, mkdir, write;
import std.format : format;
import std.path : buildPath;

enum size_t stressUnits = 16;
enum size_t extraMedia = 3;

struct StressTarget {
	size_t section;
	QueueKind kind;
	size_t unit; // stressUnits = supplementary media, always selected
}

struct StressFixture {
	string path;
	size_t sections;
	StressTarget[] targets;
	StressTarget[] repeats;
	size_t[] readings;
	string searchMarker;
}

private string diagram(size_t i)
{
	// Include a real ELK import in the last unit; the other diagrams are
	// distinct ordinary Mermaid sources with identical semantic complexity.
	const prefix = i + 1 == stressUnits
		? "---\nconfig:\n  layout: elk\n---\nflowchart LR\n" : "flowchart TD\n";
	return prefix ~ format!" A[\"Раздел %s\"] --> B{\"Чтение\"}\n B --> C[\"Текст %s\"]\n B --> D[\"Формула\"]\n C --> E[\"Готово\"]\n D --> E\n"(
			i, i);
}

private string formula(size_t i)
{
	return format!"\\frac{%s}{%s} + \\sqrt{x^{2}+%s}"(i + 1, i + 2, i + 3);
}

private string code(size_t i)
{
	return format!"// Local stress code %s\nconst page = {index: %s, text: \"Привет\"};\nconst values = [page.index, page.index + 1];\nfunction total(xs) { return xs.reduce((a,b) => a+b, 0); }\nconst answer = total(values);\n"(
			i, i);
}

private void appendReading(ref typeof(appender!string()) source, size_t section, bool images = false)
{
	const marker = format!"stress_read_%s"(section);
	source.put(marker ~ " — уникальная текстовая закладка.\n\n");
	if (images) {
		source.put(
				"![PNG](assets/local.png)\n\n![JPEG](assets/local.jpg)\n\n![SVG](assets/local.svg)\n\n");
	}
	foreach (p; 0 .. 36) {
		source.put(format!"Абзац %s. Читаем локальный Markdown и перелистываем во время фоновой отрисовки. Текст не зависит от JavaScript. Local offline reader page %s.\n\n"(
				p, section));
	}
	source.put("| Компонент | Проверка | Значение |\n|:---|:---:|---:|\n| Документ | локально | 42 |\n| Кеш | чтение | 17 |\n\n");
}

StressFixture createStressFixture(string output, string assetDirectory)
{
	auto result = StressFixture.init;
	result.path = buildPath(output, "long-reader.dat");
	const assets = buildPath(output, "assets");
	mkdir(assets);
	foreach (name; ["local.png", "local.jpg", "local.svg"])
		copy(buildPath(assetDirectory, name), buildPath(assets, name));

	auto source = appender!string();
	source.reserve(240_000);
	source.put(
			"# Длительное чтение и локальные изображения\n\n");
	appendReading(source, 0, true);
	result.readings ~= 0;
	size_t nextSection = 1;
	void heading(string title)
	{
		source.put("## " ~ title ~ "\n\n");
	}

	void addTarget(QueueKind kind, size_t unit, string title, string body, bool repeat = false)
	{
		heading(title);
		source.put(body ~ "\n\n");
		const item = StressTarget(nextSection++, kind, unit);
		if (repeat)
			result.repeats ~= item;
		else
			result.targets ~= item;
	}

	void textSection(string title)
	{
		heading(title);
		result.readings ~= nextSection;
		appendReading(source, nextSection);
		++nextSection;
	}

	foreach (i; 0 .. stressUnits) {
		addTarget(QueueKind.mermaid, i, format!"Mermaid схема %s"(i),
				"\x60\x60\x60mermaid\n" ~ diagram(i) ~ "\x60\x60\x60");
		textSection(format!"Первое чтение %s"(i));
		addTarget(QueueKind.math, i, format!"KaTeX формула %s"(i),
				"$$\n" ~ formula(i) ~ "\n$$");
		addTarget(QueueKind.highlight, i, format!"JavaScript код %s"(i),
				"\x60\x60\x60javascript\n" ~ code(i) ~ "\x60\x60\x60");
		textSection(format!"Второе чтение %s"(i));
	}
	addTarget(QueueKind.chart, stressUnits, "Реальный Chart.js", "\x60\x60\x60chart\n" ~ `{"type":"bar","data":{"labels":["A","B","C"],"datasets":[{"label":"Стресс","data":[3,7,5],"backgroundColor":"#444444"}]},"options":{"plugins":{"title":{"display":true,"text":"Local"} }}}` ~ "\n\x60\x60\x60");
	addTarget(QueueKind.inlineMath, stressUnits, "Формула внутри строки",
			"До формулы $x^2+\\frac{17}{19}$ после формулы. Local inline math.");
	addTarget(QueueKind.drawio, stressUnits, "Локальная схема Draw.io", "\x60\x60\x60drawio\n" ~ `<mxfile><diagram id="stress" name="Page"><mxGraphModel><root><mxCell id="0"/><mxCell id="1" parent="0"/><mxCell id="2" value="Local" style="rounded=0;whiteSpace=wrap;html=0;" vertex="1" parent="1"><mxGeometry x="10" y="10" width="120" height="60" as="geometry"/></mxCell><mxCell id="3" value="Reader" style="rounded=1;whiteSpace=wrap;html=0;" vertex="1" parent="1"><mxGeometry x="180" y="10" width="120" height="60" as="geometry"/></mxCell><mxCell id="4" style="endArrow=classic;" edge="1" source="2" target="3" parent="1"><mxGeometry relative="1" as="geometry"/></mxCell></root></mxGraphModel></diagram></mxfile>` ~ "\n\x60\x60\x60");
	// Exact duplicate source in different document sections: content cache
	// must hit without launching a second worker or carrying DOM identity.
	addTarget(QueueKind.mermaid, 0, "Повтор первой схемы",
			"\x60\x60\x60mermaid\n" ~ diagram(0) ~ "\x60\x60\x60", true);
	addTarget(QueueKind.math, 0, "Повтор первой формулы",
			"$$\n" ~ formula(0) ~ "\n$$", true);
	addTarget(QueueKind.highlight, 0, "Повтор первого кода",
			"\x60\x60\x60javascript\n" ~ code(0) ~ "\x60\x60\x60", true);
	result.sections = nextSection;
	result.searchMarker = format!"stress_read_%s"(result.readings[$ - 1]);
	write(result.path, source[]); // immutable UTF-8 source, no random input
	return result;
}

/// Full host exercises all 48 distinct per-unit requests and supplementary
/// media. ARM smoke retains the exact same large document model, rendering
/// two neighboring units, an additional ordinary Mermaid to exercise lane
/// reuse, and the last (ELK) unit plus supplements.
StressTarget[] selectedTargets(const ref StressFixture fixture, bool smoke)
{
	StressTarget[] result;
	// Group by library to give each worker lane repeated consecutive
	// requests of the same kind, rather than claiming reuse across types.
	foreach (kind; [
		QueueKind.mermaid, QueueKind.math, QueueKind.highlight,
		QueueKind.chart, QueueKind.inlineMath, QueueKind.drawio
	]) {
		foreach (item; fixture.targets) {
			if (item.kind != kind)
				continue;
			if (smoke && item.unit != stressUnits && item.unit != 0
					&& item.unit != 1 && item.unit != stressUnits - 1
					&& !(kind == QueueKind.mermaid && item.unit == 2))
				continue;
			result ~= item;
		}
	}
	return result;
}
