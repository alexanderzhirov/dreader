/// Namespaces of the local document tree and HTML foreign-content name
/// adjustments for SVG.
module pbengine.dom.namespaces;

import pbengine.dom.ascii : asciiEqual, byteEqual;

enum DomNamespace : ubyte {
	none,
	html,
	svg,
	mathml,
	xml,
	xlink,
	xmlns
}

pure nothrow @nogc @safe const(char)[] namespaceUri(DomNamespace ns)
{
	final switch (ns) {
	case DomNamespace.none:
		return "";
	case DomNamespace.html:
		return "http://www.w3.org/1999/xhtml";
	case DomNamespace.svg:
		return "http://www.w3.org/2000/svg";
	case DomNamespace.mathml:
		return "http://www.w3.org/1998/Math/MathML";
	case DomNamespace.xml:
		return "http://www.w3.org/XML/1998/namespace";
	case DomNamespace.xlink:
		return "http://www.w3.org/1999/xlink";
	case DomNamespace.xmlns:
		return "http://www.w3.org/2000/xmlns/";
	}
}

pure nothrow @nogc @safe bool parseNamespace(const(char)[] uri, out DomNamespace ns)
{
	foreach (candidate; [
		DomNamespace.none, DomNamespace.html, DomNamespace.svg,
		DomNamespace.mathml, DomNamespace.xml, DomNamespace.xlink,
		DomNamespace.xmlns
	])
		if (byteEqual(uri, namespaceUri(candidate))) {
			ns = candidate;
			return true;
		}
	return false;
}

// HTML foreign-content adjustment tables (known SVG camel-case names).
package(pbengine.dom) pure nothrow @nogc @safe const(char)[] svgTagCase(const(char)[] name)
{
	foreach (tag; [
		"altGlyph", "altGlyphDef", "altGlyphItem", "animateColor", "animateMotion",
		"animateTransform", "clipPath", "feBlend", "feColorMatrix",
		"feComponentTransfer", "feComposite", "feConvolveMatrix",
		"feDiffuseLighting", "feDisplacementMap", "feDistantLight",
		"feDropShadow", "feFlood", "feFuncA", "feFuncB", "feFuncG",
		"feFuncR", "feGaussianBlur", "feImage", "feMerge", "feMergeNode",
		"feMorphology", "feOffset", "fePointLight", "feSpecularLighting",
		"feSpotLight", "feTile", "feTurbulence", "foreignObject", "glyphRef",
		"linearGradient", "radialGradient", "textPath"
	])
		if (asciiEqual(name, tag))
			return tag;
	return name;
}

package(pbengine.dom) pure nothrow @nogc @safe const(char)[] svgAttributeCase(const(char)[] name)
{
	foreach (attr; [
		"attributeName", "attributeType", "baseFrequency", "baseProfile",
		"calcMode", "clipPathUnits", "diffuseConstant", "edgeMode", "filterUnits",
		"glyphRef", "gradientTransform", "gradientUnits", "kernelMatrix",
		"kernelUnitLength", "keyPoints", "keySplines", "keyTimes", "lengthAdjust",
		"limitingConeAngle", "markerHeight", "markerUnits", "markerWidth",
		"maskContentUnits", "maskUnits", "numOctaves", "pathLength",
		"patternContentUnits", "patternTransform", "patternUnits", "pointsAtX",
		"pointsAtY", "pointsAtZ", "preserveAlpha", "preserveAspectRatio",
		"primitiveUnits", "refX", "refY", "repeatCount", "repeatDur",
		"requiredExtensions", "requiredFeatures", "specularConstant",
		"specularExponent", "spreadMethod", "startOffset", "stdDeviation",
		"stitchTiles", "surfaceScale", "systemLanguage", "tableValues", "targetX",
		"targetY", "textLength", "viewBox", "viewTarget", "xChannelSelector",
		"yChannelSelector", "zoomAndPan"
	])
		if (asciiEqual(name, attr))
			return attr;
	return name;
}

unittest {
	DomNamespace ns;
	assert(parseNamespace(namespaceUri(DomNamespace.svg), ns) && ns == DomNamespace.svg);
	assert(svgTagCase("clippath") == "clipPath" && svgAttributeCase("VIEWBOX") == "viewBox");
}
