/// Launch splash: the application icon (vector, `assets/icon/dreader.svg`),
/// the name, a one-line description and the build version, drawn once per
/// launch on a white page in either orientation.
module ui.views.splash;

import ui.widgets.painter : Painter;
import ui.widgets.geometry : Rect;
import ui.widgets.text : TextAlign;
import pbengine.dom : Document;
import pbengine.html : HtmlDiagnostic, parseHtml;
import pbengine.css : StyleSheet;
import pbengine.svg : SvgViewport, SvgResult, renderSvg;
import pbengine.surface : GraySurface;

/// `__DATE__` (`Mmm dd yyyy`) as `yyyy.mm.dd`; evaluated at compile time.
string isoDate(string date) pure nothrow @safe
{
	static immutable months = [
		"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct",
		"Nov", "Dec"
	];
	int month;
	foreach (i, name; months)
		if (date[0 .. 3] == name)
			month = cast(int) i + 1;
	const day = date[4] == ' ' ? "0" ~ date[5 .. 6] : date[4 .. 6];
	const char[2] mm = [cast(char)('0' + month / 10), cast(char)('0' + month % 10)];
	return date[7 .. 11] ~ "." ~ mm.idup ~ "." ~ day;
}

static assert(isoDate("Dec 12 2026") == "2026.12.12");
static assert(isoDate("Jan  5 2027") == "2027.01.05");

/// Build date of this binary.
enum string buildDate = isoDate(__DATE__);

/// Bottom line of the splash: build date and JavaScript engine.
enum string splashVersionLine = "версия " ~ buildDate ~ " · QuickJS";

private enum string iconSvg = import("dreader.svg");

/// Draws the splash onto the painter's cleared surface. Sizes are in the
/// painter's short-edge units (1404 = PB740): icon 560 in portrait and 480
/// in landscape, its top at 22 % / 16 % of the height.
bool drawSplash(Painter p, scope const(char)[] versionLine)
{
	const w = cast(int) p.surface.width, h = cast(int) p.surface.height;
	const portrait = w <= h;
	const icon = p.px(portrait ? 560 : 480);
	const top = h * (portrait ? 22 : 16) / 100;
	GraySurface art;
	Document doc;
	HtmlDiagnostic issue;
	StyleSheet author;
	SvgResult result;
	if (!art.create(icon, icon) || !parseHtml(iconSvg, doc, issue)
			|| !renderSvg(doc, doc.firstElementByTag("svg"), author, art,
				*p.regular, SvgViewport(0, 0, icon, icon), result, true)
			|| !p.copy(Rect((w - icon) / 2, top, icon, icon), &art))
		return false;
	const title = top + icon + p.px(30);
	p.text(Rect(0, title, w, p.px(130)), "DReader", 112, 0x10, TextAlign.center, true);
	p.text(Rect(0, title + p.px(160), w, p.px(70)),
			"Markdown · схемы · формулы", 44, 0x55, TextAlign.center);
	p.text(Rect(0, h - p.px(150), w, p.px(60)), versionLine, 30, 0x80,
			TextAlign.center, false, true);
	return true;
}
