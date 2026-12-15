/// Turns UTF-8 text nodes into tokens: whitespace collapsing, preformatted
/// tabs/newlines, script/direction runs and OpenType shaping by cluster.
module pbengine.layout.text_emission;

package(pbengine.layout):

mixin template TextEmission() {
	import pbengine.dom : NodeId, invalidNode;
	import pbengine.typography : Script, ShapedRun, scriptOf, rightToLeftScript,
		neutralScript, maxShapingInput, maxShapingBytes;
	import pbengine.layout.types : LayoutError;
	import pbengine.layout.style : Style, Spaces;
	import pbengine.layout.text : white, nextScalar, bidiControl;
	import pbengine.layout.tokens : GlyphToken;

nothrow:
	bool scalarToken(dchar cp, Style style, NodeId textNode, size_t offset,
			size_t end, bool normal, uint repeat = 1)
	{
		GlyphToken token;
		if (!measure(cp, style, token))
			return false;
		token.textNode = textNode;
		token.byteOffset = offset;
		token.byteEnd = end;
		if (normal)
			return storeWord(token);
		foreach (i; 0 .. repeat)
			if (!appendToken(token, style.spaces == Spaces.preWrap, style))
				return false;
		return true;
	}

	/// Shapes an already validated, homogeneous UTF-8 run of one source text
	/// node. HB clusters are byte ranges in that node, never codepoint
	/// indices guessed from rendered glyph order.
	bool shapeRun(const(char)[] bytes, Style style, Script script, NodeId textNode,
			size_t baseOffset, size_t scalars, bool normal, bool directional)
	{
		auto font = choose(style);
		if (!font.setSize(style.size))
			return fail(LayoutError.font);
		ShapedRun run;
		if (directional || !shaper.shapeUtf8(*font, bytes, script, run)) {
			if (directional)
				++result.unsupportedBidiRuns;
			else
				++result.shapingFallbackRuns;
			for (size_t i = 0; i < bytes.length;) {
				const offset = i;
				dchar cp;
				if (!nextScalar(bytes, i, cp))
					return fail(LayoutError.invalid);
				if (!scalarToken(cp, style, textNode, baseOffset + offset, baseOffset + i, normal))
					return false;
			}
			return true;
		}
		++result.shapedRuns;
		result.shapedScalars += scalars;
		result.shapedGlyphs += run.length;
		// Form atomic clusters in the existing bounded word buffer. In
		// preformatted regular text it is only scratch for this shaped run.
		for (size_t first = 0; first < run.length;) {
			const cluster = run[first].cluster;
			size_t end = first + 1;
			while (end < run.length && run[end].cluster == cluster)
				++end;
			const limit = end < run.length ? run[end].cluster : bytes.length;
			if (cluster >= bytes.length || limit <= cluster || limit > bytes.length)
				return fail(LayoutError.font);
			size_t decoded = cluster;
			dchar representative;
			if (!nextScalar(bytes, decoded, representative) || decoded > limit)
				return fail(LayoutError.font);
			foreach (i; first .. end) {
				GlyphToken token;
				if (!measureShaped(run[i], representative, style, token))
					return false;
				token.textNode = textNode;
				token.byteOffset = baseOffset + cluster;
				token.byteEnd = baseOffset + limit;
				token.clusterContinue = i > first;
				if (!storeWord(token))
					return false;
			}
			first = end;
		}
		return normal || appendStored(style.spaces == Spaces.preWrap, style);
	}

	bool emit(const(char)[] text, Style style, const(ubyte)[] colors = null,
			NodeId textNode = invalidNode)
	{
		if (style.spaces != Spaces.normal) {
			if (!commitWord(style))
				return false;
			pending = false;
		}
		const normal = style.spaces == Spaces.normal;
		// Monospaced/code glyph positions are deliberately independent of
		// highlight overlays. This preserves the foreground's two color
		// passes exactly, and avoids ligatures across token color changes.
		const shaping = options.shapeText && !style.mono;
		for (size_t i = 0; i < text.length;) {
			const offset = i;
			auto glyphStyle = style;
			if (colors.length)
				glyphStyle.shade = colors[i];
			dchar cp;
			if (!nextScalar(text, i, cp))
				return fail(LayoutError.invalid);
			if (normal && white(cp)) {
				if (!commitWord(style))
					return false;
				if (!pending) {
					pending = true;
					spaceStyle = glyphStyle;
					spaceLink = activeLink;
				}
				continue;
			}
			if (!normal && (cp == '\r' || cp == '\n' || cp == '\t')) {
				if (cp == '\r')
					continue;
				if (cp == '\n') {
					if (!paintLine(true, style))
						return false;
					continue;
				}
				if (!scalarToken(' ', glyphStyle, textNode, offset, i, false, 4))
					return false;
				continue;
			}
			if (!shaping) {
				if (!scalarToken(cp, glyphStyle, textNode, offset, i, normal))
					return false;
				continue;
			}
			auto script = scriptOf(cp);
			bool directional = rightToLeftScript(script) || bidiControl(cp);
			size_t scalars = 1;
			// A run ends at whitespace boundaries (normal flow), explicit
			// tabs/newlines, source-node/style/overlay boundaries, or a
			// different strong script. Neutral combining marks join their
			// preceding strong script, never a differently colored run.
			while (i < text.length && scalars < maxShapingInput && i - offset < maxShapingBytes) {
				size_t after = i;
				dchar next;
				if (!nextScalar(text, after, next))
					return fail(LayoutError.invalid);
				if (after - offset > maxShapingBytes || (normal ? white(next) : next == '\r'
						|| next == '\n' || next == '\t') || (colors.length
						&& colors[i] != glyphStyle.shade))
					break;
				auto nextScript = scriptOf(next);
				const nextDirectional = rightToLeftScript(nextScript) || bidiControl(next);
				if (nextDirectional != directional && !neutralScript(nextScript))
					break;
				if (bidiControl(next) || bidiControl(cp))
					break;
				if (!neutralScript(nextScript)) {
					if (!neutralScript(script) && script != nextScript)
						break;
					script = nextScript;
					directional = nextDirectional;
				}
				++scalars;
				i = after;
			}
			if (!shapeRun(text[offset .. i], glyphStyle, script, textNode,
					offset, scalars, normal, directional))
				return false;
		}
		return true;
	}
}
