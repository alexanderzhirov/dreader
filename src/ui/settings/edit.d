/// Pure draft-edit rules. No render, persistence or session side effects.
module ui.settings.edit;
import ui.contract : UiAction;
import ui.settings.preferences : Preferences;
import std.algorithm.comparison : min, max;

bool editPreferences(ref Preferences p, UiAction action)
{
	switch (action) {
	case UiAction.fontMinus:
		p.fontSize = max(16u, p.fontSize - 2);
		break;
	case UiAction.fontPlus:
		p.fontSize = min(128u, p.fontSize + 2);
		break;
	case UiAction.marginMinus:
		p.margin = p.margin >= 8 ? p.margin - 8 : 0;
		break;
	case UiAction.marginPlus:
		p.margin = min(240u, p.margin + 8);
		break;
	case UiAction.leading:
		p.lineHeight = p.lineHeight < 1.4 ? 1.5 : p.lineHeight < 1.7 ? 1.8 : 1.2;
		break;
	case UiAction.contrast:
		p.codeContrast = !p.codeContrast;
		break;
	case UiAction.togglePaged:
		p.paged = !p.paged;
		break;
	case UiAction.toggleAutoSave:
		p.autoSave = !p.autoSave;
		break;
	case UiAction.refreshEvery:
		p.refreshEvery = p.refreshEvery >= 12
			? 1 : p.refreshEvery < 3 ? 3 : p.refreshEvery < 6 ? 6 : 12;
		break;
	case UiAction.parallelTasks:
		p.parallelTasks = p.parallelTasks == 2 ? 1 : 2;
		break;
	case UiAction.warmMermaid:
		p.warmMermaid = !p.warmMermaid;
		break;
	case UiAction.cacheLimit:
		p.cacheMiB = p.cacheMiB >= 512 ? 32 : p.cacheMiB < 64
			? 64 : p.cacheMiB < 128 ? 128 : p.cacheMiB < 256 ? 256 : 512;
		break;
	case UiAction.reset:
		p = Preferences.init;
		break;
	default:
		return false;
	}
	return true;
}
