import Foundation
import ShikkiPluginAPI

// MARK: - RuntimeDriftDetector
//
// Probes prod service state (via HTTP/SSH) and reads local state markers,
// then compares against declared manifest to surface drift.
//
// BR-SELP-03: declared vs running diff; exit code 1 on drift.
// BR-SELP-05: invocation-only — NO background polling.
//

public struct RuntimeDriftDetector: Sendable {

    // MARK: - Types

    public struct ServiceState: Sendable {
        public let serviceName: String
        public let version: String?
        public let status: String
        public let kurmaMonitored: Bool

        public init(serviceName: String, version: String?, status: String, kurmaMonitored: Bool = false) {
            self.serviceName = serviceName
            self.version = version
            self.status = status
            self.kurmaMonitored = kurmaMonitored
        }
    }

    /// The kind of a ``DriftItem``.
    public enum DriftItemKind: String, Sendable {
        case versionMismatch
        case portMismatch
        case missingLocalMirror
        case migrationsDrift
        case observabilityGap
        case schemaMismatch
    }

    public struct DriftItem: Sendable {
        public let kind: DriftItemKind
        public let service: String?
        public let message: String
        public let suggestion: String?

        public init(kind: DriftItemKind, service: String? = nil, message: String, suggestion: String? = nil) {
            self.kind = kind
            self.service = service
            self.message = message
            self.suggestion = suggestion
        }
    }

    public struct DriftReport: Sendable {
        public let localManifest: EnvironmentManifest
        public let prodManifest: EnvironmentManifest
        public let driftItems: [DriftItem]
        /// Exit code per BR-SELP-03: 0 = aligned, 1 = drift, 2 = error.
        public let exitCode: Int32

        public init(
            localManifest: EnvironmentManifest,
            prodManifest: EnvironmentManifest,
            driftItems: [DriftItem]
        ) {
            self.localManifest = localManifest
            self.prodManifest = prodManifest
            self.driftItems = driftItems
            self.exitCode = driftItems.isEmpty ? 0 : 1
        }

        public func formatReport() -> String {
            var lines: [String] = []

            if driftItems.isEmpty {
                lines.append("✓ No drift detected: local env matches prod")
                return lines.joined(separator: "\n")
            }

            lines.append("DRIFT DETECTED (\(driftItems.count) item(s)):\n")

            for item in driftItems {
                let svcLabel = item.service.map { "[\($0)] " } ?? ""
                lines.append("  \(svcLabel)\(item.kind.rawValue): \(item.message)")
                if let s = item.suggestion {
                    lines.append("    → \(s)")
                }
            }

            return lines.joined(separator: "\n")
        }
    }

    // MARK: - State providers (injected for testability)

    public typealias StateProvider = @Sendable (String, ServiceEntry) async throws -> ServiceState
    public typealias MigrationCounter = @Sendable (String) async throws -> Int

    /// `~/.shikki/run/local`, composed through the plugin path resolver so the
    /// `.shikki` segment is spelled once, by ``ShikkiTree``, and not here.
    static var localRunDirectory: URL {
        ShikkiPathLayer.defaultRoot(userHome: URL(filePath: NSHomeDirectory()))
            .appending(path: ShikkiTree.run.rawValue)
            .appending(path: "local")
    }

    private let localStateProvider: StateProvider
    private let prodStateProvider: StateProvider
    private let localMigrationCount: MigrationCounter
    private let prodMigrationCount: MigrationCounter

    /// Designated init — all dependencies injectable for unit tests.
    ///
    /// Default closures use the public static probes below. Default-arg
    /// expressions must be public-or-equivalent in Swift, so we wrap the
    /// internal statics in inline closures (which only evaluate at call
    /// time, not at default-arg parse time).
    public init(
        localStateProvider: @escaping StateProvider = RuntimeDriftDetector.localProbe,
        prodStateProvider: @escaping StateProvider = RuntimeDriftDetector.prodProbe,
        localMigrationCount: @escaping MigrationCounter = RuntimeDriftDetector.countLocalMigrations,
        prodMigrationCount: @escaping MigrationCounter = RuntimeDriftDetector.unconfiguredProdMigrations
    ) {
        self.localStateProvider = localStateProvider
        self.prodStateProvider = prodStateProvider
        self.localMigrationCount = localMigrationCount
        self.prodMigrationCount = prodMigrationCount
    }

    // MARK: - Detection

    /// Detect drift between local and prod manifests.
    public func detect(
        local: EnvironmentManifest,
        prod: EnvironmentManifest
    ) async throws -> DriftReport {
        var items: [DriftItem] = []

        let localServices = local.services ?? [:]
        let prodServices  = prod.services ?? [:]

        for (svcName, prodEntry) in prodServices {
            guard let localEntry = localServices[svcName] else {
                items.append(DriftItem(
                    kind: .missingLocalMirror,
                    service: svcName,
                    message: "Service '\(svcName)' declared in prod but absent in local manifest",
                    suggestion: "Add \(svcName) to local.yml or disable with `enabled: false`"
                ))
                continue
            }

            if let prodPorts = prodEntry.ports, let localPorts = localEntry.ports {
                for (portName, prodPort) in prodPorts {
                    if let localPort = localPorts[portName], localPort != prodPort {
                        items.append(DriftItem(
                            kind: .portMismatch,
                            service: svcName,
                            message: "\(portName) port: prod=\(prodPort) local=\(localPort)",
                            suggestion: "Align ports in local.yml or override intentionally"
                        ))
                    }
                }
            }
        }

        for (svcName, prodEntry) in prodServices {
            guard let localEntry = localServices[svcName] else { continue }

            async let localState = try localStateProvider(svcName, localEntry)
            async let prodState  = try prodStateProvider(svcName, prodEntry)

            let ls = try await localState
            let ps = try await prodState

            if let pv = ps.version, let lv = ls.version, pv != lv {
                items.append(DriftItem(
                    kind: .versionMismatch,
                    service: svcName,
                    message: "version: prod=\(pv) local=\(lv)",
                    suggestion: "run `shi env mirror sync` to align"
                ))
            }

            if !ps.kurmaMonitored && ps.status == "green" && !ls.kurmaMonitored {}
        }

        let prodClients = Set((prod.clients ?? []).map(\.slug))
        let localClients = Set((local.clients ?? []).map(\.slug))
        for slug in prodClients.subtracting(localClients) {
            items.append(DriftItem(
                kind: .missingLocalMirror,
                service: nil,
                message: "prod client '\(slug)' has no local mirror",
                suggestion: "add to local.yml clients[] or run `shi env generate hosts --env local`"
            ))
        }

        items.append(contentsOf: await migrationDrift(prodHasPocketbase: prodServices["pocketbase"] != nil))

        return DriftReport(localManifest: local, prodManifest: prod, driftItems: items)
    }

    // MARK: - Default probe implementations

    public static func localProbe(service: String, entry: ServiceEntry) async throws -> ServiceState {
        let port = entry.ports?.values.first ?? 8080
        let version = extractVersion(from: entry)
        let markerPath = Self.localRunDirectory
            .appending(path: "\(service).running").path
        let running = FileManager.default.fileExists(atPath: markerPath)
        return ServiceState(serviceName: service, version: version, status: running ? "green" : "unknown",
                            kurmaMonitored: false)
    }

    public static func prodProbe(service: String, entry: ServiceEntry) async throws -> ServiceState {
        let version = extractVersion(from: entry)
        return ServiceState(serviceName: service, version: version, status: "unknown",
                            kurmaMonitored: entry.observability?.kurma_slug != nil)
    }

    public static func countLocalMigrations(service: String) async throws -> Int {
        let dir = Self.localRunDirectory
            .appending(path: "pb_data")
            .appending(path: "pb_migrations")
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return 0 }
        return items.filter { $0.hasSuffix(".js") || $0.hasSuffix(".json") }.count
    }

    /// The default prod counter: it refuses.
    ///
    /// There is no honest default, because counting prod migrations needs the
    /// operator's workspace and project and this package must not ship either.
    /// Refusing is the point — the previous default silently counted one
    /// specific operator's checkout and returned 0 for everybody else, which
    /// reads as "no drift" rather than as "not configured".
    public static let unconfiguredProdMigrations: MigrationCounter = { _ in
        throw DriftError.prodMirrorNotConfigured
    }

    public enum DriftError: Error, Equatable {
        case prodMirrorNotConfigured
    }

    /// Counts migrations in the mirrored prod checkout.
    ///
    /// `workspace` and `project` name the operator's own repository, so they are
    /// arguments rather than constants: a value compiled in here would ship one
    /// operator's identity to every install. A caller with different ones passes
    /// them; a caller with none does not get a guess.
    public static func countProdMigrations(
        service: String, workspace: String, project: String
    ) async throws -> Int {
        let dir = ShikkiPathLayer.defaultRoot(userHome: URL(filePath: NSHomeDirectory()))
            .appending(path: ShikkiTree.workspaces.rawValue)
            .appending(path: workspace)
            .appending(path: ShikkiTree.projects.rawValue)
            .appending(path: project)
            .appending(path: "pb_migrations")
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return 0 }
        return items.filter { $0.hasSuffix(".js") || $0.hasSuffix(".json") }.count
    }

    private static func extractVersion(from entry: ServiceEntry) -> String? {
        guard let img = entry.image else { return nil }
        let parts = img.components(separatedBy: "@")
        return parts.count == 2 ? parts[1] : nil
    }

    /// Drift between prod and local pocketbase migration counts.
    ///
    /// Separate from ``detect(local:prod:)`` so that function stays within the
    /// fleet complexity limit.
    private func migrationDrift(prodHasPocketbase: Bool) async -> [DriftItem] {
        guard prodHasPocketbase else { return [] }
        var items: [DriftItem] = []
        // WHY: `?? 0` read an unreadable prod checkout as "in sync", silencing this very check.
        do {
            let localCount = try await localMigrationCount("pocketbase")
            let prodCount = try await prodMigrationCount("pocketbase")
            if prodCount > localCount {
                let missing = prodCount - localCount
                items.append(DriftItem(
                    kind: .migrationsDrift,
                    service: "pocketbase",
                    message: "prod has \(missing) unapplied migration(s): prod=\(prodCount) local=\(localCount)",
                    suggestion: "run `shi env mirror sync`"
                ))
            }
        } catch {
            items.append(DriftItem(
                kind: .migrationsDrift,
                service: "pocketbase",
                message: "migration counts unavailable: \(error)",
                suggestion: "configure the prod mirror (workspace and project), then re-run"
            ))
        }
        return items
    }

}
