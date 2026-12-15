// Thin QuickJS adapter for the independent D DOM dispatcher.
module pbengine.webdom.bridge;

import pbengine.dom : Document;
import pbengine.js : JsVm, JsResult;
import pbengine.webdom.geometry : GeometryProvider;
import pbengine.webdom.dispatch : DomDispatcher;
import pbengine.webdom.facade : domFacade;
import core.memory : GC;
import core.exception : OutOfMemoryError;

private extern (C) nothrow int callDom(void* opaque, size_t argc,
		const(char*)* argv, const(size_t)* lengths, const(char)** output, size_t* outputLength)
{
	auto bridge = cast(DomDispatcher) opaque;
	const(char)[] text;
	const success = bridge.invokeRaw(argc, argv, lengths, text);
	*output = text.ptr;
	*outputLength = text.length;
	return success ? 1 : 0;
}

private extern (C) nothrow @nogc void releaseDom(void* opaque)
{
	auto bridge = cast(DomDispatcher) opaque;
	bridge.close();
	GC.removeRoot(opaque);
}

/// Bind local DOM host APIs. Document and geometry.opaque must stay alive
/// until the VM closes; the production bridge uses the same operation table.
bool bindWebDom(JsVm vm, ref Document doc, GeometryProvider geometry = GeometryProvider.init) nothrow
{
	if (!vm.isOpen || doc is null || !doc.root)
		return false;
	DomDispatcher bridge;
	try {
		bridge = new DomDispatcher(doc, geometry);
		GC.addRoot(cast(void*) bridge);
	} catch (OutOfMemoryError) {
		return false;
	}
	if (!vm.registerHost("__pbengineDOM", cast(void*) bridge, &callDom, &releaseDom)) {
		releaseDom(cast(void*) bridge);
		return false;
	}
	JsResult result;
	return vm.eval(domFacade, result);
}
