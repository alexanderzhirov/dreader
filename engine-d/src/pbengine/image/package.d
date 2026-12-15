/// Local PNG/JPEG/SVG images and native grayscale raster decoding.
module pbengine.image;
public import pbengine.image.model : ImageInfo, ImageKind, ImageError,
	ImageReport, maxImageFileBytes, maxImageProbeBytes,
	maxSvgImageBytes, maxRasterDimension, maxRasterPixels, maxSvgIntrinsicDimension;
public import pbengine.image.render : probeImage, renderImage;
