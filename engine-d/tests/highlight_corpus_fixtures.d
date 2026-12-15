/// Highlight.js source fixtures and their exact operation modules for the
/// library parity test; embedded, so it needs only the local library pack.
module highlight_corpus_fixtures;
import std.json : JSONValue, parseJSON;
import std.conv : to;

struct HighlightFixture {
	string id, language, source, expectedLanguage, expectedHash;
	string entry;
	bool automatic;

	string operation() const
	{
		const quoted = JSONValue(source).toString;
		const expression = automatic ? "hl.highlightAuto(" ~ quoted ~ ")" : "hl.highlight(" ~ quoted
			~ ",{language:" ~ JSONValue(language).toString ~ ",ignoreIllegals:true})";
		return "import hl from './highlight.js';\nconst r=" ~ expression
			~ ";\nexport const result=JSON.stringify({version:hl.versionString,language:r.language,"
			~ "html:r.value,illegal:r.illegal,relevance:r.relevance});\n";
	}
}

HighlightFixture[] highlightFixtures()
{
	import std.format : format;

	auto data = parseJSON(import("highlight-corpus.json")).array;
	HighlightFixture[] result;
	foreach (i, ref item; data) {
		HighlightFixture f;
		f.id = item["id"].str;
		f.automatic = item["language"].isNull;
		if (!f.automatic)
			f.language = item["language"].str;
		f.source = item["source"].str;
		f.entry = format("highlight-case-%03d.js", i);
		if (auto h = "expected_html_sha256" in item.object)
			f.expectedHash = h.str;
		if (auto l = "expected_language" in item.object)
			f.expectedLanguage = l.str;
		result ~= f;
	}
	return result;
}
