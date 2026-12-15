/// Owned immutable worker paths; all C argument pointers remain valid until
/// every worker thread has been joined.
module dreader.media.queue.config;

import dreader.media.queue.types : QueueOptions, maxRenderWorkers;
import std.exception : enforce;
import core.atomic : atomicLoad, atomicOp, cas;

final class QueueConfiguration {
	private string directory;
	private string[8] paths;
	private QueueOptions opts;
	private shared uint liveProcesses, peakProcesses;

	this(const(char)* cacheDirectory, const ref QueueOptions input)
	{
		enforce(input.maxWorkers >= 1 && input.maxWorkers <= maxRenderWorkers,
				"Invalid render worker count");
		directory = ownAbsolute(cacheDirectory);
		const(char)*[8] values = [
			input.mermaid.executable, input.mermaid.packPath,
			input.mermaid.fontPath, input.localMedia.executable,
			input.localMedia.packPath, input.localMedia.regularFontPath,
			input.localMedia.monoFontPath, input.localMedia.mathFontDirectory
		];
		foreach (i, path; values)
			paths[i] = ownAbsolute(path);
		opts = input;
		opts.mermaid.executable = paths[0].ptr;
		opts.mermaid.packPath = paths[1].ptr;
		opts.mermaid.fontPath = paths[2].ptr;
		opts.localMedia.executable = paths[3].ptr;
		opts.localMedia.packPath = paths[4].ptr;
		opts.localMedia.regularFontPath = paths[5].ptr;
		opts.localMedia.monoFontPath = paths[6].ptr;
		opts.localMedia.mathFontDirectory = paths[7].ptr;
		enforce(input.mermaid.timeoutMs && input.mermaid.timeoutMs <= 600_000 && input.localMedia.timeoutMs
				&& input.localMedia.timeoutMs <= 600_000, "Invalid render worker timeout");
	}

	private static string ownAbsolute(const(char)* path)
	{
		enforce(path !is null && path[0] == '/', "Absolute local worker path required");
		size_t n;
		while (n < 4096 && path[n])
			++n;
		enforce(n < 4096, "Local worker path too long");
		return path[0 .. n].idup ~ "\0";
	}

	void processStarted() nothrow @nogc
	{
		const concurrent = atomicOp!"+="(liveProcesses, 1u);
		auto peak = atomicLoad(peakProcesses);
		while (concurrent > peak && !cas(&peakProcesses, peak, concurrent))
			peak = atomicLoad(peakProcesses);
	}

	void processFinished() nothrow @nogc
	{
		atomicOp!"-="(liveProcesses, 1u);
	}

	@property uint currentProcesses() const nothrow @nogc
	{
		return atomicLoad(liveProcesses);
	}

	@property uint peakConcurrentProcesses() const nothrow @nogc
	{
		return atomicLoad(peakProcesses);
	}

	@property const(char)* cachePath() const
	{
		return directory.ptr;
	}

	@property const(QueueOptions) options() const
	{
		return opts;
	}
}
