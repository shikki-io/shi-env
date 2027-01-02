import Foundation
import ShikkiPluginAPI
import Testing

@testable import ShiEnv

@Suite("the mirror source comes from configuration, not from a compiled-in org")
struct MirrorOrgFromConfigTests {
    private let shikkiRoot = FileManager.default.temporaryDirectory
        .appending(path: "shikki-root-fixture")

    @Test("an injected workspace and project are the ones used")
    func injectedOrgIsUsed() throws {
        let options = EnvMirrorCommand.Options(workspace: "acme", project: "widgets")
        let resolved = try EnvMirrorCommand.resolveSourceRoot(options: options, shikkiRoot: shikkiRoot)

        let path = try #require(resolved).path
        #expect(path.hasSuffix("workspaces/acme/projects/widgets"))
    }

    /// The regression this file exists for: the default used to be one operator's
    /// own org, so a different org silently mirrored the wrong checkout. Two
    /// distinct configs must not resolve to the same place.
    @Test("a different org resolves somewhere else")
    func differentOrgResolvesDifferently() throws {
        let first = try EnvMirrorCommand.resolveSourceRoot(
            options: .init(workspace: "acme", project: "widgets"), shikkiRoot: shikkiRoot)
        let second = try EnvMirrorCommand.resolveSourceRoot(
            options: .init(workspace: "globex", project: "widgets"), shikkiRoot: shikkiRoot)

        #expect(try #require(first) != #require(second))
    }

    @Test("an explicit source root wins over workspace and project")
    func explicitSourceRootWins() throws {
        let explicit = FileManager.default.temporaryDirectory.appending(path: "somewhere-else")
        let resolved = try EnvMirrorCommand.resolveSourceRoot(
            options: .init(sourceRoot: explicit, workspace: "acme", project: "widgets"),
            shikkiRoot: shikkiRoot)

        #expect(resolved == explicit)
    }

    @Test("no configuration resolves to nothing, rather than to a guess")
    func noConfigurationRefuses() throws {
        #expect(try EnvMirrorCommand.resolveSourceRoot(options: .init(), shikkiRoot: shikkiRoot) == nil)
    }

    @Test("the prod migration counter refuses until it is configured")
    func prodCounterRefusesByDefault() async {
        await #expect(throws: RuntimeDriftDetector.DriftError.prodMirrorNotConfigured) {
            _ = try await RuntimeDriftDetector.unconfiguredProdMigrations("pocketbase")
        }
    }
}
