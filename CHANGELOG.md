# Changelog

## Unreleased

**Changed — the lock primitive is CoreKit's** `LockedState`. `AttachSession` paired a private
`NSLock` with the single state variable it guarded, and holds a `LockedState` now.

`KotobaSubscriber` is converted too, and its lookup with it: `findKotobaCLI` spelled four
install paths as literals, including `/usr/bin/which`. Binaries now resolve through a typed
`HostBinary` / `HostBinaryDirectory` table whose cases compose URLs from components off
`PathVocabulary.filesystemRoot`, so no path is spelled anywhere. `which` is located the same
way instead of being assumed.

Both classes keep `@unchecked Sendable`, and the reason is worth recording: each still
stores a `Process` and a non-Sendable callback, so the conformance is not yet something
the compiler can check. Replacing the lock narrows what `@unchecked` is covering; it does
not remove the need for it.

**Added — CoreKit 0.25.0** as a dependency. shi-env had none, so the lock primitive
arrives with a new edge in the dependency graph rather than a local copy.
