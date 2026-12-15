# Reference QuickJS binding (tests only)

`d/` is a small, independent D binding to the same pinned QuickJS sources
(`third_party/quickjs`). The low-level ABI, timer, grapheme, DOM-bridge and
Canvas integration tests (`engine-d/tools/test-integrated.sh`) link it to
check the engine's host objects against a second binding. It is not on the
import path of the reader, the interface or the media worker, and the
packaged binaries never contain it.
