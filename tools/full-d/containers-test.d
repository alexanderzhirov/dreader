/// Druntime unittest entry point for the parser scratch and cache retention.
/// The package name grants access to the bounded cache queue for an
/// additional cross-mode stress test without exposing a production API.
module reader.native_diagrams.containers_test;

import pod = reader.markdown.native.pod_storage;
import retention = reader.native_diagrams.retained;
import reader.native_diagrams.retained : RecentSet;
import core.stdc.stdio : printf;

private enum scratchTests = __traits(getUnitTests, pod).length;
private enum retentionTests = __traits(getUnitTests, retention).length;

static assert(retentionTests == 1);
// The second test allocates a GC-managed string, grows its externally
// registered scratch owner, and explicitly collects the D heap.
static assert(scratchTests == 2);

private struct Candidate {
	ulong size;
	uint timestamp, name;
}

private bool older(const ref Candidate a, const ref Candidate b) pure nothrow @nogc @safe
{
	return a.timestamp < b.timestamp || (a.timestamp == b.timestamp && a.name < b.name);
}

private Candidate item(uint id) pure nothrow @nogc @safe
{
	return Candidate(1UL + (id * 13) % 71, id / 5, id);
}

/// Feed a reproducible permutation of all 127 IDs to a 16-entry queue,
/// including timestamp ties. The independent witness is the sorted suffix
/// of IDs, not an implementation-specific heap shape.
private void stressRetention() nothrow @nogc
{
	enum uint count = 127, capacity = 16;
	RecentSet!(Candidate, older) emptyQueue;
	assert(emptyQueue.configure(0));
	assert(!emptyQueue.append(item(1)) && emptyQueue.empty);
	assert(emptyQueue.fits(1, 1) && !emptyQueue.fits(2, 1));

	RecentSet!(Candidate, older) queue;
	assert(queue.configure(capacity));
	foreach (i; 0 .. count) {
		const candidate = item((i * 37) % count);
		if (queue.append(candidate))
			continue;
		assert(queue.prepareOldest());
		const oldest = queue.oldest();
		if (older(oldest, candidate))
			queue.replaceOldest(candidate);
	}

	ulong expectedBytes;
	foreach (id; count - capacity .. count) {
		expectedBytes += item(id).size;
	}
	enum ulong protectedBytes = 29;
	assert(queue.fits(protectedBytes, expectedBytes + protectedBytes));
	assert(!queue.fits(protectedBytes, expectedBytes + protectedBytes - 1));

	foreach (id; count - capacity .. count) {
		assert(queue.prepareOldest());
		const next = queue.oldest();
		assert(next.name == id && next.size == item(id).size);
		queue.removeOldest();
		expectedBytes -= next.size;
		assert(queue.fits(protectedBytes, expectedBytes + protectedBytes));
		assert(!queue.fits(protectedBytes, expectedBytes + protectedBytes - 1));
	}
	assert(queue.empty && expectedBytes == 0);
}

private int report() nothrow @nogc
{
	stressRetention();
	printf("D_CONTAINER_TEST status=PASS mode=full pointer_bytes=%zu scratch=%zu retention=%zu gc=1 stress=1\n",
			(void*).sizeof, scratchTests, retentionTests);
	return 0;
}

// --DRT-testmode=run-main runs the actual D module unit tests first;
// Druntime only enters this main if they all passed.
int main()
{
	return report();
}
