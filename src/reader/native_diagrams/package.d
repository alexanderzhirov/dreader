/// Native D local diagram cache and asynchronous process orchestration.
module reader.native_diagrams;

public import reader.native_diagrams.record : nativeDiagramVersion,
	maxDiagramSourceBytes, maxDiagramSvgBytes;
public import reader.native_diagrams.cache : DiagramCache, SvgData, CacheStatus;
public import reader.native_diagrams.job : DiagramJob, WorkerOptions, JobStatus;
public import reader.native_diagrams.eviction : CacheLimits;
