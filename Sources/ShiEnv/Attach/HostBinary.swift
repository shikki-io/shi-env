import CoreKit
import Foundation

/// A binary shi-env resolves on the host by name.
enum HostBinary: String, Sendable, CaseIterable {
    case kotoba
    case which
    case ssh
    case lsof
    case open
    case tailscale
    case security
    case caddy
    case shi
    /// `true(1)`. Spelled out because `true` is a keyword.
    case alwaysTrue = "true"
}

/// A directory a host binary may be installed in.
///
/// Each case composes its URL from path components, so no case spells a path.
enum HostBinaryDirectory: Sendable, CaseIterable {
    /// `.local/bin` under the current user's home.
    case userLocalBin
    case usrLocalBin
    case homebrewBin
    case usrBin
    case usrSbin

    /// The first directory in declaration order holding `binary` as an
    /// executable file, or nil when no case does.
    ///
    /// - Parameter binary: the binary to look for.
    /// - Returns: the full URL of the executable, not of its directory.
    static func locate(_ binary: HostBinary) -> URL? {
        allCases
            .lazy
            .map { $0.url.appending(path: binary.rawValue, directoryHint: .notDirectory) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// The absolute path when the binary is found, else its bare name.
    ///
    /// A bare name is not a fallback to nothing: ShellKit routes a non-absolute
    /// `args[0]` through PATH, so an install this table does not enumerate still
    /// works. What it removes is the spelled `/usr/bin/...` at the call site.
    static func path(_ binary: HostBinary) -> String {
        locate(binary)?.path ?? binary.rawValue
    }

    var url: URL {
        switch self {
        case .userLocalBin:
            Self.userHome
                .appending(path: Self.dotLocal, directoryHint: .isDirectory)
                .appending(path: Self.bin, directoryHint: .isDirectory)
        case .usrLocalBin:
            Self.filesystemRoot
                .appending(path: Self.usr, directoryHint: .isDirectory)
                .appending(path: Self.local, directoryHint: .isDirectory)
                .appending(path: Self.bin, directoryHint: .isDirectory)
        case .homebrewBin:
            Self.filesystemRoot
                .appending(path: Self.opt, directoryHint: .isDirectory)
                .appending(path: Self.homebrew, directoryHint: .isDirectory)
                .appending(path: Self.bin, directoryHint: .isDirectory)
        case .usrBin:
            Self.filesystemRoot
                .appending(path: Self.usr, directoryHint: .isDirectory)
                .appending(path: Self.bin, directoryHint: .isDirectory)
        case .usrSbin:
            Self.filesystemRoot
                .appending(path: Self.usr, directoryHint: .isDirectory)
                .appending(path: Self.sbin, directoryHint: .isDirectory)
        }
    }

    // MARK: - Components

    private static let dotLocal = ".local"
    private static let bin = "bin"
    private static let sbin = "sbin"
    private static let usr = "usr"
    private static let local = "local"
    private static let opt = "opt"
    private static let homebrew = "homebrew"

    private static var filesystemRoot: URL {
        URL(fileURLWithPath: PathVocabulary.filesystemRoot, isDirectory: true)
    }

    private static var userHome: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }
}
