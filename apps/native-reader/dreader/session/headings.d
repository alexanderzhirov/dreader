/// GC-owned exact heading index; duplicate IDs always keep the first match.
module dreader.session.headings;

import reader.markdown.model : Document, maxHeadings;
import core.exception : OutOfMemoryError;

final class HeadingLookup {
	private size_t[string] byId;
	private bool complete;

	/// Indexing is an optimization: allocation failure keeps linear lookup.
	bool rebuild(const Document doc) nothrow
	{
		clear();
		if (doc is null || doc.headingCount > maxHeadings)
			return false;
		try {
			size_t[string] next;
			foreach (index, const ref heading; doc.headings)
				if (heading.idText !in next)
					next[heading.idText] = index;
			byId = next;
			complete = true;
			return true;
		} catch (OutOfMemoryError) {
			clear();
			return false;
		}
	}

nothrow @nogc:
	@property bool indexed() const
	{
		return complete;
	}

	void clear()
	{
		byId = null;
		complete = false;
	}

	bool find(const Document doc, const(char)[] id, out size_t index) const
	{
		if (doc is null || doc.headingCount > maxHeadings)
			return false;
		if (complete) {
			if (auto hit = id in byId)
				if (*hit < doc.headingCount) {
					index = *hit;
					return true;
				}
			return false;
		}
		foreach (i, const ref heading; doc.headings)
			if (heading.idText == id) {
				index = i;
				return true;
			}
		return false;
	}
}
