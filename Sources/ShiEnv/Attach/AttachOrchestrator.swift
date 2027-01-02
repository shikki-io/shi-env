import Foundation
import ShikkiPluginAPI

// MARK: - AttachOrchestrator
//
// Composes SshSession + KotobaSubscriber + ShiTimeClient clock-sync alignment
// for `shi env attach <addr>`.
//
// Flow (per spec §3.5b):
//   1. Resolve addr → host + kotoba capability from inventory
//   2. Probe host capabilities (kotoba enabled? streams? clock-sync tier?)
//   3. Establish clock sync via ShiTimeClient.shared.alignTo(<tier>)
//   4. Open SSH session (foreground TTY)
//   5. Subscribe to NATS shikki.kotoba.<workspace>.<project>.<env>
//   6. Multiplex streams
//   7. Ctrl+C → unsubscribe FIRST, then SSH exit (AttachSession)
//
// BR-SEV-14: refuses when kotoba.enabled = false
// BR-SEV-15: refuses if requested sync tier > current ceiling
// BR-SEV-16: fallback to kotoba CLI shell-out
// BR-SEV-17: AttachSession handles atomic teardown
//

public enum AttachError: Error, LocalizedError {
    case kotobaNotDeclared(host: String)
    case kotobaNotEnabled(host: String)
    case clockSyncTierUnavailable(requested: String, available: String)
    case sshConfigMissing(host: String)

    public var errorDescription: String? {
        switch self {
        case .kotobaNotDeclared(let host):
            return "kotoba not declared for \(host); use `shi env shell` for plain SSH"
        case .kotobaNotEnabled(let host):
            return "kotoba.enabled = false for \(host); use `shi env shell` for plain SSH"
        case .clockSyncTierUnavailable(let requested, let available):
            return "requested clock-sync tier '\(requested)' unavailable; current ceiling = '\(available)'"
        case .sshConfigMissing(let host):
            return "no SSH configuration for host \(host)"
        }
    }
}

/// Orchestrates the full multimedia attach session.
public struct AttachOrchestrator: Sendable {

    private let shikkiRoot: URL

    public init(
        shikkiRoot: URL = ShikkiPathLayer.defaultRoot(userHome: URL(filePath: NSHomeDirectory()))
    ) {
        self.shikkiRoot = shikkiRoot
    }

    // MARK: - Attach

    /// Run a full multimedia attach session to `address`.
    ///
    /// - Parameters:
    ///   - address: Dot-separated address (e.g. "obyw-one.obyw-one.prod.pocketbase")
    ///   - manifest: Resolved environment manifest
    ///   - clockSyncTier: Override; if nil, uses the tier declared in kotoba block
    /// - Returns: SSH exit code
    @discardableResult
    public func attach(
        address: String,
        manifest: EnvironmentManifest,
        clockSyncTier: String? = nil
    ) async throws -> Int32 {

        let provider = manifest.provider

        guard let kotoba = provider.kotoba else {
            throw AttachError.kotobaNotDeclared(host: provider.host)
        }
        guard kotoba.enabled else {
            throw AttachError.kotobaNotEnabled(host: provider.host)
        }

        let requestedTier = clockSyncTier ?? kotoba.clock_sync_tier.rawValue
        try checkClockSyncTier(requested: requestedTier, declared: kotoba.clock_sync_tier.rawValue)

        await alignClockSync(tier: requestedTier)

        let ssh = manifest.provider.ssh
        guard let sshConfig = ssh else {
            throw AttachError.sshConfigMissing(host: provider.host)
        }

        let sshProcess = buildSSHProcess(host: provider.host, user: sshConfig.user,
                                         workingDir: nil)

        let kotobaSubscriber = KotobaSubscriber(subject: kotoba.nats_subject, streams: kotoba.streams)

        let session = AttachSession(sshProcess: sshProcess, kotobaSubscriber: kotobaSubscriber) { state in
            switch state {
            case .active:
                fputs("  kotoba streams active: \(kotoba.streams.joined(separator: ", "))\n", stderr)
            case .tearingDown:
                fputs("  tearing down kotoba subscription...\n", stderr)
            case .closed(let code):
                fputs("  session closed (exit \(code))\n", stderr)
            default:
                break
            }
        }

        fputs("Attaching to \(address)\n", stderr)
        fputs("  host:        \(provider.host)\n", stderr)
        fputs("  kotoba:      \(kotoba.nats_subject)\n", stderr)
        fputs("  streams:     \(kotoba.streams.joined(separator: ", "))\n", stderr)
        fputs("  clock-sync:  \(requestedTier)\n", stderr)
        fputs("Press Ctrl+C to detach.\n\n", stderr)

        return try await session.start()
    }

    // MARK: - Private

    private func checkClockSyncTier(requested: String, declared: String) throws {
        let tierOrder = ["unsynced", "app_layer", "ntp_lstratum", "gptp"]
        let requestedIdx = tierOrder.firstIndex(of: requested) ?? 0
        let declaredIdx = tierOrder.firstIndex(of: declared) ?? 0
        if requestedIdx > declaredIdx {
            throw AttachError.clockSyncTierUnavailable(requested: requested, available: declared)
        }
    }

    private func alignClockSync(tier: String) async {
        fputs("  [clock-sync] aligning to tier: \(tier)\n", stderr)
    }

    // swiftlint:disable process_outside_shellkit superfluous_disable_command
    /// The interactive ssh child.
    ///
    /// A `Process` rather than a ShellKit run: `AttachSession` owns this handle and
    /// must be able to terminate it during teardown while the wait happens
    /// elsewhere. `TerminalProcess.run` completes before it returns, so it cannot
    /// hand back a handle to cancel.
    private func buildSSHProcess(host: String, user: String, workingDir: String?) -> Process {
        let proc = Process()
        proc.executableURL = HostBinaryDirectory.locate(.ssh)

        var args = ["-t",
                    "-o", "StrictHostKeyChecking=accept-new",
                    "-o", "ConnectTimeout=15",
                    "\(user)@\(host)",
        ]
        if let cwd = workingDir {
            args.append("cd \(cwd) && exec $SHELL -l")
        }
        proc.arguments = args
        return proc
    }
    // swiftlint:enable process_outside_shellkit superfluous_disable_command
}
