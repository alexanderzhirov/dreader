/// Renderer-backed measurements of the same D DOM tree, consumed by the
/// WebDOM host. Each optional role is a small D interface.
module pbengine.webdom.geometry;

import pbengine.dom : Document, NodeId;

enum GeometryKind : ubyte {
	bounds,
	clientRect,
	textLength
}

struct GeometryRect {
	double x = 0, y = 0, width = 0, height = 0;
}

struct GeometryMatrix {
	double a = 1, b = 0, c = 0, d = 1, e = 0, f = 0;
}

/// Element boxes and text lengths (getBBox, getBoundingClientRect, ...).
interface GeometrySource {
	bool measure(const Document doc, NodeId node, GeometryKind kind, out GeometryRect rect) nothrow;
}

/// Current and screen transformation matrices of SVG elements.
interface TransformSource {
	bool transform(const Document doc, NodeId node, bool screen, out GeometryMatrix matrix) nothrow;
}

/// The geometry roles available to one DOM host; absent roles are null.
struct GeometryProvider {
	GeometrySource query;
	TransformSource transform;

	/// Bundles every role that `source` implements, decided at compile time.
	static GeometryProvider of(T)(T source) if (is(T == class) || is(T == interface))
	{
		GeometryProvider bundle;
		if (source is null)
			return bundle;
		static if (is(T : GeometrySource))
			bundle.query = source;
		static if (is(T : TransformSource))
			bundle.transform = source;
		return bundle;
	}
}
