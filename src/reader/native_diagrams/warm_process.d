/// The warm Mermaid child: the generic `WarmChild` with the Mermaid worker
/// arguments, request validation and an independent SVG cache check.
module reader.native_diagrams.warm_process;

version (D_BetterC) {
} else {

	import reader.native_diagrams.cache : DiagramCache, SvgData, CacheStatus;
	import reader.native_diagrams.job : WorkerOptions;
	import reader.native_diagrams.record : nativeDiagramVersion, maxDiagramSourceBytes;
	import reader.native_diagrams.io : absolute;
	import reader.native_diagrams.gc_policy : mermaidGcArgument;
	import reader.native_diagrams.warm_protocol : warmWorkerArgument;
	public import reader.native_diagrams.warm_child : WarmChild, WarmProcessHook;

	/// Mermaid: pack and font assets, the exact source as the payload.
	struct MermaidWarmPolicy {
		alias Cache = DiagramCache;
		alias Options = WorkerOptions;
		enum workerArgument = warmWorkerArgument;
		enum size_t assetCount = 2;

		static const(char)*[assetCount] assets(const ref Options options) nothrow @nogc
		{
			return [options.packPath, options.fontPath];
		}

		static bool validAssets(const ref Options options) nothrow @nogc
		{
			return absolute(options.packPath) && absolute(options.fontPath);
		}

		static bool validRequest(const Cache cache, const(char)[] source) nothrow @nogc
		{
			return cache.versionFingerprint() == nativeDiagramVersion
				&& source.length <= maxDiagramSourceBytes;
		}

		static const(char)* gcArgument(const(char)[] source) nothrow @nogc
		{
			return mermaidGcArgument(source);
		}
		/// ACK is not evidence of a valid drawing: independently load the
		/// atomically published record for exactly this source and version.
		static bool verify(Cache cache, const(char)[] source, out size_t payload) nothrow
		{
			SvgData record;
			if (cache.load(source, record) != CacheStatus.hit)
				return false;
			payload = record.text.length;
			return true;
		}
	}

	alias WarmDiagramProcess = WarmChild!MermaidWarmPolicy;

}
