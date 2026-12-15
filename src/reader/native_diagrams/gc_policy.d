/// Compile-time policy shared by the isolated worker and its local launchers.
/// A DRT argument is selected before the child starts Druntime; changing the
/// reader's GC, global environment or an already-running collector is not
/// necessary. The logical media/cache identity does not depend on this policy.
module reader.native_diagrams.gc_policy;

// The old BetterC reference path launches workers without DRT arguments.
// Its build must not emit code for the full-D CTFE string formatter.
version (D_BetterC) {
} else {

	struct WorkerGcPolicy {
		uint growthTenths;
		uint incrementMiB; // zero = pinned Druntime default
		uint maxPoolMiB;

		@property float growthFactor() const pure nothrow @nogc
		{
			return growthTenths / 10.0f;
		}

		string options() const pure @safe
		{
			import std.conv : to;

			auto result = "heapSizeFactor:" ~ to!string(
					growthTenths / 10) ~ "." ~ to!string(growthTenths % 10);
			if (incrementMiB)
				result ~= " incPoolSize:" ~ to!string(incrementMiB) ~ "M";
			if (maxPoolMiB)
				result ~= " maxPoolSize:" ~ to!string(maxPoolMiB) ~ "M";
			return result;
		}
	}

	enum automaticPolicy = WorkerGcPolicy(18);
	enum mermaidPolicy = WorkerGcPolicy(18);
	// Keep a separate ELK policy, but use the same conservative settings after
	// the physical PB740 A/B test: 2.2/2 MiB reduced total pauses at the cost
	// of +11.3% peak RSS.
	enum mermaidElkPolicy = WorkerGcPolicy(18);
	enum float automaticGrowthFactor = automaticPolicy.growthFactor;
	enum float mermaidGrowthFactor = mermaidPolicy.growthFactor;

	enum string automaticGcOptions = automaticPolicy.options;
	enum string mermaidGcOptions = mermaidPolicy.options;
	enum string mermaidElkGcOptions = mermaidElkPolicy.options;

	// A raw worker invocation defaults to the existing automatic/ordinary
	// policy. Production DiagramJob always supplies the Mermaid override.
	private immutable char[] automaticArg = "--DRT-gcopt=" ~ automaticGcOptions ~ "\0";
	private immutable char[] mermaidArg = "--DRT-gcopt=" ~ mermaidGcOptions ~ "\0";
	private immutable char[] mermaidElkArg = "--DRT-gcopt=" ~ mermaidElkGcOptions ~ "\0";

	const(char)* automaticGcArgument() pure nothrow @nogc
	{
		return automaticArg.ptr;
	}

	const(char)* mermaidGcArgument(const(char)[] source) pure nothrow @nogc
	{
		import reader.native_diagrams.gc_hint : explicitElkLayout;

		return explicitElkLayout(source) ? mermaidElkArg.ptr : mermaidArg.ptr;
	}

}
