// Independent local SVG rendering: bounded grammar, geometry, author cascade,
// viewports, grayscale raster, fonts and diagnostics.
module pbengine.svg;
public import pbengine.svg.model : SvgViewport, SvgBounds, SvgResult, SvgError;
public import pbengine.svg.numbers : parseSvgTransform;
public import pbengine.svg.shapes : svgNodeTransform;
public import pbengine.svg.path : parseSvgPath;
public import pbengine.svg.render : renderSvg, measureSvg;
public import pbengine.svg.style_cache : SvgStyleCache;
public import pbengine.svg.viewport : svgViewportTransform = viewMap, readSvgViewBox = readViewBox;
