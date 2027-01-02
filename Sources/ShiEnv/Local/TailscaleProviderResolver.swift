import CoreKit
import Foundation
import ShellKit

// MARK: - TailscaleProviderResolver
//
// Resolves `tailscale-overlay` provider kind (BR-SELP-14, §3.7).
// Reads `tailscale status --json` via a subprocess and maps
// `services[].target_host` (Tailscale MagicDNS name) → overlay IP.
//
// Falls back to single-host 127.0.0.1 if Tailscale is unavailable
// (per §3.7: "Falls back to single-host local-loopback if Tailscale unavailable").
//

public struct TailscaleProviderResolver: Sendable {

    public struct TailscaleHost: Sendable, Equatable {
        public let name: String
        public let ip: String

        public init(name: String, ip: String) {
            self.name = name
            self.ip = ip
        }
    }

    public struct ResolutionResult: Sendable {
        /// Map of Tailscale MagicDNS hostname → overlay IP.
        public let hostToIP: [String: String]
        /// True if Tailscale was available and responded.
        public let tailscaleAvailable: Bool
        /// Detail message (e.g. error description when unavailable).
        public let detail: String?

        public init(hostToIP: [String: String], tailscaleAvailable: Bool, detail: String? = nil) {
            self.hostToIP = hostToIP
            self.tailscaleAvailable = tailscaleAvailable
            self.detail = detail
        }
    }

    /// Wall-clock budget for one `tailscale` invocation.
    public static let commandTimeout: TimeInterval = 15

    private let tailscaleBinary: String
    private let shell: any ShellExecutorProtocol

    /// - Parameters:
    ///   - tailscaleBinary: Path to `tailscale` CLI. Override in tests.
    ///   - shell: the subprocess seam. Defaults to
    ///     ``ShellKit/TimedShellExecutor``; inject a double in tests.
    public init(
        tailscaleBinary: String? = nil,
        shell: any ShellExecutorProtocol = TimedShellExecutor()
    ) {
        self.tailscaleBinary = tailscaleBinary ?? HostBinaryDirectory.path(.tailscale)
        self.shell = shell
    }

    /// Resolve all Tailscale hostnames to IPs from `tailscale status --json`.
    public func resolve() async -> ResolutionResult {
        let result = await runTailscale(["status", "--json"])
        guard result.exitCode == 0, !result.output.isEmpty else {
            return ResolutionResult(
                hostToIP: [:],
                tailscaleAvailable: false,
                detail: result.error.isEmpty ? "tailscale binary not found or daemon not running" : result.error
            )
        }

        guard let data = result.output.data(using: .utf8) else {
            return ResolutionResult(hostToIP: [:], tailscaleAvailable: false, detail: "failed to decode tailscale output")
        }

        do {
            let decoder = JSONCodec()
            let status = try decoder.decode(StatusOutput.self, from: data)
            var map: [String: String] = [:]

            if let selfNode = status.Self_, let ip = selfNode.TailscaleIPs.first {
                map[selfNode.HostName] = ip
            }
            for (_, peer) in status.Peer ?? [:] {
                if let ip = peer.TailscaleIPs.first {
                    map[peer.HostName] = ip
                }
            }
            return ResolutionResult(hostToIP: map, tailscaleAvailable: true)
        } catch {
            return ResolutionResult(
                hostToIP: [:],
                tailscaleAvailable: false,
                detail: "parse error: \(error.localizedDescription)"
            )
        }
    }

    /// Resolve a specific set of MagicDNS hostnames to IPs.
    /// Missing names fall back to 127.0.0.1 (single-host fallback per §3.7).
    public func resolveHosts(_ names: [String]) async -> [String: String] {
        let all = await resolve()
        var result: [String: String] = [:]
        for name in names {
            result[name] = all.hostToIP[name] ?? "127.0.0.1"
        }
        return result
    }

    // MARK: Private

    private struct ShellResult {
        let exitCode: Int32
        let output: String
        let error: String
    }

    private func runTailscale(_ args: [String]) async -> ShellResult {
        do {
            let result = try await shell.run(
                [tailscaleBinary] + args,
                cwd: nil,
                env: nil,
                timeout: Self.commandTimeout,
                stdin: nil
            )
            return ShellResult(
                exitCode: result.exitCode,
                output: result.stdoutString,
                error: result.stderrString
            )
        } catch {
            return ShellResult(exitCode: 127, output: "", error: "\(error)")
        }
    }
}

// MARK: - StatusOutput (decoded from `tailscale status --json`)

/// One peer in `tailscale status --json`.
private struct TailscalePeer: Decodable {
    let HostName: String
    let TailscaleIPs: [String]
}

/// Minimal shape of `tailscale status --json` output.
///
/// File scope rather than nested: as a nested type its own members sat two levels
/// deep, past the fleet nesting limit.
private struct StatusOutput: Decodable {
    let Self_: TailscalePeer?
    let Peer: [String: TailscalePeer]?

    enum CodingKeys: String, CodingKey {
        case Self_ = "Self"
        case Peer
    }
}
