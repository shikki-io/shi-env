import Testing
import Foundation
@testable import ShiEnv

/// Asserts that every non-interactive launcher hands its child `/dev/null` on
/// fd 0 rather than the parent's own stdin.
///
/// Each test replaces this process's fd 0 with a readable regular file for the
/// duration of the launch, so a launcher that leaks the parent's descriptor is
/// observable; a runner whose own stdin is already `/dev/null` cannot mask the
/// defect. fd 0 is process-global, so the suite is serialized.
@Suite("Subprocess stdin — non-interactive launchers give the child /dev/null", .serialized)
struct SubprocessStdinNullDeviceTests {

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

    /// Reads the verdict a detached probe writes to `path`, waiting up to
    /// `timeout` for it to appear.
    ///
    /// `TimedSubprocess.spawn` returns as soon as the child is launched and
    /// never waits for it, so the file is the only completion signal.
    /// Returns nil if the probe reported nothing in time.
    private func awaitVerdict(at path: String, timeout: TimeInterval) async -> StdinVerdict? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let text = try? String(contentsOfFile: path, encoding: .utf8), !text.isEmpty {
                return StdinVerdict(rawValue: text)
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return nil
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

    // MARK: - TP-STDIN-01: the spawn path (BridgeOpener's ssh tunnel)

    @Test("TP-STDIN-01: TimedSubprocess.spawn gives the child /dev/null, not the parent's stdin")
    func testTimedSubprocessSpawnRedirectsStdin() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let verdictPath = root.appendingPathComponent("verdict").path
        let probe = try makeProbe(
            in: root,
            whenNull: "printf 'null' > '\(verdictPath)'",
            whenInherited: "printf 'inherited' > '\(verdictPath)'"
        )

        try await withNonNullStdin {
            _ = try await TimedSubprocess.shared.spawn([probe])
        }

        let verdict = try #require(
            await awaitVerdict(at: verdictPath, timeout: 10),
            "the probe never reported a verdict"
        )
        #expect(verdict == .null, "TimedSubprocess.spawn leaked the parent's stdin to the child")
    }

    // MARK: - TP-STDIN-02: a capture path that returns stdout

    @Test("TP-STDIN-02: TailscaleProviderResolver gives the child /dev/null, not the parent's stdin")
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
            "TailscaleProviderResolver leaked the parent's stdin to the child: \(result.hostToIP)"
        )
    }

    // MARK: - TP-STDIN-03: a capture path that returns an exit status

    @Test("TP-STDIN-03: CaddyTrustChecker gives the child /dev/null, not the parent's stdin")
    func testCaddyTrustCheckerRedirectsStdin() async throws {
        let root = makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let probe = try makeProbe(in: root, whenNull: "exit 0", whenInherited: "exit 1")

        let installed = try await withNonNullStdin {
            try await CaddyTrustChecker(securityBinary: probe).isCAInstalled()
        }

        #expect(installed, "CaddyTrustChecker leaked the parent's stdin to the child")
    }
}
