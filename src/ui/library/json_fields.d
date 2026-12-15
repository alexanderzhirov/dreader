/// Strict typed access to the small persistent-state records.
module ui.library.json_fields;

import std.json : JSONValue, JSONType;

const(JSONValue)* field(const ref JSONValue object, string key)
{
	if (object.type != JSONType.object)
		return null;
	return key in object.object;
}

bool unsignedField(const ref JSONValue object, string name, out ulong number)
{
	auto value = field(object, name);
	if (value is null)
		return false;
	if (value.type == JSONType.uinteger) {
		number = value.uinteger;
		return true;
	}
	if (value.type == JSONType.integer && value.integer >= 0) {
		number = cast(ulong) value.integer;
		return true;
	}
	return false;
}

bool numberField(const ref JSONValue object, string name, out double number)
{
	auto value = field(object, name);
	if (value is null)
		return false;
	switch (value.type) {
	case JSONType.float_:
		number = value.floating;
		return true;
	case JSONType.integer:
		number = cast(double) value.integer;
		return true;
	case JSONType.uinteger:
		number = cast(double) value.uinteger;
		return true;
	default:
		return false;
	}
}

bool textField(const ref JSONValue object, string name, out string text)
{
	auto value = field(object, name);
	if (value is null || value.type != JSONType.string)
		return false;
	text = value.str;
	return true;
}

bool boolField(const ref JSONValue object, string name, out bool value)
{
	auto entry = field(object, name);
	if (entry is null || (entry.type != JSONType.true_ && entry.type != JSONType.false_))
		return false;
	value = entry.boolean;
	return true;
}
