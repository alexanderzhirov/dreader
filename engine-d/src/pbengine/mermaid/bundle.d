/// Mermaid-specific facade over the bounded native local module pack.
module pbengine.mermaid.bundle;
import pbengine.script : Interpreter;
import pbengine.jsbridge.module_pack : NativeModulePack, NativeModulePackError;
public import pbengine.modules.types : ModulePackStats, ModulePackDiagnostic, ModulePackError;

bool registerModulePack(Interpreter vm, const(char)* path, out ModulePackStats stats,
		out ModulePackDiagnostic diagnostic, string requiredEntry = "mermaid.js") nothrow
{
	try {
		auto pack = new NativeModulePack(path);
		pack.registerInto(vm, requiredEntry);
		stats = pack.stats();
		return true;
	} catch (NativeModulePackError failure) {
		diagnostic = failure.diagnostic;
		return false;
	} catch (Exception) {
		diagnostic.problem = ModulePackError.registry;
		return false;
	}
}
