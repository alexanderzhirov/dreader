/// Trusted wrapper around the real local Mermaid module. Diagram source
/// crosses the D bridge as a length-bearing string Value, never JS source.
module pbengine.mermaid.invoke;

import std.algorithm.searching : canFind;
import std.array : replace;
import std.conv : to;

enum maxDiagramBytes = 256 * 1024;

/// Diagram text: JetBrains Mono at this size, 0.6 em (12 px) per character.
enum uint mermaidFontPx = 20;
/// Upstream wraps node labels at `flowchart.wrappingWidth` and splits a
/// single token wider than that character by character. Authors break
/// lines with <br/>; paths and identifiers with separators
/// (`/etc/kernel/postinst.d/zz-update-grub`, 37 characters) must stay whole
/// whenever they fit, so the width holds 38 characters.
enum uint mermaidWrapChars = 38;
enum uint mermaidWrapPx = mermaidWrapChars * mermaidFontPx * 3 / 5;
static assert(mermaidWrapPx == 456);
/// Edge and transition labels are always created 200 px wide upstream (not
/// configurable). At 14 px (8 px per character) they keep tokens of up to
/// 25 characters whole (`/boot/initrd.img-X.new`). Upstream measures an
/// edge label while it is still a child of the `edgeLabels` group and only
/// then moves it, so the rule must match that ancestor for measurement and
/// paint to agree.
enum uint mermaidEdgeFontPx = 14;

package enum string libraryEntry = "pb740-mermaid-session.js";
private enum string bootstrapTemplate = q"JS
import mermaid from './mermaid.js';
mermaid.initialize({
 startOnLoad:false, securityLevel:'strict', theme:'base', look:'classic', layout:'dagre',
 htmlLabels:false, fontFamily:'JetBrains Mono', logLevel:'error',
 deterministicIds:true, deterministicIDSeed:'pb740',
 themeCSS:'.edgeLabels text{font-size:@EDGE_PX@px}',
 flowchart:{htmlLabels:false,useMaxWidth:false,wrappingWidth:@WRAP_PX@},
 themeVariables:{fontFamily:'JetBrains Mono',fontSize:'@FONT_PX@px',
  primaryColor:'#ffffff',primaryTextColor:'#000000',primaryBorderColor:'#000000',
  lineColor:'#000000',secondaryColor:'#ffffff',tertiaryColor:'#ffffff'}
});
export const rendererType=typeof mermaid.render;
export function render(source) {
    return mermaid.render('pb740_diagram',source,document.getElementById('stage')).then(result=>{
        globalThis.__pbDiagramType=result.diagramType;
        return result.svg;
    });
}
JS";
package enum string bootstrap = bootstrapTemplate.replace("@WRAP_PX@", mermaidWrapPx.to!string)
		.replace("@FONT_PX@", mermaidFontPx.to!string).replace("@EDGE_PX@",
			mermaidEdgeFontPx.to!string);
static assert(bootstrap.canFind("wrappingWidth:456}") && bootstrap.canFind("fontSize:'20px'")
		&& bootstrap.canFind("{font-size:14px}") && !bootstrap.canFind("_PX@"));
package enum string invocation = "__pbMermaidRenderer(__pbDiagramSource)";
