// Shared vector path/affine/raster API for local SVG and Canvas.
module pbengine.vector;
public import pbengine.vector.geometry : Point, Matrix, rotation, length, unit,
	bounded, coordinateLimit;
public import pbengine.vector.path : Path, Contour, maxPathPoints, maxPathContours;
public import pbengine.vector.raster : FillRule, fillPath;
public import pbengine.vector.stroke : LineCap, LineJoin, strokePath, strokeOutline;
