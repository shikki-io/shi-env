import Testing
import Foundation
@testable import ShiEnv

/// Shrink-only ratchet: `Sources/` constructs no `Process()` except at the
/// sites named below.
///
/// ShellKit is the fleet's one subprocess seam — `TimedShellExecutor` to run
/// and capture, `DetachedProcess` to spawn and leave, `InteractiveProcess` to
/// speak a line protocol. A bare `Process()` loses the timeout, the
/// SIGTERM/SIGKILL escalation, the pipe-deadlock fixes and the `/dev/null`
/// stdin that come with them, so a new one may not appear unnoticed.
///
/// To remove an allowance, migrate the site and delete its entry. To ADD one,
/// a reviewer has to agree the shape genuinely has no wrapper — which is the
/// point: the list is the ShellKit gap, written down.
@Suite("Process() construction ratchet — ShellKit is the only subprocess seam")
struct ProcessConstructionRatchetTests {

    /// A site permitted to construct `Process()` directly, and why.
    private struct Allowance {
        let path: String
        let reason: String
    }

    /// The only `Process()` constructions `Sources/` may contain.
    ///
    /// All three are TTY pass-throughs: the child must inherit the operator's
    /// real terminal. ShellKit v0.8.0 has no primitive for that shape —
    /// `TimedShellExecutor` and `DetachedProcess` give the child `/dev/null`,
    /// and `InteractiveProcess` puts pipes on all three streams, which stops
    /// `ssh -t` allocating a remote pty and leaves an interactive shell with
    /// no echo, no job control and no window size. Tracked as the ShellKit gap
    /// on shi-env PR #11.
    private static let allowances: [Allowance] = [
        Allowance(
            path: "Sources/ShiEnv/Attach/AttachOrchestrator.swift",
            reason: "ssh -t session the operator types into; needs the real TTY"
        ),
        Allowance(
            path: "Sources/ShiEnv/Commands/EnvShellCommand.swift",
            reason: "ssh -t and /bin/sh -l foreground shells; stdio IS the terminal"
        ),
    ]

    /// Every `Process()` construction found under `Sources/`, as `path:line`.
    ///
    /// Matches construction only. A `Process()` inside a `//` or `///` comment
    /// is prose — several BR notes name the type — and does not launch
    /// anything, so counting it would make the ratchet unshrinkable.
    private func constructionSites(under sources: URL) throws -> [(path: String, line: Int)] {
        let fm = FileManager.default
        var found: [(path: String, line: Int)] = []

        guard let walker = fm.enumerator(at: sources, includingPropertiesForKeys: nil) else {
            return found
        }
        for case let url as URL in walker where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for (offset, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.hasPrefix("//") else { continue }
                guard line.contains("Process()") else { continue }
                found.append((path: Self.repoRelative(url), line: offset + 1))
            }
        }
        return found.sorted { ($0.path, $0.line) < ($1.path, $1.line) }
    }

    /// `Sources/...` rather than an absolute path, so a failure message reads
    /// the same on every machine.
    private static func repoRelative(_ url: URL) -> String {
        let parts = url.pathComponents
        guard let idx = parts.lastIndex(of: "Sources") else { return url.lastPathComponent }
        return parts[idx...].joined(separator: "/")
    }

    /// The repository root, walked up from this file rather than guessed from
    /// the working directory, which the test runner does not control.
    private static func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // ShiEnvTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
    }

    // MARK: - TP-RATCHET-01

    @Test("TP-RATCHET-01: no Process() in Sources/ outside the named allowance list")
    func testNoUnallowedProcessConstruction() throws {
        let root = Self.repoRoot()
        let sources = root.appendingPathComponent("Sources")
        try #require(
            FileManager.default.fileExists(atPath: sources.path),
            "Sources/ not found at \(sources.path) — the ratchet cannot scan nothing"
        )

        let sites = try constructionSites(under: sources)
        try #require(
            !sites.isEmpty,
            "found zero Process() sites, including the allowed ones — the scanner is broken, not the code"
        )

        let allowed = Set(Self.allowances.map(\.path))
        let violations = sites.filter { !allowed.contains($0.path) }

        #expect(
            violations.isEmpty,
            """
            bare Process() construction outside the allowance list:
            \(violations.map { "  \($0.path):\($0.line)" }.joined(separator: "\n"))

            Use the ShellKit wrapper for the shape:
              run and capture        -> TimedShellExecutor (inject any ShellExecutorProtocol)
              spawn and leave        -> DetachedProcess
              line protocol over IO  -> InteractiveProcess
              stream while running   -> TimedShellExecutor.runStreaming
            If the shape genuinely has no wrapper, add it to `allowances` with a
            reason and say so in review.
            """
        )
    }

    @Test("TP-RATCHET-02: every allowance still names a file that constructs Process()")
    func testAllowancesAreNotStale() throws {
        let sites = try constructionSites(under: Self.repoRoot().appendingPathComponent("Sources"))
        let withSites = Set(sites.map(\.path))

        for allowance in Self.allowances {
            #expect(
                withSites.contains(allowance.path),
                """
                stale allowance: \(allowance.path) no longer constructs Process().
                Reason on record: \(allowance.reason)
                Delete the entry — the list is shrink-only and a dead entry lets
                a future Process() back into that file unnoticed.
                """
            )
        }
    }
}
