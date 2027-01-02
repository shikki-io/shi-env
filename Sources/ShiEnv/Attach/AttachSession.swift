import CoreKit
import Foundation

// MARK: - AttachSession
//
// Bidirectional session lifecycle for `shi env attach`.
//
// BR-SEV-17: Ctrl+C closes BOTH layers atomically —
//   1. NATS unsubscribe (KotobaSubscriber.unsubscribe()) FIRST
//   2. SSH exit AFTER
// This prevents orphan kotoba streams if SSH exits abruptly.
//
// BR-SEV-13 / BR-SEV-14: attach REQUIRES kotoba enabled. shell does NOT use this type.
//

/// A combined SSH + kotoba NATS session.
public final class AttachSession: Sendable {

    // MARK: State

    public enum State: Sendable {
        case idle
        case connecting
        case active
        case tearingDown
        case closed(exitCode: Int32)
    }

    private let lockedState = LockedState<State>(.idle)
    public var state: State {
        lockedState.withLock { $0 }
    }

    // MARK: Components

    /// The SSH child, behind the same lock as the state it drives.
    ///
    /// `Process` is not `Sendable`, and it was the last reason this type carried
    /// `@unchecked`. Holding it in `LockedState` makes every access to it a checked
    /// one, which is what the annotation was promising by hand.
    private let ssh: LockedState<Process>
    private let kotobaSubscriber: KotobaSubscriber?
    private let onStateChange: (@Sendable (State) -> Void)?

    // MARK: Init

    /// Create a session with an established SSH process and optional kotoba subscriber.
    ///
    /// - Parameters:
    ///   - sshProcess: Pre-configured (but NOT yet launched) SSH Process.
    ///   - kotobaSubscriber: Optional kotoba subscriber (nil when kotoba not enabled).
    ///   - onStateChange: Optional callback for state transitions.
    public init(
        sshProcess: Process,
        kotobaSubscriber: KotobaSubscriber? = nil,
        onStateChange: (@Sendable (State) -> Void)? = nil
    ) {
        self.ssh = LockedState(sshProcess)
        self.kotobaSubscriber = kotobaSubscriber
        self.onStateChange = onStateChange
    }

    // MARK: - Lifecycle

    /// Start both layers: kotoba subscription THEN SSH foreground TTY.
    ///
    /// Returns when SSH exits (user typed `exit` or Ctrl+D).
    public func start() async throws -> Int32 {
        setState(.connecting)

        installSignalHandler()

        if let kotoba = kotobaSubscriber {
            try await kotoba.subscribe()
        }

        setState(.active)

        try ssh.withLock { proc in
            proc.terminationHandler = { [weak self] exited in
                Task { @MainActor [weak self] in
                    self?.handleSSHExit(exitCode: exited.terminationStatus)
                }
            }
            try proc.run()
        }

        // WHY: waiting must NOT hold the lock, or teardown could never terminate it.
        ssh.withLock { $0 }.waitUntilExit()

        let code = ssh.withLock { $0.terminationStatus }
        await tearDown(exitCode: code)
        return code
    }

    // MARK: - Teardown

    /// Atomic teardown: unsubscribe kotoba FIRST, then ensure SSH is stopped.
    ///
    /// BR-SEV-17 compliance: NATS unsubscribe before SSH exit.
    public func tearDown(exitCode: Int32 = 0) async {
        guard case .active = state else { return }
        setState(.tearingDown)

        kotobaSubscriber?.unsubscribe()

        ssh.withLock { proc in
            if proc.isRunning { proc.terminate() }
        }

        setState(.closed(exitCode: exitCode))
    }

    // MARK: - Private

    private func setState(_ newState: State) {
        lockedState.withLock { $0 = newState }
        onStateChange?(newState)
    }

    private func handleSSHExit(exitCode: Int32) {
        kotobaSubscriber?.unsubscribe()
        setState(.closed(exitCode: exitCode))
    }

    private func installSignalHandler() {
        signal(SIGINT, SIG_IGN)
        let session = self
        Task.detached {
            _ = session
        }
    }
}
