// Isolated reusable QuickJS session for upstream highlight.js. No DOM or
// document scripts execute in this VM; its only input is typed source text.
module pbengine.highlight.session;

import pbengine.script : Interpreter, ExecutionLimits, Program, Value,
	ValueKind, parse, JsError, ErrorKind, Span;
import pbengine.script : closeScriptRealm;
import pbengine.jsbridge.module_pack : NativeModulePack, NativeModulePackError;
import pbengine.jsbridge.session_support : SessionDiagnostic, settledResult;
import pbengine.jsbridge.local_console : LocalConsoleHost;
import pbengine.modules.types : ModulePackStats, ModulePackDiagnostic;
import pbengine.highlight.model;
import pbengine.highlight.invocation : validUtf8;
import pbengine.highlight.fragment : parseHighlighted, makeRaw, validLanguage;
import core.stdc.math : isfinite;
import std.conv : to;

private enum entry = "reader-highlight.js";
private string jsStrings(const string[] names)
{
	string list = "[";
	foreach (i, name; names)
		list ~= (i ? ",'" : "'") ~ name ~ "'";
	return list ~ "]";
}
/// Automatic-detection settings for the bootstrap, generated from the D
/// constants that also version the cached automatic results.
private enum automaticSettings = "const automaticLanguages=" ~ jsStrings(automaticLanguages) ~ ";\n"
	~ "const automaticMinimumRelevance=" ~ automaticMinimumRelevance.to!string ~ ";\n";
private enum bootstrap = q"JS
import hl from './highlight.js';
if(!hl||typeof hl.highlight!=='function'||typeof hl.highlightAuto!=='function'||
    typeof hl.getLanguage!=='function'||hl.versionString!=='11.12.0')
    throw Error('Expected official highlight.js 11.12.0');
export const version=hl.versionString;
JS" ~ automaticSettings ~ q"JS
// Automatic detection tries only the reader's common languages (public
// highlightAuto languageSubset API); every one must exist in the bundle.
// A weak best match stays plain text rather than a wrong colouring.
for(const name of automaticLanguages)
    if(!hl.getLanguage(name))throw Error('highlight.js lacks automatic language '+name);
export function render(automatic,language,code) {
    if(!automatic&&!hl.getLanguage(language))return 'U';
    // Raw HTML preprocessing normalizes CR and CRLF. In that known case
    // decorated spans cannot preserve the exact original document bytes.
    if(code.includes('\r'))return 'R';
    const r=automatic?hl.highlightAuto(code,automaticLanguages):hl.highlight(code,{language,ignoreIllegals:true});
    if(!r||typeof r.value!=='string'||r.illegal)return 'I';
    if(!r.language||(automatic&&r.relevance<automaticMinimumRelevance))return 'N';
    return {language:r.language,relevance:r.relevance,markup:r.value};
}
JS";
private enum invoke = "__pbHighlightRender(__pbHighlightAutomatic,__pbHighlightLanguage,__pbHighlightInput)";

enum HighlightStage : ubyte {
	none,
	vm,
	platform,
	pack,
	importLibrary,
	ready,
	run
}

enum HighlightMode : ubyte {
	automatic,
	explicitLanguage,
	plainText
}

final class HighlightSession {
	private Interpreter vm;
	private LocalConsoleHost console;
	private Program renderProgram;
	private SessionDiagnostic diagnostic;
	private bool loaded;
	ModulePackStats pack;
	ModulePackDiagnostic packDiagnostic;
	HighlightStage stage;

	void close() nothrow
	{
		if (console !is null)
			console.close();
		if (vm !is null)
			try
				closeScriptRealm(vm);
			catch (Exception failure)
				diagnostic.capture(vm, failure);
		console = null;
		vm = null;
		renderProgram = Program.init;
		loaded = false;
		stage = HighlightStage.none;
	}

	@property bool ready() const nothrow
	{
		return loaded;
	}

	const(char)* errorCString() const nothrow
	{
		return diagnostic.errorCString;
	}

	bool prepare(const(char)* packPath) nothrow
	{
		if (vm !is null)
			return false;
		diagnostic.clear();
		pack = ModulePackStats.init;
		packDiagnostic = ModulePackDiagnostic.init;
		try {
			stage = HighlightStage.vm;
			ExecutionLimits limits;
			// Finite profile proven on PB740 for unrestricted highlightAuto.
			// This is cumulative evaluation accounting, not a heap limit.
			// The existing isolated worker also retains its OS watchdog.
			limits.instructions = 128_000_000;
			limits.allocationBytes = 512 * 1024 * 1024;
			limits.validationSteps = 2_000_000;
			limits.bindings = 16_384;
			limits.callDepth = 96;
			limits.expressionDepth = 384;
			vm = new Interpreter(limits);
			stage = HighlightStage.platform;
			console = new LocalConsoleHost(vm);
			console.install();
			stage = HighlightStage.pack;
			auto sources = new NativeModulePack(packPath);
			sources.registerInto(vm, "highlight.js");
			pack = sources.stats();
			return true;
		} catch (Exception e) {
			if (auto bundle = cast(NativeModulePackError) e)
				packDiagnostic = bundle.diagnostic;
			diagnostic.capture(vm, e);
			return false;
		}
	}

	bool loadLibrary() nothrow
	{
		if (loaded || vm is null)
			return false;
		stage = HighlightStage.importLibrary;
		diagnostic.clear();
		try {
			vm.registerModule(entry, bootstrap);
			auto ns = vm.executeModule(entry);
			auto libraryVersion = vm.get(ns, "version"w);
			if (libraryVersion.kind != ValueKind.text || libraryVersion.asText != "11.12.0"w)
				throw new JsError(ErrorKind.type, Span.init, "Unexpected highlight.js version");
			vm.bind("__pbHighlightRender", vm.get(ns, "render"w));
			renderProgram = parse(invoke);
			loaded = true;
			stage = HighlightStage.ready;
			return true;
		} catch (Exception e) {
			diagnostic.capture(vm, e);
			return false;
		}
	}

	private HighlightDisposition render(const(char)[] source, HighlightMode mode,
			const(char)[] language, ref HighlightedCode result)
	{
		const automatic = mode == HighlightMode.automatic;
		// Data bindings are never compiled from Markdown. Unbind them even
		// after a rejected execution so a session cannot retain old inputs.
		vm.bind("__pbHighlightInput", Value.text(source.to!wstring));
		scope (exit)
			vm.unbindHost("__pbHighlightInput");
		vm.bind("__pbHighlightLanguage", Value.text(automatic ? ""w : language.to!wstring));
		scope (exit)
			vm.unbindHost("__pbHighlightLanguage");
		vm.bind("__pbHighlightAutomatic", Value.boolean(automatic));
		scope (exit)
			vm.unbindHost("__pbHighlightAutomatic");
		auto response = settledResult(vm.execute(renderProgram));
		if (response.kind == ValueKind.text) {
			if (response.asText == "U"w)
				return HighlightDisposition.rawUnknownLanguage;
			if (response.asText == "N"w)
				return HighlightDisposition.rawAutoUncertain;
			if (response.asText == "R"w)
				return HighlightDisposition.rawInvalidMarkup;
			return HighlightDisposition.rawLibraryFailure;
		}
		// Typed fields replace the old NUL-delimited ToString transfer.
		if (response.kind != ValueKind.object)
			return HighlightDisposition.rawInvalidMarkup;
		auto detected = vm.get(response, "language"w);
		auto score = vm.get(response, "relevance"w);
		auto markup = vm.get(response, "markup"w);
		if (detected.kind != ValueKind.text || score.kind != ValueKind.number
				|| markup.kind != ValueKind.text || !isfinite(score.asNumber))
			return HighlightDisposition.rawInvalidMarkup;
		auto name = detected.asText.to!string;
		if (!validLanguage(name))
			return HighlightDisposition.rawInvalidMarkup;
		auto text = markup.asText.to!string;
		if (!parseHighlighted(text, source, result))
			return HighlightDisposition.rawInvalidMarkup;
		result.report.language[0 .. name.length] = name;
		result.report.languageLength = name.length;
		result.report.relevance = score.asNumber;
		return HighlightDisposition.highlighted;
	}

	/// Every valid source produces either verified highlighted spans or an
	/// explicit raw fallback. Invalid UTF-8, oversized source ownership or
	/// failed native allocation returns false; destination remains intact.
	bool highlight(const(char)[] source, ref HighlightedCode destination,
			HighlightMode mode = HighlightMode.automatic, const(char)[] language = null) nothrow
	{
		if (source.length > maxRawCodeBytes || !validUtf8(source))
			return false;
		HighlightedCode result;
		result.report.sourceBytes = source.length;
		HighlightDisposition fallback = HighlightDisposition.rawLibraryFailure;
		if (mode == HighlightMode.plainText || !source.length)
			fallback = HighlightDisposition.rawDisabled;
		else if (source.length > maxHighlightCodeBytes)
			fallback = HighlightDisposition.rawLimit;
		else if (mode == HighlightMode.explicitLanguage && !validLanguage(language))
			fallback = HighlightDisposition.rawUnknownLanguage;
		else if (!loaded)
			fallback = HighlightDisposition.rawLibraryUnavailable;
		else {
			stage = HighlightStage.run;
			diagnostic.clear();
			try {
				fallback = render(source, mode, language, result);
				if (fallback == HighlightDisposition.rawLibraryFailure)
					diagnostic.set("Local highlight.js returned no valid result");
			} catch (Exception e) {
				diagnostic.capture(vm, e);
				fallback = HighlightDisposition.rawLibraryFailure;
			}
			stage = HighlightStage.ready;
			if (fallback == HighlightDisposition.highlighted) {
				result.report.disposition = fallback;
				destination.takeFrom(result);
				return true;
			}
		}
		if (!makeRaw(source, fallback, result))
			return false;
		destination.takeFrom(result);
		return true;
	}
}
