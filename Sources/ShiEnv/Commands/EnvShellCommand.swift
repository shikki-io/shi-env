import Foundation
import ShellKit

// MARK: - EnvShellCommand
//
// `shi env shell <addr>`
//
// SSH-only TTY into the service's host. NEVER opens kotoba subscription.
//
// BR-SEV-13: distinct semantic from `attach`. No kotoba pipeline.
// Use case: quick debug, log peek, restart a service.
//
// Spec: features/shi-env-verbs-2026-05-31.md §3.5b

public struct EnvShellCommand: Sendable {

    public struct Options: Sendable {
        public var workingDir: String?
        public init(workingDir: String? = nil) { self.workingDir = workingDir }
    }

    private let shikkiRoot: URL

    public init(shikkiRoot: URL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".shikki")) {
        self.shikkiRoot = shikkiRoot
    }

    public func run(
        address: String,
        options: Options = Options(),
        outputStream: inout some TextOutputStream
    ) async throws -> Int32 {

        let indexActor = MotoEnvironmentIndex(shikkiRoot: shikkiRoot)
        guard let index = try await indexActor.loadIndex() else {
            fputs("No index. Run: shi env reindex\n", stderr)
            return 1
        }

        let entries = EnvCommand.expandAddress(address, in: index)
        guard let entry = entries.first else {
            fputs("No environment matches: \(address)\n", stderr)
            return 1
        }

        let manifestURL = shikkiRoot
            .appending(component: "workspaces")
            .appending(component: entry.workspace)
            .appending(component: "projects")
            .appending(component: entry.project)
            .appendingPathComponent(entry.manifestPath.replacingOccurrences(of: ".yml", with: ".json"))

        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? EnvironmentManifest.decode(fromJSON: data)
        else {
            fputs("Could not load manifest for \(entry.dotAddress)\n", stderr)
            return 1
        }

        guard manifest.provider.kind != .local else {
            outputStream.write("Host is local (127.0.0.1) — no SSH needed. Spawning local shell...\n")
            return try await spawnLocalShell()
        }

        guard let ssh = manifest.provider.ssh else {
            fputs("No SSH config for \(manifest.provider.host)\n", stderr)
            return 1
        }

        outputStream.write("Connecting: \(ssh.user)@\(manifest.provider.host)\n")
        outputStream.write("(kotoba NOT active — use `shi env attach` for multimedia session)\n\n")

        return try await sshConnect(
            host: manifest.provider.host,
            user: ssh.user,
            workingDir: options.workingDir
        )
    }

    // MARK: - Private

    /// An interactive `ssh -t` the operator types into.
    ///
    /// `TerminalProcess` owns the shape: the child inherits the real terminal, so
    /// `ssh -t` can allocate a remote pty and the shell keeps echo, job control and
    /// window size. A non-zero code is a RESULT here, not an error — a remote shell
    /// that exits 1 is answering.
    private func sshConnect(host: String, user: String, workingDir: String?) async throws -> Int32 {
        var args = [
            "ssh",
            "-t",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ConnectTimeout=15",
            "\(user)@\(host)",
        ]
        if let cwd = workingDir {
            args.append("cd \(cwd) && exec $SHELL -l")
        }
        // WHY: unbounded — the operator decides when an interactive session ends.
        return try await TerminalProcess.run(args, deadline: .unbounded).exitCode
    }

    /// The local login shell, when no remote host is configured.
    private func spawnLocalShell() async throws -> Int32 {
        try await TerminalProcess.run(["sh", "-l"], deadline: .unbounded).exitCode
    }
}
