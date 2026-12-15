module inline_checks;
import pbengine.dom : Document;
import pbengine.css : StyleSheet;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import pbengine.layout : LayoutResult;
import dreader.media.provider : MediaBlocks;
import dreader.media.controller : NativeRenderQueue, QueueKind, QueueEvent;
import media_diagnostic_snapshot;
import reader.native_media : MediaKind;
import core.stdc.stdio : printf;
import core.sys.posix.time : timespec, nanosleep;

bool waitReady(NativeRenderQueue queue)
{
	// Diagnostic only. The real event loop calls poll and remains responsive.
	const start = nowMs();
	while (queue.busy) {
		auto event = queue.poll();
		if (event == QueueEvent.failed)
			return false;
		if (event == QueueEvent.running) {
			if (nowMs() - start > 180_000)
				return false;
			timespec pause;
			pause.tv_sec = 0;
			pause.tv_nsec = 10_000_000;
			nanosleep(&pause, null);
		}
	}
	return true;
}

bool checkInlineSection(const Document tree, const StyleSheet styles, ref GraySurface surface,
		ref Font regular, ref Font mono, MediaBlocks media,
		NativeRenderQueue queue, bool warm, const(char)* output)
{
	LayoutResult result;
	bool frame(uint y, const(char)* name) nothrow
	{
		return snapshot(tree, styles, surface, regular, mono, media, y, output, name, result);
	}

	if (!frame(0, "14-inline-initial.png") || media.stats.inlineReserved != 7
			|| !media.stats.inlineVisible || media.stats.inlineVisible >= media
				.stats.inlineReserved)
		return false;
	// Capture an actual ordinary text glyph below the initial formula before
	// publication, then start the first visible job at the beginning.
	uint scroll = 460;
	if (!frame(scroll, "15-inline-before-reflow.png"))
		return false;
	const anchor = result.firstVisibleAnchor;
	if (!anchor.node)
		return false;
	const originalScroll = scroll;
	if (!frame(0, null))
		return false;
	const started = queue.stats.started;
	queue.update(tree, media);
	if (!warm) {
		if (!queue.busy || queue.runningKind != QueueKind.inlineMath)
			return false;
		// Navigate while computation is owned, then reflow by stable byte.
		if (!frame(scroll, null) || !waitReady(queue))
			return false;
	} else if (queue.busy || queue.stats.started != started)
		return false;
	if (!snapshotAnchored(tree, styles, surface, regular, mono, media, scroll, anchor,
			output, "16-inline-after-reflow.png", result) || !result.targetAnchorFound
			|| cast(long) result.targetAnchorDocumentY - scroll != anchor.screenY)
		return false;
	printf("INLINE_ANCHOR node=%u byte=%zu before_scroll=%u after_scroll=%u baseline=%d exact=1\n",
			anchor.node, anchor.byteOffset, originalScroll, scroll, anchor.screenY);
	if (!warm && scroll == originalScroll)
		return false; // test must exercise real reflow
	// Process visible misses; identical formula occurrences share one key.
	if (!frame(0, null))
		return false;
	foreach (iteration; 0 .. 16) {
		if (!media.pending.length && !media.mermaidPending.length)
			break;
		const count = queue.stats.started;
		queue.update(tree, media);
		if (!queue.busy || queue.stats.started != count + 1 || !waitReady(queue) || !frame(0, null))
			return false;
	}
	if (!frame(0, "17-inline-ready.png") || media.pending.length
			|| media.mermaidPending.length || media.stats.inlineHits != 5
			|| media.stats.inlineRaw != 1 || result.visibleInlineObjects != 5)
		return false;
	const beforeHidden = queue.stats.started;
	queue.update(tree, media);
	if (queue.busy || queue.stats.started != beforeHidden)
		return false;
	const maxY = result.contentHeight > screenHeight ? result.contentHeight - screenHeight : 0;
	if (!maxY || !frame(maxY, "18-inline-hidden-initial.png"))
		return false;
	if (!warm && !media.pending.length)
		return false;
	queue.update(tree, media);
	if (!waitReady(queue) || !frame(maxY, null))
		return false;
	const finalMaxY = result.contentHeight > screenHeight ? result.contentHeight - screenHeight : 0;
	if (!frame(finalMaxY, "19-inline-hidden-ready.png")
			|| media.pending.length || media.stats.inlineHits != 1)
		return false;
	printf(
			"INLINE_TEST status=PASS visible_ready=5 raw_fallback=1 hidden_ready=1 anchor=preserved\n");
	return true;
}
