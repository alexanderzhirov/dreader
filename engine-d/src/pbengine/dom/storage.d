/// Bounded growth of the document's GC-owned arenas.
module pbengine.dom.storage;

import pbengine.arena : growArena, ArenaFailure;
import pbengine.dom.types : DomFailure;

package(pbengine.dom):

/// Grows `data` to `required` entries within `limit`, reporting failures.
nothrow bool reserve(T)(ref T[] data, uint required, uint limit,
		ref DomFailure failure, DomFailure limitFailure)
{
	final switch (growArena(data, required, limit)) {
	case ArenaFailure.none:
		return true;
	case ArenaFailure.limit:
		failure = limitFailure;
		return false;
	case ArenaFailure.allocation:
		failure = DomFailure.allocation;
		return false;
	}
}
