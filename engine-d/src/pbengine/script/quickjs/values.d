/// The renderer's typed values and native host objects. Raw object handles
/// are scoped by their owning Realm; persistent host identity is registered
/// there, not hidden in mutable JavaScript-visible properties.
module pbengine.script.quickjs.values;
import pbengine.script.quickjs.abi;
import pbengine.script.quickjs.owned;
import pbengine.script.quickjs.types;
import pbengine.script.quickjs.realm : Interpreter, NativeContext;
import std.conv : to;
import std.string : toStringz;
import std.math : isNaN;

enum ValueKind : ubyte {
	undefined,
	nullValue,
	boolean,
	number,
	text,
	object,
	symbol
}

struct Value {
	private ValueKind tag;
	private wstring textValue;
	// Text crossing the QuickJS boundary without surrogates stays in its
	// UTF-8 form; UTF-16 units are produced only when a caller asks.
	private string utf8Value;
	private bool utf8Backed;
	private double numeric;
	private bool booleanValue;
	private JsObject objectValue;
	static @property Value undefinedValue()
	{
		return Value.init;
	}

	static @property Value nullValue()
	{
		Value v;
		v.tag = ValueKind.nullValue;
		return v;
	}

	static Value boolean(bool b)
	{
		Value v;
		v.tag = ValueKind.boolean;
		v.booleanValue = b;
		return v;
	}

	static Value number(double n)
	{
		Value v;
		v.tag = ValueKind.number;
		v.numeric = n;
		return v;
	}

	static Value text(wstring t)
	{
		Value v;
		v.tag = ValueKind.text;
		v.textValue = t;
		return v;
	}
	/// Text from valid UTF-8 (the DOM dispatcher's and a realm's native form).
	static Value utf8(string t)
	{
		Value v;
		v.tag = ValueKind.text;
		v.utf8Value = t;
		v.utf8Backed = true;
		return v;
	}

	static Value object(JsObject o)
	{
		if (o is null)
			throw new JsError(ErrorKind.type, Span.init, "null host object");
		Value v;
		v.tag = ValueKind.object;
		v.objectValue = o;
		return v;
	}

	static Value nativeFunction(Value delegate(Value[]) callback)
	{
		return object(new NativeFunction(callback));
	}

	package static Value symbol(JsObject handle)
	{
		Value v;
		v.tag = ValueKind.symbol;
		v.objectValue = handle;
		return v;
	}

	@property ValueKind kind() const
	{
		return tag;
	}

	@property bool isNullish() const
	{
		return tag == ValueKind.undefined || tag == ValueKind.nullValue;
	}

	private void require(ValueKind expected) const
	{
		if (tag != expected)
			throw new JsError(ErrorKind.type, Span.init, "script value has a different type");
	}

	@property wstring asText() const
	{
		require(ValueKind.text);
		return utf8Backed ? utf8Value.to!wstring : textValue;
	}
	/// UTF-8 text; throws `UTFException` for an unpaired UTF-16 surrogate.
	@property string asUtf8() const
	{
		require(ValueKind.text);
		return utf8Backed ? utf8Value : textValue.to!string;
	}

	package @property bool hasUtf8() const
	{
		return tag == ValueKind.text && utf8Backed;
	}

	package @property bool emptyText() const
	{
		return utf8Backed ? utf8Value.length == 0 : textValue.length == 0;
	}

	@property double asNumber() const
	{
		require(ValueKind.number);
		return numeric;
	}

	@property bool asBoolean() const
	{
		require(ValueKind.boolean);
		return booleanValue;
	}

	@property JsObject asObject()
	{
		require(ValueKind.object);
		return objectValue;
	}

	package @property JsObject rawObject()
	{
		return objectValue;
	}
}

bool truthy(Value value)
{
	final switch (value.kind) {
	case ValueKind.undefined:
	case ValueKind.nullValue:
		return false;
	case ValueKind.boolean:
		return value.asBoolean;
	case ValueKind.number:
		return value.asNumber != 0 && !isNaN(value.asNumber);
	case ValueKind.text:
		return !value.emptyText;
	case ValueKind.object:
	case ValueKind.symbol:
		return true;
	}
}

struct PropertyDescriptor {
	Value getter, setter;
	bool enumerable, configurable;
	static PropertyDescriptor access(Value getter, Value setter, bool enumerable, bool configurable)
	{
		return PropertyDescriptor(getter, setter, enumerable, configurable);
	}
}

class JsObject {
	package Interpreter realm;
	package JSValue handle = undefinedRaw;
	package bool registered;
	// Construct an application-owned node whose identity can be checked by
	// a host method, or an ephemeral wrapper of an existing JS object.
	this(JsObject prototype)
	{
		if (prototype is null)
			throw new JsError(ErrorKind.type, Span.init, "host prototype required");
		prototype.realm.attachObject(this, prototype.handle);
	}

	package this()
	{
	}

	package this(Interpreter vm, JSValue raw)
	{
		realm = vm;
		handle = raw;
	}

	@property wstring typeTag() const
	{
		return "Object"w;
	}

	Value settled()
	{
		return realm.settled(Value.object(this));
	}

	bool same(JsObject other)
	{
		return other !is null && realm is other.realm
			&& rawTag(handle) == rawTag(other.handle) && pointer(handle) == pointer(other.handle);
	}

	void setPrototype(JsObject prototype)
	{
		if (prototype is null)
			throw new JsError(ErrorKind.type, Span.init, "local prototype required");
		if (realm is null)
			prototype.realm.ensureObject(this);
		if (realm !is prototype.realm)
			throw new JsError(ErrorKind.type, Span.init, "foreign script prototype");
		realm.checkStatus(JS_SetPrototype(realm.ctx, handle, prototype.handle));
	}

	void defineData(wstring key, Value value, bool writable = true,
			bool enumerable = true, bool configurable = true)
	{
		auto descriptor = (writable ? propWritable : 0) | (enumerable
				? propEnumerable : 0) | (configurable ? propConfigurable : 0);
		auto raw = realm.toRaw(value);
		realm.checkStatus(JS_DefinePropertyValueStr(realm.ctx, handle,
				key.to!string.toStringz, raw, descriptor | propThrow));
	}

	bool defineOwn(wstring key, PropertyDescriptor descriptor, size_t maxProperties = 4096)
	{
		auto atom = JS_NewAtom(realm.ctx, key.to!string.toStringz);
		if (!atom)
			realm.throwException();
		scope (exit)
			JS_FreeAtom(realm.ctx, atom);
		auto getter = Owned(realm.ctx, realm.toRaw(descriptor.getter));
		auto setter = Owned(realm.ctx, realm.toRaw(descriptor.setter));
		auto flags = (descriptor.enumerable ? propEnumerable : 0) | (descriptor.configurable
				? propConfigurable : 0) | propThrow;
		realm.checkStatus(JS_DefinePropertyGetSet(realm.ctx, handle, atom,
				getter.release(), setter.release(), flags));
		return true;
	}

	void setOwn(wstring key, Value value, size_t maxProperties = 4096)
	{
		realm.checkStatus(JS_SetPropertyStr(realm.ctx, handle,
				key.to!string.toStringz, realm.toRaw(value)));
	}
}

class JsCallable : JsObject {
	package this()
	{
	}

	package this(Interpreter vm, JSValue raw)
	{
		super(vm, raw);
	}
}

alias NativeMethod = Value delegate(NativeContext, Value, Value[]);
alias NativeStaticMethod = Value function(NativeContext, Value, Value[]);
final class NativeFunction : JsCallable {
	package NativeMethod callback;
	package bool constructible;
	this(NativeMethod callback, bool constructible = false)
	{
		if (callback is null)
			throw new JsError(ErrorKind.type, Span.init, "local host callback required");
		this.callback = callback;
		this.constructible = constructible;
	}

	this(Value delegate(Value[]) callback)
	{
		if (callback is null)
			throw new JsError(ErrorKind.type, Span.init, "local host callback required");
		this((NativeContext _, Value receiver, Value[] args) => callback(args));
	}
}

final class JsThrown : Exception {
	Value value;
	Span span;
	this(Value value, Span span)
	{
		this.value = value;
		this.span = span;
		super("JavaScript value thrown");
	}
}
