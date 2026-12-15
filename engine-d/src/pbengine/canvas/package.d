// Public native Canvas2D API (opaque grayscale, local fonts/resources).
module pbengine.canvas;
public import pbengine.canvas.context : Canvas2D;
public import pbengine.canvas.state : CanvasError, Paint, TextAlign,
	TextBaseline, FontSlant, maxSavedStates, maxDashEntries, maxClipBytes;
public import pbengine.canvas.text : CanvasTextMetrics;
public import pbengine.vector : Matrix, FillRule, LineCap, LineJoin;

public import pbengine.canvas.gradient : CanvasGradient, GradientKind, maxGradientStops;
