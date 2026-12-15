// Local, deterministic numeric formatting for chart axes. The JavaScript
// algorithm implements a defined ECMA-402 subset without ICU or host locale
// dependencies; unsupported locale/options reject explicitly.
module pbengine.webplatform.numberformat;

import pbengine.js : JsVm, JsResult;

private immutable char[] source = import("pbengine/webplatform/numberformat.js");
bool bindNumberFormat(JsVm vm) @nogc nothrow
{
	JsResult result;
	return vm.eval(source, result);
}
