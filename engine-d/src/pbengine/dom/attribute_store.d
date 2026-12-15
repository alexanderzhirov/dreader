/// Attributes of a Document: ordered per-element lists, HTML
/// case-insensitive lookup and namespaced (foreign content) access.
module pbengine.dom.attribute_store;

package(pbengine.dom):

mixin template AttributeStore() {
	import pbengine.dom.types : NodeId, NodeKind, Attribute, TextRef, DomFailure;
	import pbengine.dom.namespaces : DomNamespace, svgAttributeCase;
	import pbengine.dom.ascii : asciiEqual, byteEqual;
	import pbengine.dom.storage : reserve;

	bool getAttribute(NodeId id, const(char)[] attributeName, out const(char)[] value) const nothrow @nogc
	{
		value = null;
		auto n = node(id);
		if (n is null || n.kind != NodeKind.element)
			return false;
		for (uint at = n.firstAttribute; at != 0;) {
			auto a = attr(at);
			if (a is null)
				return false; // invalid internal id, defensive
			if (n.namespaceId == DomNamespace.html ? asciiEqual(string(a.name),
					attributeName) : byteEqual(string(a.name), attributeName)) {
				value = string(a.value);
				return true;
			}
			at = a.nextAttribute;
		}
		return false;
	}

	// getAttribute distinguishes a missing attribute from an empty one.
	const(char)[] attribute(NodeId id, const(char)[] attributeName) const nothrow @nogc
	{
		const(char)[] value;
		return getAttribute(id, attributeName, value) ? value : null;
	}

	private uint findAttribute(NodeId element, const(char)[] key,
			bool useNamespace, DomNamespace attrNamespace) const nothrow @nogc
	{
		auto n = node(element);
		if (n is null || n.kind != NodeKind.element)
			return 0;
		for (uint at = n.firstAttribute; at; at = attr(at).nextAttribute) {
			const a = attr(at);
			auto qualified = string(a.name);
			if (useNamespace) {
				if (a.namespaceId != attrNamespace)
					continue;
				foreach (i, ch; qualified)
					if (ch == ':') {
						qualified = qualified[i + 1 .. $];
						break;
					}
				if (byteEqual(qualified, key))
					return at;
			} else if (n.namespaceId == DomNamespace.html ? asciiEqual(qualified,
					key) : byteEqual(qualified, key))
				return at;
		}
		return 0;
	}

	bool getAttributeNS(NodeId element, DomNamespace ns, const(char)[] localName,
			out const(char)[] value) const nothrow @nogc
	{
		const at = findAttribute(element, localName, true, ns);
		value = at ? string(attr(at).value) : null;
		return at != 0;
	}

	// Allocate or replace a named attribute; preserving insertion order.
	// First duplicate wins in appendAttribute(), used only by the parser.
	const(char)[] parsedAttributeName(NodeId element, const(char)[] key) const nothrow @nogc
	{
		const n = node(element);
		return n !is null && n.namespaceId == DomNamespace.svg ? svgAttributeCase(key) : key;
	}

	bool appendAttribute(NodeId element, const(char)[] attributeName, const(char)[] value) nothrow
	{
		auto n = node(element);
		if (n !is null && n.namespaceId == DomNamespace.svg) {
			attributeName = svgAttributeCase(attributeName);
			// Foreign content adjusts standard qualified attribute namespaces.
			if (asciiEqual(attributeName, "xmlns") || (attributeName.length >= 6
					&& asciiEqual(attributeName[0 .. 6], "xmlns:")))
				return putAttribute(element, DomNamespace.xmlns,
						attributeName, value, false, true);
			if (attributeName.length >= 6 && asciiEqual(attributeName[0 .. 6], "xlink:"))
				return putAttribute(element, DomNamespace.xlink,
						attributeName, value, false, true);
			if (attributeName.length >= 4 && asciiEqual(attributeName[0 .. 4], "xml:"))
				return putAttribute(element, DomNamespace.xml, attributeName, value, false, true);
		}
		return putAttribute(element, DomNamespace.none, attributeName, value, false, false);
	}

	bool setAttribute(NodeId element, const(char)[] attributeName, const(char)[] value) nothrow
	{
		return putAttribute(element, DomNamespace.none, attributeName, value, true, false);
	}

	bool setAttributeNS(NodeId element, DomNamespace ns,
			const(char)[] qualifiedName, const(char)[] value) nothrow
	{
		return putAttribute(element, ns, qualifiedName, value, true, true);
	}

	private bool putAttribute(NodeId element, DomNamespace ns, const(char)[] key,
			const(char)[] value, bool replace, bool useNamespace) nothrow
	{
		failure = DomFailure.none;
		auto n = node(element);
		if (n is null || n.kind != NodeKind.element || !key.length
				|| aliasesStrings(key) || aliasesStrings(value)) {
			failure = DomFailure.invalid;
			return false;
		}
		auto local = key;
		if (useNamespace)
			foreach (i, ch; key)
				if (ch == ':') {
					local = key[i + 1 .. $];
					break;
				}
		const existing = findAttribute(element, local, useNamespace, ns);
		if (existing) {
			if (!replace) {
				failure = DomFailure.invalid;
				return false;
			}
			auto a = &attributes[existing - 1];
			TextRef storedValue, storedName = a.name;
			const oldBytes = bytesUsed;
			if ((useNamespace && !byteEqual(string(a.name), key) && !store(key,
					false, storedName)) || !store(value, false, storedValue)) {
				bytesUsed = oldBytes;
				return false;
			}
			a.name = storedName;
			a.value = storedValue;
			return true;
		}
		if (attrsUsed >= limits.maxAttributes) {
			failure = DomFailure.attributeLimit;
			return false;
		}
		const required = attrsUsed + 1;
		if (!reserve(attributes, required, limits.maxAttributes, failure,
				DomFailure.attributeLimit))
			return false;
		Attribute newAttr;
		newAttr.namespaceId = ns;
		const oldBytes = bytesUsed;
		if (!store(key, !useNamespace && n.namespaceId == DomNamespace.html,
				newAttr.name) || !store(value, false, newAttr.value)) {
			bytesUsed = oldBytes;
			return false;
		}
		attributes[attrsUsed] = newAttr;
		attrsUsed = required;
		auto writableNode = &nodes[element - 1];
		if (!writableNode.lastAttribute)
			writableNode.firstAttribute = required;
		else
			attributes[writableNode.lastAttribute - 1].nextAttribute = required;
		writableNode.lastAttribute = required;
		++writableNode.attributeCount;
		return true;
	}

	bool removeAttribute(NodeId element, const(char)[] key) nothrow @nogc
	{
		return removeMatchingAttribute(element, DomNamespace.none, key, false);
	}

	bool removeAttributeNS(NodeId element, DomNamespace ns, const(char)[] key) nothrow @nogc
	{
		return removeMatchingAttribute(element, ns, key, true);
	}

	private bool removeMatchingAttribute(NodeId element, DomNamespace ns,
			const(char)[] key, bool useNamespace) nothrow @nogc
	{
		failure = DomFailure.none;
		auto n = node(element);
		if (n is null || n.kind != NodeKind.element) {
			failure = DomFailure.invalid;
			return false;
		}
		const target = findAttribute(element, key, useNamespace, ns);
		if (!target)
			return true;
		auto writable = &nodes[element - 1];
		uint previous;
		for (uint at = writable.firstAttribute; at && at != target; at = attr(at).nextAttribute)
			previous = at;
		const next = attr(target).nextAttribute;
		if (previous)
			attributes[previous - 1].nextAttribute = next;
		else
			writable.firstAttribute = next;
		if (writable.lastAttribute == target)
			writable.lastAttribute = previous;
		--writable.attributeCount;
		return true;
	}
}
