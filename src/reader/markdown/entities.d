/// Exact named HTML reference lookup; immutable standard data, no C ABI.
module reader.markdown.entities;

import reader.markdown.entities_data : entityNames, entityData;
import core.stdc.string : memcmp;
import std.algorithm.comparison : min;

package(reader.markdown):
@nogc nothrow:

bool namedEntity(const(char)[] name, out uint first, out uint second)
{
	// Include & and ; in the comparison: a prefix isn't an entity.
	if (name.length < 3 || name.length > 33 || name[0] != '&' || name[$ - 1] != ';')
		return false;
	size_t low, high = entityData.length;
	while (low < high) {
		const mid = low + (high - low) / 2;
		const record = entityData[mid];
		const candidate = entityNames[record.offset .. record.offset + record.length];
		const n = min(name.length, candidate.length);
		const ordering = memcmp(name.ptr, candidate.ptr, n);
		if (ordering < 0 || (ordering == 0 && name.length < candidate.length))
			high = mid;
		else if (ordering > 0 || name.length > candidate.length)
			low = mid + 1;
		else {
			first = record.first;
			second = record.second;
			return true;
		}
	}
	return false;
}
