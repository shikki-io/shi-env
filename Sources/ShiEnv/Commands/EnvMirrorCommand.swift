import CoreKit
import Foundation
import ShikkiPluginAPI

// MARK: - EnvMirrorCommand
//
// Handles: shi env mirror sync [--dry-run] [--source-root <path>] [--dest-root <path>]
//
// Wraps MirrorSync.sync() for CLI invocation.
// One-way prod→local only (BR-SELP-04).
// Atomic per-file (BR-SELP-09).
//

public struct EnvMirrorCommand: Sendable {

    public struct Options: Sendable {
        public var dryRun: Bool
        /// The prod project root. When nil it is composed from ``workspace`` and
        /// ``project``, which name the operator's own workspace and so are
        /// configuration, never a default compiled into this command.
        public var sourceRoot: URL?

        /// The workspace holding the prod project, as `EnvAddressing.workspace`
        /// names it. Required unless ``sourceRoot`` is given outright.
        public var workspace: String?

        /// The prod project, as `EnvAddressing.project` names it.
        public var project: String?
        /// Override for local PB instance directory (default: ~/.shikki/run/local)
        public var destinationRoot: URL?
        public var jsonOutput: Bool

        public init(
            dryRun: Bool = false,
            sourceRoot: URL? = nil,
            workspace: String? = nil,
            project: String? = nil,
            destinationRoot: URL? = nil,
            jsonOutput: Bool = false
        ) {
            self.dryRun = dryRun
            self.workspace = workspace
            self.project = project
            self.sourceRoot = sourceRoot
            self.destinationRoot = destinationRoot
            self.jsonOutput = jsonOutput
        }
    }

    private let shikkiRoot: URL
    private let syncer: MirrorSync

    public init(
        shikkiRoot: URL = ShikkiPathLayer.defaultRoot(userHome: URL(filePath: NSHomeDirectory())),
        syncer: MirrorSync = MirrorSync()
    ) {
        self.shikkiRoot = shikkiRoot
        self.syncer = syncer
    }

    @discardableResult
    public func run(
        subVerb: String,
        options: Options,
        outputStream: inout some TextOutputStream
    ) async throws -> Int32 {
        guard subVerb == "sync" else {
            fputs("Usage: shi env mirror sync [--dry-run]\n", stderr)
            return 1
        }

        guard let sourceRoot = try Self.resolveSourceRoot(options: options, shikkiRoot: shikkiRoot) else {
            fputs("""
                shi env mirror sync needs the prod project to mirror FROM.
                Pass --source-root, or --workspace and --project, or set them in the
                environment manifest. There is deliberately no default: the previous one
                named a single operator's own workspace.

                """, stderr)
            return 1
        }
        let destRoot = options.destinationRoot
            ?? shikkiRoot.appending(path: "run")
                .appending(path: "local")

        let syncOpts = MirrorSync.Options(
            dryRun: options.dryRun,
            sourceRoot: sourceRoot,
            destinationRoot: destRoot
        )

        let results = try syncer.sync(options: syncOpts)

        if options.jsonOutput {
            let obj = results.map { r -> [String: String] in
                var d = ["path": r.path, "action": r.action.rawValue, "success": r.success ? "true" : "false"]
                if let detail = r.detail { d["detail"] = detail }
                return d
            }
            if let data = try? JSONCodec(flavour: .pretty).encode(obj),
               let str = String(data: data, encoding: .utf8) {
                outputStream.write(str + "\n")
            }
        } else {
            let prefix = options.dryRun ? "[dry-run] " : ""
            if results.isEmpty {
                outputStream.write("\(prefix)Nothing to sync (source paths absent or empty).\n")
            } else {
                for r in results {
                    let icon = r.success ? "✓" : "✗"
                    outputStream.write("\(icon) \(prefix)\(r.action.rawValue): \(r.path)\n")
                }
                let copied = results.filter { $0.action == .copied }.count
                let skipped = results.filter { $0.action == .skipped }.count
                outputStream.write("\nSync complete: \(copied) copied, \(skipped) skipped.\n")
            }
        }

        return 0
    }

    /// `sourceRoot` outright, else composed from the configured workspace and
    /// project. Nil when neither is available, which is a usage error and not a
    /// cue to guess.
    static func resolveSourceRoot(options: Options, shikkiRoot: URL) throws -> URL? {
        if let explicit = options.sourceRoot { return explicit }
        guard let workspace = options.workspace, let project = options.project,
              !workspace.isEmpty, !project.isEmpty
        else { return nil }
        return shikkiRoot
            .appending(path: ShikkiTree.workspaces.rawValue)
            .appending(path: workspace)
            .appending(path: ShikkiTree.projects.rawValue)
            .appending(path: project)
    }
}
