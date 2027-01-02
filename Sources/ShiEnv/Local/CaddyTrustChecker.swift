import CoreKit
import Foundation
import ShellKit

// MARK: - CaddyTrustChecker
//
// Checks whether Caddy Local Authority root CA is installed in the system trust store.
// On macOS: `security find-certificate -c "Caddy Local Authority" /Library/Keychains/System.keychain`.
// First-run: prompts operator for one-time `sudo caddy trust` (BR-SELP-15, §3.8).
//

public struct CaddyTrustChecker: Sendable {

    public enum TrustCheckError: Error, LocalizedError {
        case declinedByOperator
        case sudoCaddyTrustFailed(String)

        public var errorDescription: String? {
            switch self {
            case .declinedByOperator:
                return "Operator declined Caddy trust setup. Local HTTPS unavailable."
            case .sudoCaddyTrustFailed(let detail):
                return "sudo caddy trust failed: \(detail)"
            }
        }
    }

    /// Wall-clock budget for one trust-store command.
    public static let commandTimeout: TimeInterval = 30

    private let securityBinary: String
    private let caddyBinary: String
    private let keychainPath: String
    private let shell: any ShellExecutorProtocol

    /// - Parameter shell: the subprocess seam. Defaults to
    ///   ``ShellKit/TimedShellExecutor``; inject a double in tests.
    public init(
        securityBinary: String? = nil,
        caddyBinary: String? = nil,
        keychainPath: String? = nil,
        shell: any ShellExecutorProtocol = TimedShellExecutor()
    ) {
        self.securityBinary = securityBinary ?? HostBinaryDirectory.path(.security)
        self.caddyBinary = caddyBinary ?? HostBinaryDirectory.path(.caddy)
        self.keychainPath = keychainPath ?? SystemKeychain.path
        self.shell = shell
    }

    /// Returns true if "Caddy Local Authority" is in the system keychain.
    public func isCAInstalled() async throws -> Bool {
        let result = await run(
            binary: securityBinary,
            args: ["find-certificate", "-c", "Caddy Local Authority", keychainPath]
        )
        return result.exitCode == 0
    }

    /// Emit the one-time trust prompt string (caller handles I/O for testability).
    public func trustPrompt() -> String {
        "Caddy Local Authority is not trusted. Run:\n  sudo caddy trust\nthen re-run shi env up local."
    }

    // MARK: Private

    private struct ShellResult {
        let exitCode: Int32
        let output: String
        let error: String
    }

    private func run(binary: String, args: [String]) async -> ShellResult {
        do {
            let result = try await shell.run(
                [binary] + args,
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

/// The machine-wide keychain the trust check reads.
enum SystemKeychain {
    static var path: String {
        URL(fileURLWithPath: PathVocabulary.filesystemRoot, isDirectory: true)
            .appending(path: "Library", directoryHint: .isDirectory)
            .appending(path: "Keychains", directoryHint: .isDirectory)
            .appending(path: "System.keychain", directoryHint: .notDirectory)
            .path
    }
}
