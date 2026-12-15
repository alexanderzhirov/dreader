// Compact local grayscale syntax palette. The existing CSS cascade and
// document layout resolve inherited token colors; no JS-generated CSS.
module pbengine.highlight.palette;
import pbengine.css : StyleSheet, CssDiagnostic, parseStylesheet;

/// Scoped to code blocks so token class names in unrelated content do not
/// change its style. Only properties the native layout actually supports.
enum highlightPaletteCss = q"CSS
pre code { color:#181818; font-family:JetBrains Mono; }
pre code .hljs-comment, pre code .hljs-quote { color:#777777; }
pre code .hljs-keyword, pre code .hljs-selector-tag, pre code .hljs-literal,
pre code .hljs-doctag, pre code .hljs-meta .hljs-keyword { color:#000000; }
pre code .hljs-string, pre code .hljs-regexp, pre code .hljs-template-variable,
pre code .hljs-template-tag { color:#555555; }
pre code .hljs-number, pre code .hljs-symbol, pre code .hljs-bullet { color:#383838; }
pre code .hljs-title, pre code .hljs-section, pre code .hljs-name,
pre code .hljs-type, pre code .hljs-class { color:#222222; }
pre code .hljs-attr, pre code .hljs-attribute, pre code .hljs-property,
pre code .hljs-selector-id, pre code .hljs-selector-class,
pre code .hljs-selector-attr { color:#4a4a4a; }
pre code .hljs-built_in, pre code .hljs-variable, pre code .hljs-params,
pre code .hljs-meta { color:#303030; }
pre code .hljs-addition { color:#454545; }
pre code .hljs-deletion { color:#666666; }
CSS";
bool parseHighlightPalette(ref StyleSheet sheet, out CssDiagnostic issue) nothrow
{
	return parseStylesheet(highlightPaletteCss, sheet, issue);
}
