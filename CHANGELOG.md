# Changelog

## Unreleased

**Changed — the lock primitive is CoreKit's** `LockedState`. `AttachSession` paired a private
`NSLock` with the single state variable it guarded, and holds a `LockedState` now.

`KotobaSubscriber` is NOT converted. It carries the same `NSLock` shape, but its
`findKotobaCLI` hardcodes four install paths, which the repo's `hardcoded_path_construction`
rule rejects; touching the file for the lock makes that debt mine to clear, and composing
those paths is a separate change from moving a lock primitive.

The class keeps `@unchecked Sendable`, and the reason is worth recording: each still
stores a `Process` and a non-Sendable callback, so the conformance is not yet something
the compiler can check. Replacing the lock narrows what `@unchecked` is covering; it does
not remove the need for it.

**Added — CoreKit 0.25.0** as a dependency. shi-env had none, so the lock primitive
arrives with a new edge in the dependency graph rather than a local copy.
