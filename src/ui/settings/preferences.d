/// User-level settings. Invalid stored values are rejected as a whole.
module ui.settings.preferences;

import std.json : JSONValue;
import ui.library.persistence : ReadStatus, readStateJson, writeStateJson;
import ui.library.json_fields : unsignedField, numberField, boolField;

struct Preferences {
	uint fontSize = 34, margin = 64;
	double lineHeight = 1.5;
	bool codeContrast = true;
	uint refreshEvery = 6, parallelTasks = 2;
	bool warmMermaid = true;
	uint cacheMiB = 128;
	bool paged = true, autoSave = true;
}

bool validPreferences(const ref Preferences prefs) pure nothrow @nogc
{
	return prefs.fontSize >= 16 && prefs.fontSize <= 128 && prefs.margin <= 240
		&& prefs.lineHeight >= 1.0 && prefs.lineHeight <= 3.0 && prefs.refreshEvery >= 1
		&& prefs.refreshEvery <= 64 && prefs.parallelTasks >= 1
		&& prefs.parallelTasks <= 2 && prefs.cacheMiB >= 1 && prefs.cacheMiB <= 1024;
}

private bool decode(const ref JSONValue value, out Preferences output)
{
	ulong formatVersion;
	if (!unsignedField(value, "version", formatVersion) || formatVersion != 1)
		return false;
	Preferences prefs;
	static immutable string[5] counters = [
		"fontSize", "margin", "refreshEvery", "parallelTasks", "cacheMiB"
	];
	static foreach (name; counters) {
		{
			ulong n;
			if (!unsignedField(value, name, n) || n > uint.max)
				return false;
			__traits(getMember, prefs, name) = cast(uint) n;
		}
	}
	static foreach (name; ["codeContrast", "warmMermaid", "paged", "autoSave"])
		if (!boolField(value, name, __traits(getMember, prefs, name)))
			return false;
	if (!numberField(value, "lineHeight", prefs.lineHeight) || !validPreferences(prefs))
		return false;
	output = prefs;
	return true;
}

private JSONValue encode(const ref Preferences prefs)
{
	JSONValue[string] fields = ["version" : JSONValue(1)];
	static foreach (name; __traits(allMembers, Preferences))
		fields[name] = JSONValue(__traits(getMember, prefs, name));
	return JSONValue(fields);
}

final class PreferencesStore {
	private string filename;
	this(string filename)
	{
		this.filename = filename;
	}

	/// Missing file is success with defaults. An invalid file returns false
	/// and defaults, allowing the reading application to start normally.
	bool load(out Preferences prefs) const
	{
		JSONValue root;
		final switch (readStateJson(filename, root)) {
		case ReadStatus.missing:
			return true;
		case ReadStatus.invalid:
			return false;
		case ReadStatus.ok:
			return decode(root, prefs);
		}
	}

	bool save(const ref Preferences prefs) const
	{
		if (!validPreferences(prefs))
			return false;
		auto root = encode(prefs);
		return writeStateJson(filename, root);
	}
}
