// Assemble coherent lexical scope from focused wrapper fragments. The
// resulting local script is embedded at compile time and creates no files.
module pbengine.webdom.facade;

import pbengine.webdom.facade_prelude : jsPrelude;
import pbengine.webdom.facade_events : jsEvents;
import pbengine.webdom.facade_nodes : jsNodes;
import pbengine.webdom.facade_style : jsStyle;
import pbengine.webdom.facade_elements : jsElements;
import pbengine.webdom.facade_geometry : jsGeometry;
import pbengine.webdom.facade_svg : jsSvg;
import pbengine.webdom.facade_document : jsDocument;

enum string domFacade = jsPrelude ~ jsEvents ~ jsNodes ~ jsStyle ~ jsElements
	~ jsGeometry ~ jsSvg ~ jsDocument;
