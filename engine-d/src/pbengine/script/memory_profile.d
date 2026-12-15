/// Renderer phase hooks remain independent of the script engine. QuickJS
/// has no instruction/allocation budget sampling; only explicit phases are
/// observed by an embedding diagnostic.
module pbengine.script.memory_profile;

alias MemoryObserver = void delegate(string, string);
alias HeapBudgetObserver = void delegate(size_t, size_t);
private MemoryObserver observer;
MemoryObserver setMemoryObserver(MemoryObserver next)
{
	auto previous = observer;
	observer = next;
	return previous;
}

void memoryCheckpoint(string stage, string detail = null)
{
	if (observer !is null)
		observer(stage, detail);
}

HeapBudgetObserver setHeapBudgetObserver(HeapBudgetObserver next)
{
	return null;
}
