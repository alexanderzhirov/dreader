/// Local CSS parsing, selector matching and cascade. The implementation uses
/// separate bounded modules; downstream consumers import this stable facade.
module pbengine.css;

public import pbengine.css.model : CssProblem, CssDiagnostic, CssLimits,
	CssTextRef, Specificity, Combinator, SelectorTestKind,
	SelectorTest, CompoundSelector, Selector, Declaration, Rule, MatchStatus,
	compareSpecificity, StyleSheet, StyleSheetView;
public import pbengine.css.parser : parseStylesheet, parseInlineDeclarations;
public import pbengine.css.selector : matchSelector;
public import pbengine.css.cascade : CascadeEntry, CascadedStyle, cascade;
public import pbengine.css.local : LocalCssReport, parseLocalStylesheet;
public import pbengine.css.inline : LocalInlineReport, parseLocalInlineDeclarations;
