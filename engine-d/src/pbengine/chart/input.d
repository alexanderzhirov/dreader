/// Bounded Chart.js JSON configuration passed as a real JS string Value.
module pbengine.chart.input;

import pbengine.script : Value, JsError, ErrorKind, Span;
import std.conv : to;

enum size_t maxChartConfigBytes = 256 * 1024;

package Value chartInput(const(char)[] json)
{
	if (!json.length || json.length > maxChartConfigBytes)
		throw new JsError(ErrorKind.resourceLimit, Span.init,
				"Invalid or oversized Chart.js configuration");
	return Value.text(json.to!wstring);
}
