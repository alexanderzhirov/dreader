module runtime_smoke;

import core.memory : GC;
import core.thread : Thread;
import std.algorithm : filter, map, sum;
import std.array : array;
import std.bigint : BigInt;
import std.exception : enforce;
import std.range : iota;
import std.stdio : writefln;

interface Number {
	int value() const;
}

final class Box : Number {
	private int number;

	this(int number)
	{
		this.number = number;
	}

	override int value() const
	{
		return number;
	}
}

@safe @nogc nothrow int twice(int value)
{
	return value * 2;
}

void main()
{
	// Ranges, dynamic arrays, higher-order functions and standard library.
	auto values = iota(1, 1001).filter!(x => x % 3 == 0)
		.map!twice
		.array;
	enforce(values.length == 333 && values.sum == 333_666);

	// Exact multiword arithmetic through the public Phobos BigInt API.
	// Partial-word right shifts also exercise the pinned ARM correction.
	auto expected = (BigInt(0x1234_5678_9abc_def0UL) << 72) + 0xabcd_ef01UL;
	foreach (shift; 1 .. 32) {
		auto value = (expected << shift) + ((1UL << shift) - 1);
		enforce((value >> shift) == expected);
	}

	// Runtime type information, interfaces, associative arrays, exceptions.
	Number[string] lookup;
	lookup["answer"] = new Box(42);
	enforce(lookup["answer"].value == 42);
	enforce(cast(Box) lookup["answer"]!is null);
	bool unwound, caught;
	try {
		scope (failure)
			unwound = true;
		throw new Exception("runtime smoke");
	} catch (Exception failure) {
		caught = failure.msg == "runtime smoke";
	}
	enforce(unwound && caught);

	// Validate a runtime-managed secondary thread and its GC allocations.
	int workerResult;
	auto worker = new Thread({
		int[] threadValues = [1, 2, 3, 4];
		threadValues ~= 5;
		workerResult = threadValues.sum;
	});
	worker.start();
	worker.join();
	enforce(workerResult == 15);

	const start = GC.profileStats();
	foreach (index; 0 .. 128) {
		auto garbage = new int[4096];
		garbage[index] = lookup["answer"].value;
		enforce(garbage[index] == 42);
	}
	GC.collect();
	const finish = GC.profileStats();
	const memory = GC.stats();
	enforce(finish.numCollections > start.numCollections);
	enforce(lookup["answer"].value == 42 && values.sum == 333_666);
	writefln("D_RUNTIME_SMOKE status=PASS pointer_bytes=%s gc_collections=%s "
			~ "gc_used_bytes=%s gc_free_bytes=%s gc_total_ms=%s gc_max_pause_ms=%s", (void*)
				.sizeof, finish.numCollections, memory.usedSize, memory.freeSize,
			finish.totalCollectionTime.total!"usecs" / 1000.0,
			finish.maxPauseTime.total!"usecs" / 1000.0);
}
