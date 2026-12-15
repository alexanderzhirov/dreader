/// Compare actual pinned library values against the existing corpus digests
/// and exercise production highlight/KaTeX sessions with a reused realm.
module script_library_parity_test;
import pbengine.script;
import pbengine.highlight : HighlightSession, HighlightMode, HighlightedCode,
	HighlightMarkup, encodeHighlightMarkup, decodeHighlightMarkup;
import pbengine.katex : KatexSession;
import pbengine.jsbridge.module_pack : NativeModulePack;
import pbengine.js_result : JsResult;
import highlight_corpus_fixtures : highlightFixtures;
import std.json : parseJSON;
import std.digest.sha : sha256Of;
import std.digest : toHexString, LetterCase;
import std.conv : to;
import std.string : toStringz, fromStringz;
import std.stdio : writeln;

private immutable string[] formulas = [
	`a+b`, `x^2+\frac{1}{2}`, `\sqrt{1+x^2}`, `\sum_{k=1}^{n}k`,
	`\int_0^1 x^2\,dx`, `\alpha+\beta=\gamma`, `\mathbf{A}_i`,
	`\overline{AB}`, `\left(\frac{a}{b}\right)`, `\frac{\sqrt{x}}{1+y^2}`,
	`\begin{matrix}a&b\\c&d\end{matrix}`,
	`\begin{aligned}a&=b+c\\d&=e+f\end{aligned}`
];
private immutable string[] mathHashes = [
	"904040A28C196AD54F70F215DBFC17E3EDF51878512E0503D6B7417C46CDE66F",
	"76A035495621315F30F93222DF49C34AAB41AAD3339BEB3D87281B5F0B0BF453",
	"D00A7E58FEF52095F6ADB21680E24A5FDD2540A79CAE54D3385F8A448C2FF481",
	"7C94CD03A2400157FE515B4838313E65904A1631CC41BE93E66ABFD3922D2367",
	"CABF393ED4BB9AA2B33332FB4A5094250D997E9BEE72E7157BAD0135D16A9369",
	"70F8CA2EB35A81591C1274B4DA58EDC1E280288A807D045CC44EBA4ED2A7ED37",
	"D34F2D619F36E5EF23D9BAAD01DB97B02260DB8528760CAC6BB2FC8A41277464",
	"41A3FDB368FFF9C5E021F4D5B21D6C6CA5FB1E78683AA040EB1F55AE61B2503C",
	"FF9384B7E65426C172E06D65F1E4745B149BE9E9EB7D05AC0FE3CB71DB93B8A4",
	"8A61349CDE4F3123871507CC5EB4C67ECA1EE175120B716573DFF603FAD3AC7D",
	"4854BB8724866EF416BB5ADB1053A38EFAA6BE7200282FA9BBF4E9DB0B127B4E",
	"A930052305366757E84DFB0F8A59B9E4490688FC4697BE312529C8EEFFE4CB9B"
];

private void math(string pack)
{
	auto session = new KatexSession;
	scope (exit)
		session.close();
	assert(session.prepare(pack.toStringz), session.errorCString.fromStringz.idup);
	foreach (i, formula; formulas) {
		JsResult value;
		assert(session.render(formula, false, value), session.errorCString.fromStringz.idup);
		auto hash = toHexString(sha256Of(value.text));
		assert(hash == mathHashes[i], "MathML mismatch case " ~ i.to!string ~ ": " ~ hash);
		writeln("SCRIPT_KATEX case=", i, " bytes=", value.text.length, " sha256=", hash);
	}
	JsResult invalid;
	assert(!session.render(`\notAValidCommandForKaTeX`, false, invalid));
	import std.algorithm.searching : startsWith;

	assert(session.errorCString.fromStringz.startsWith("ParseError: KaTeX parse error"));
}

private void highlight(string pack)
{
	ExecutionLimits limits;
	limits.instructions = 128_000_000;
	limits.allocationBytes = 512 * 1024 * 1024;
	limits.validationSteps = 2_000_000;
	limits.bindings = 16_384;
	limits.callDepth = 96;
	limits.expressionDepth = 384;
	auto realm = new ScriptRealm(limits);
	scope (exit)
		closeScriptRealm(realm);
	auto sources = new NativeModulePack(pack);
	sources.registerInto(realm, "highlight.js");
	auto session = new HighlightSession;
	scope (exit)
		session.close();
	assert(session.prepare(pack.toStringz) && session.loadLibrary(),
			session.errorCString.fromStringz.idup);
	foreach (ref fixture; highlightFixtures()) {
		realm.registerModule(fixture.entry, fixture.operation);
		auto value = realm.get(realm.executeModule(fixture.entry), "result"w);
		auto result = parseJSON(value.asText.to!string);
		auto hash = toHexString!(LetterCase.lower)(sha256Of(result["html"].str));
		assert(result["language"].str == fixture.expectedLanguage && hash == fixture.expectedHash
				&& !result["illegal"].boolean, "Highlight HTML mismatch " ~ fixture.id);
		HighlightedCode code, verified;
		assert(session.highlight(fixture.source, code, fixture.automatic
				? HighlightMode.automatic : HighlightMode.explicitLanguage, fixture.language));
		assert(code.report.highlighted && code.report.detectedLanguage == fixture.expectedLanguage,
				session.errorCString.fromStringz.idup);
		assert(code.report.relevance == result["relevance"].toString.to!double);
		HighlightMarkup markup;
		assert(encodeHighlightMarkup(code, markup));
		assert(decodeHighlightMarkup(markup.text, fixture.source, verified)
				&& verified.report.spanCount == code.report.spanCount);
		writeln("SCRIPT_HIGHLIGHT case=", fixture.id, " relevance=",
				code.report.relevance, " sha256=", hash);
	}
}

int main(string[] args)
{
	if (args.length != 2)
		return 2;
	math(args[1]);
	highlight(args[1]);
	writeln("SCRIPT_LIBRARY_PARITY_PASS katex=12 highlight=6 engine=", scriptEngine);
	return 0;
}
