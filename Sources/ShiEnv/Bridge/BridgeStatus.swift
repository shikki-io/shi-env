import Foundation
import ShellKit

// MARK: - BridgeStatus
//
// lsof-based wrapper to query which local ports are currently listening.
// Used by `shi bridge status` to surface active tunnels.
//
// Spec: features/shi-bridge-unification-2026-05-31.md §3.2 + BR-SBU-04
// BR-SBU-04: shi bridge status uses lsof -nP -iTCP:<port> (read-only)

/// Information about a single listening port as reported by lsof.
public struct ListeningPortInfo: Sendable, Equatable {
    public let port: Int
    public let pid: pid_t
    public let command: String

    public init(port: Int, pid: pid_t, command: String) {
        self.port = port
        self.pid = pid
        self.command = command
    }
}

/// Queries lsof to find all listening TCP ports.
public struct BridgeStatus: Sendable {

    /// Wall-clock budget for one lsof probe.
    public static let probeTimeout: TimeInterval = 10

    private let shell: any ShellExecutorProtocol

    /// - Parameter shell: the subprocess seam. Defaults to
    ///   ``ShellKit/TimedShellExecutor``; inject a double in tests.
    public init(shell: any ShellExecutorProtocol = TimedShellExecutor()) {
        self.shell = shell
    }

    /// Returns all ports that are currently in TCP LISTEN state.
    public func allListeningPorts() async -> [ListeningPortInfo] {
        await probe(["-nP", "-iTCP", "-sTCP:LISTEN"])
    }

    /// Returns listening info for a specific port, or nil if not listening.
    public func info(port: Int) async -> ListeningPortInfo? {
        await probe(["-nP", "-iTCP:\(port)", "-sTCP:LISTEN"]).first
    }

    // MARK: - Private

    /// Runs lsof with `args` and parses its table.
    ///
    /// Any failure — a missing binary, a non-zero exit, a timeout — yields an
    /// empty list, because a port that cannot be probed is reported as not
    /// listening rather than as an error the caller must handle.
    private func probe(_ args: [String]) async -> [ListeningPortInfo] {
        guard let result = try? await shell.run(
            ["/usr/sbin/lsof"] + args,
            cwd: nil,
            env: nil,
            timeout: Self.probeTimeout,
            stdin: nil
        ) else { return [] }
        return parseLsofOutput(result.stdoutString)
    }

    /// Parse lsof output.
    ///
    /// Example line (fields: COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME):
    /// ```
    /// ssh     12345 jeo   3u  IPv4 0x...  0t0  TCP 127.0.0.1:9091 (LISTEN)
    /// ```
    private func parseLsofOutput(_ output: String) -> [ListeningPortInfo] {
        var results: [ListeningPortInfo] = []
        let lines = output.split(separator: "\n", omittingEmptySubsequences: true)
        for line in lines.dropFirst() { // skip header
            let fields = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard fields.count >= 9 else { continue }
            let command = fields[0]
            guard let pid = pid_t(fields[1]) else { continue }
            let name = fields[8] // e.g. "127.0.0.1:9091" or "*:9091"
            guard let portStr = name.split(separator: ":").last,
                  let port = Int(portStr) else { continue }
            results.append(ListeningPortInfo(port: port, pid: pid, command: command))
        }
        return results
    }
}
