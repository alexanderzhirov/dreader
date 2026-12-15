// Real bounded local OpenType shaping. Full bidi/Unicode line breaking are
// separate future typography layers; this API shapes horizontal LTR runs.
module pbengine.typography;
public import pbengine.typography.shaping : Script, scriptLatin, scriptCyrillic,
	scriptCommon, scriptInherited, scriptUnknown,
	scriptOf, neutralScript, rightToLeftScript, ShapingScalar, ShapedGlyph,
	ShapedRun, TextShaper, maxShapingInput, maxShapingGlyphs, maxShapingBytes;
