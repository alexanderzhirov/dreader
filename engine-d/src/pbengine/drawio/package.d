/// Standalone read-only mxGraph/Draw.io document and native raster API.
module pbengine.drawio;
public import pbengine.drawio.document : DrawioDocument, DrawioError, maxDrawioPages;
public import pbengine.drawio.render : DrawioReport, renderDrawio;
public import pbengine.drawio.buffer : maxDrawioBytes;
