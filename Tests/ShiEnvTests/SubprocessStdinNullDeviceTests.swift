import Testing
import Foundation
import ShellKit
@testable import ShiEnv

/// Asserts that shi-env's launchers hand their children `/dev/null` on fd 0.
///
/// Two layers, because they fail differently. The recording double proves
/// shi-env passes `stdin: nil` through the seam — the only part shi-env still
/// decides. The live probes prove the seam then really gives the child
/// `/dev/null`, so a future ShellKit that honoured `nil` as "inherit" would be
/// caught here rather than in production.
///
/// Each live probe replaces this process's fd 0 with a readable regular file
/// for the duration of the launch, so a runner whose own stdin is already
/// `/dev/null` cannot mask the defect. fd 0 is process-global, so the suite is
/// serialized.
///
/// Two migrated sites are NOT covered here, and the ratchet is their only
/// guard: `LocalBackend.shell` — both its callers sit inside `#if os(Linux)`,
/// so it is unreachable on macOS and is probed only on a Linux run — and
/// `EnvOpenCommand.shellRun`, which needs a manifest on disk before it
/// reaches the seam.
@Suite("Subprocess stdin — shi-env launchers give the child /dev/null", .serialized)
struct SubprocessStdinNullDeviceTests {

    // MARK: - Doubles

    /// Records the `stdin` argument every call hands the seam.
    private actor StdinRecordingExecutor: ShellExecutorProtocol {
        private(set) var calls: [(args: [String], stdin: Data?)] = []
        private let stdout: Data

        init(stdout: Data = Data()) {
            self.stdout = stdout
        }

        func record(_ args: [String], _ stdin: Data?) {
            calls.append((args: args, stdin: stdin))
        }

        func run(
            _ args: [String],
            cwd: String?,
            env: [String: String]?,
            timeout: TimeInterval,
            stdin: Data?
        ) async throws -> ShellCommandResult {
            record(args, stdin)
            return ShellCommandResult(exitCode: 0, stdout: stdout, stderr: Data(), duration: 0)
        }
    }

    // MARK: - Harness

    /// A verdict a probe child reports about its own fd 0.
    private enum StdinVerdict: String {
        case null
        case inherited
    }

    private func makeTempRoot() -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("shi-env-stdin-probe-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// Writes an executable `/bin/sh` probe that branches on whether its own
    /// fd 0 is `/dev/null`, ignoring whatever arguments the launcher passes.
    private func makeProbe(
        in root: URL,
        whenNull: String,
        whenInherited: String
    ) throws -> String {
        let script = """
        #!/bin/sh
        if [ /dev/stdin -ef /dev/null ]; then
        \(whenNull)
        else
        \(whenInherited)
        fi
        """
        let path = root.appendingPathComponent("probe.sh")
        try script.write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: path.path
        )
        return path.path
    }

    /// Runs `body` with this process's fd 0 pointing at a readable regular
    /// file, restoring the original descriptor afterwards.
    private func withNonNullStdin<T>(_ body: () async throws -> T) async throws -> T {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let marker = root.appendingPathComponent("not-dev-null")
        try Data("probe\n".utf8).write(to: marker)

        let markerFD = open(marker.path, O_RDONLY)
        try #require(markerFD >= 0, "could not open the stdin marker file")
        let savedFD = dup(0)
        try #require(savedFD >= 0, "could not duplicate fd 0")
        defer {
            dup2(savedFD, 0)
            close(savedFD)
            close(markerFD)
        }
        try #require(dup2(markerFD, 0) >= 0, "could not install the stdin marker on fd 0")

        return try await body()
    }

    // MARK: - TP-STDIN-01: every migrated launcher passes `stdin: nil`

    @Test("TP-STDIN-01: no migrated launcher hands the seam any stdin data")
    func testEveryLauncherPassesNilStdin() async throws {
        let tailscaleJSON = Data(#"{"Self":{"HostName":"h","TailscaleIPs":["100.64.0.1"]}}"#.utf8)

        var probes: [(name: String, exercise: @Sendable (StdinRecordingExecutor) async throws -> Void)] = [
            ("BridgeStatus.allListeningPorts", { _ = await BridgeStatus(shell: $0).allListeningPorts() }),
            ("BridgeStatus.info", { _ = await BridgeStatus(shell: $0).info(port: 8090) }),
            ("PortChecker.isListening", { _ = await PortChecker(shell: $0).isListening(port: 8090) }),
            ("SystemURLOpener.open", { await SystemURLOpener(shell: $0).open("http://127.0.0.1/") }),
            ("CaddyTrustChecker.isCAInstalled", { _ = try await CaddyTrustChecker(shell: $0).isCAInstalled() }),
            ("TimedSSHExecutor.run", {
                _ = try? await TimedSSHExecutor(sshKeyPath: "/dev/null", shell: $0)
                    .run(host: "h", user: "u", command: "true")
            }),
            ("RemoteSshBackend.status", {
                _ = try? await RemoteSshBackend(host: "h", shell: $0)
                    .status(service: "s", serviceEntry: ServiceEntry())
            }),
            ("TailscaleProviderResolver.resolve", {
                _ = await TailscaleProviderResolver(tailscaleBinary: "/usr/bin/true", shell: $0).resolve()
            }),
        ]
        #if os(Linux)
        probes.append(("LocalBackend.logs", {
            _ = try? await LocalBackend(shell: $0)
                .logs(service: "s", serviceEntry: ServiceEntry(), follow: false)
        }))
        #endif

        for probe in probes {
            let recorder = StdinRecordingExecutor(stdout: tailscaleJSON)
            try await probe.exercise(recorder)
            let calls = await recorder.calls

            // A probe that stops reaching the seam proves nothing, and would
            // pass this test forever by recording no calls at all.
            try #require(
                !calls.isEmpty,
                "\(probe.name) never reached the shell seam — the probe is broken, not the code"
            )
            for call in calls {
                #expect(
                    call.stdin == nil,
                    "\(probe.name) handed the seam \(call.stdin?.count ?? 0) bytes of stdin for \(call.args)"
                )
            }
        }
    }

    // MARK: - TP-STDIN-02: the seam really yields /dev/null (capture-stdout)

    @Test("TP-STDIN-02: TailscaleProviderResolver's child sees /dev/null, not the parent's stdin")
    func testTailscaleResolverRedirectsStdin() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let probe = try makeProbe(
            in: root,
            whenNull: #"printf '{"Self":{"HostName":"stdin-null","TailscaleIPs":["100.64.0.1"]}}\n'"#,
            whenInherited: #"printf '{"Self":{"HostName":"stdin-inherited","TailscaleIPs":["100.64.0.2"]}}\n'"#
        )

        let result = try await withNonNullStdin {
            await TailscaleProviderResolver(tailscaleBinary: probe).resolve()
        }

        #expect(result.tailscaleAvailable, "the probe did not parse: \(result.detail ?? "no detail")")
        #expect(
            result.hostToIP["stdin-null"] != nil,
            "the child inherited the parent's stdin: \(result.hostToIP)"
        )
    }

    // MARK: - TP-STDIN-03: the seam really yields /dev/null (capture-exit-status)

    @Test("TP-STDIN-03: CaddyTrustChecker's child sees /dev/null, not the parent's stdin")
    func testCaddyTrustCheckerRedirectsStdin() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let probe = try makeProbe(in: root, whenNull: "exit 0", whenInherited: "exit 1")

        let installed = try await withNonNullStdin {
            try await CaddyTrustChecker(securityBinary: probe).isCAInstalled()
        }

        #expect(installed, "the child inherited the parent's stdin")
    }

    // MARK: - TP-STDIN-04: the detached spawn path (BridgeOpener's ssh tunnel)

    @Test("TP-STDIN-04: DetachedProcess, the tunnel launcher, gives the child /dev/null")
    func testDetachedProcessRedirectsStdin() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let verdictPath = root.appendingPathComponent("verdict").path
        let probe = try makeProbe(
            in: root,
            whenNull: "printf 'null' > '\(verdictPath)'",
            whenInherited: "printf 'inherited' > '\(verdictPath)'"
        )

        let child = try await withNonNullStdin {
            try DetachedProcess([probe], output: .discard)
        }
        _ = await child.exitCode()

        let raw = try #require(
            try? String(contentsOfFile: verdictPath, encoding: .utf8),
            "the probe never reported a verdict"
        )
        let verdict = try #require(StdinVerdict(rawValue: raw))
        #expect(verdict == .null, "the tunnel's child inherited the parent's stdin")
    }
}
