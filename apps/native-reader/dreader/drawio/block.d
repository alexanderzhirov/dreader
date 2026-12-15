/// Page count is obtained from the fenced XML outer document only. Compressed
/// page geometry is not decoded until a background worker renders it.
module dreader.drawio.block;
import pbengine.dom : Document, NodeId;
import pbengine.drawio.document : DrawioDocument;
import reader.native_media : maxMediaRasterBytes, maxMediaDimension;
import dreader.media.source : MediaSource, extractMediaSource;
import dreader.media.types : nativeDrawioPageHeight;
import std.algorithm.comparison : min, max;

uint drawioHeight(const Document doc, NodeId id, uint width) nothrow
{
	if (!width)
		return nativeDrawioPageHeight;
	MediaSource source;
	DrawioDocument drawing;
	if (!extractMediaSource(doc, id, source) || !drawing.open(source.text))
		return nativeDrawioPageHeight;
	const pages = min(drawing.pageCount, 8u);
	const limit = min(maxMediaDimension, cast(uint)(maxMediaRasterBytes / width));
	// Reserve all supported pages vertically, capped by one bounded cache
	// object. Small screens get a readable natural page-height fit.
	return max(48u, min(pages * nativeDrawioPageHeight, limit));
}
