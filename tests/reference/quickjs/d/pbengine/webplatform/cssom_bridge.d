/// Local CSSOM rule lists, validated by the D CSS parser. No stylesheet
/// loading/network or browser document state.
module pbengine.webplatform.cssom_bridge;
import pbengine.webplatform.cssom : cssOmGlue;
import pbengine.js : JsVm, JsResult;
import pbengine.css.local : collectCssRules, LocalCssReport;
import pbengine.css.model : CssDiagnostic;
import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcmp, strlen;

private struct State {
	char* rules;
}

private extern (C) void cssOmRelease(void* opaque) @nogc nothrow
{
	auto state = cast(State*) opaque;
	free(state.rules);
	free(state);
}

private extern (C) int cssOmInvoke(void* opaque, size_t argc,
		const(char*)* argv, const(size_t)* sizes, const(char)** output, size_t* length) nothrow
{
	auto state = cast(State*) opaque;
	if (argc != 2 || sizes[0] != 1 || (argv[0][0] != '1' && argv[0][0] != '0'))
		return 0;
	free(state.rules);
	state.rules = null;
	CssDiagnostic issue;
	LocalCssReport report;
	if (!collectCssRules(argv[1][0 .. sizes[1]], argv[0][0] == '1', state.rules,
			*length, issue, report)) {
		*output = issue.message is null ? "Invalid CSS rule".ptr : issue.message;
		*length = strlen(*output);
		return 0;
	}
	*output = state.rules;
	return 1;
}

bool bindCssOm(JsVm vm) @nogc nothrow
{
	auto state = cast(State*) malloc(State.sizeof);
	if (state is null)
		return false;
	*state = State.init;
	if (!vm.registerHost("__pbCssOM", state, &cssOmInvoke, &cssOmRelease)) {
		free(state);
		return false;
	}
	JsResult result;
	return vm.eval(cssOmGlue, result);
}
