module drawio_test;
import pbengine.drawio;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import core.stdc.stdio : printf, puts, fopen, fclose, fseek, ftell, fread,
	SEEK_END, SEEK_SET, snprintf;
import core.stdc.stdlib : malloc, free;
import std.algorithm.searching : count;
import std.algorithm.comparison : equal;

private enum plain = q"XML
<mxGraphModel><root>
<mxCell id="0"/><mxCell id="1" parent="0"/>
<mxCell id="a" parent="1" vertex="1" value="Начало" style="ellipse;fillColor=#dddddd;strokeColor=#111111"><mxGeometry x="20" y="20" width="120" height="60" as="geometry"/></mxCell>
<mxCell id="b" parent="1" vertex="1" value="&lt;b&gt;Проверка&lt;/b&gt;" style="rhombus;html=1;fillColor=#ffffff"><mxGeometry x="260" y="100" width="140" height="90" as="geometry"/></mxCell>
<mxCell id="c" parent="1" vertex="1" value="Данные" style="shape=cylinder;fillColor=#efefef"><mxGeometry x="80" y="240" width="140" height="100" as="geometry"/></mxCell>
<mxCell id="e" parent="1" edge="1" source="a" target="b" value="Да" style="edgeStyle=orthogonalEdgeStyle;endArrow=block;strokeColor=#000000"><mxGeometry relative="1" as="geometry"><Array as="points"><mxPoint x="200" y="50"/><mxPoint x="200" y="145"/></Array></mxGeometry></mxCell>
<mxCell id="f" parent="1" edge="1" source="b" target="c" style="dashed=1;endArrow=open"><mxGeometry relative="1" as="geometry"/></mxCell>
</root></mxGraphModel>
XML";
private bool readFile(const(char)* path, out char* data, out size_t n) nothrow
{
	auto f = fopen(path, "rb");
	if (f is null)
		return false;
	scope (exit)
		fclose(f);
	if (fseek(f, 0, SEEK_END) != 0)
		return false;
	const size = ftell(f);
	if (size <= 0 || size > maxDrawioBytes || fseek(f, 0, SEEK_SET) != 0)
		return false;
	n = cast(size_t) size;
	data = cast(char*) malloc(n);
	if (data is null)
		return false;
	if (fread(data, 1, n, f) != n) {
		free(data);
		data = null;
		return false;
	}
	return true;
}

private bool check(bool ok, const(char)* issue) nothrow
{
	if (!ok)
		printf("FAIL drawio %s\n", issue);
	return ok;
}

private bool run(ref DrawioDocument doc, uint page, ref Font regular, ref Font mono,
		const(char)* folder, const(char)* name, out ulong hash) nothrow
{
	GraySurface surface;
	if (!surface.create(760, 500))
		return false;
	DrawioReport report;
	if (!renderDrawio(doc, page, surface, regular, &mono, report)) {
		printf("FAIL drawio render page=%u error=%u offset=%zu\n", page,
				cast(uint) report.error, doc.xmlOffset);
		return false;
	}
	const ink = surface.pixels.count!(p => p < 200);
	if (!report.vertices || !report.edges || !report.labels || ink < 1000 || report.partial) {
		printf("FAIL ink=%zu partial=%u styles=%zu shapes=%zu edges=%zu labels=%zu\n",
				ink, cast(uint) report.partial, report.unsupportedStyles,
				report.unsupportedShapes, report.unsupportedEdges, report.unsupportedLabels);
		return false;
	}
	hash = 14695981039346656037UL;
	foreach (p; surface.pixels)
		hash = (hash ^ p) * 1099511628211UL;
	char[4096] path;
	const n = snprintf(path.ptr, path.length, "%s/%s.png", folder, name);
	if (n < 0 || n >= path.length || !surface.writePng(path.ptr))
		return false;
	printf("DRAWIO page=%u/%u cells=%zu vertices=%zu edges=%zu labels=%zu ink=%zu hash=%016llx\n", page + 1,
			report.pageCount, report.cells, report.vertices, report.edges,
			report.labels, ink, hash);
	return true;
}

private int run(int argc, char** argv)
{

	if (argc != 5) {
		puts("Usage: drawio-test FIXTURE.xml REGULAR MONO OUTPUT_DIR");
		return 2;
	}
	Font regular, mono;
	if (!regular.open(argv[2], 20) || !mono.open(argv[3], 20))
		return 1;
	char* bytes;
	size_t n;
	if (!readFile(argv[1], bytes, n))
		return 1;
	scope (exit)
		free(bytes);
	DrawioDocument document;
	if (!check(document.open(bytes[0 .. n]) && document.pageCount == 2
			&& document.pageName(0) == "Страница 1", "compressed multi-page parse")) {
		printf("error=%u offset=%zu\n", cast(uint) document.error, document.xmlOffset);
		return 1;
	}
	ulong a, b, c;
	if (!run(document, 0, regular, mono, argv[4], "drawio-page-1", a)
			|| !run(document, 1, regular, mono, argv[4], "drawio-page-2", b) || a == b)
		return 1;
	if (!document.open(plain) || document.pageCount != 1 || !run(document, 0,
			regular, mono, argv[4], "drawio-native-shapes", c))
		return 1;
	if (document.open("<!DOCTYPE x [<!ENTITY ext SYSTEM 'file:///etc/passwd'>]><mxfile/>")
			|| document.open("<mxfile><diagram></mxfile>"))
		return 1;
	if (!document.open("<mxfile><diagram>invalid64!!!</diagram></mxfile>"))
		return 1;
	GraySurface s;
	if (!s.create(300, 200))
		return 1;
	DrawioReport report;
	if (renderDrawio(document, 0, s, regular, &mono, report)
			|| report.error != DrawioError.compression)
		return 1;
	puts(
			"DRAWIO_TEST PASS compressed and XML pages, real shapes/edges/text, explicit invalid input");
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
