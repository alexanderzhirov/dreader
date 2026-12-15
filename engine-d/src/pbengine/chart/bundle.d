// Verified pinned dependency closure. A changed or unknown local pack
// registers its full source set rather than silently omit dependencies.
module pbengine.chart.bundle;

import pbengine.script : Interpreter;
import pbengine.jsbridge.module_pack : NativeModulePack;
import pbengine.modules.types : ModulePackStats;
import std.digest.sha : SHA256;

private struct KnownModule {
	string name;
	uint sourceBytes;
	ubyte[32] sourceSha256;
	bool selected;
}

private immutable KnownModule[] known = [KnownModule("chart.js", 208952, [0x94,
		0x0b, 0xd5, 0xaf, 0x4f, 0xb1, 0xfa, 0xb5, 0x68, 0x74, 0x4f, 0xce, 0x17,
		0x3a, 0xff, 0x63, 0xa4, 0xcd, 0xcd, 0x3f, 0x91, 0x24, 0x12, 0x9d, 0x3a,
		0x7e, 0x3d, 0xe2, 0x72, 0x8a, 0x53, 0x75], true), KnownModule("chunks/chunk-6DHFEWGX.js", 577,
			[0x11, 0x24, 0x7d, 0x28, 0xc5, 0xc2, 0xfb, 0x3d, 0x97, 0x60, 0x02,
				0xc2, 0xb5, 0x5f, 0xec, 0xb6, 0xba, 0x19, 0xfd, 0x88, 0x15,
				0x3e, 0x11, 0xd2, 0xc7, 0xaf, 0x58, 0x32, 0xfd, 0x6f, 0xf3, 0x31], true),
	KnownModule("highlight.js", 1089611,
			ubyte[32].init, false), KnownModule("katex.js", 268211, ubyte[32].init, false)];

private const(string)[] selection(NativeModulePack pack)
{
	const entries = pack.sourceEntries();
	if (entries.length != known.length)
		return null;
	string[] names;
	foreach (i, ref entry; entries) {
		const expected = known[i];
		if (entry.name != expected.name || entry.source.length != expected.sourceBytes)
			return null;
		if (expected.selected) {
			SHA256 digest;
			digest.put(cast(const(ubyte)[]) entry.source);
			if (digest.finish() != expected.sourceSha256)
				return null;
			names ~= entry.name;
		}
	}
	return names;
}

package ModulePackStats registerChartPack(Interpreter vm, const(char)* path)
{
	auto pack = new NativeModulePack(path);
	const names = selection(pack);
	pack.registerInto(vm, "chart.js", names);
	return pack.stats(names);
}
