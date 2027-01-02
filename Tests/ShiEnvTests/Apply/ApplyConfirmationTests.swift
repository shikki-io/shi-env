import XCTest
@testable import ShiEnv

// TP-SERA-06: --apply with --yes skips interactive prompt
// TP-SERA-08: --all flag without --i-know-what-im-doing is refused

final class ApplyConfirmationTests: XCTestCase {

    private func makeOrchestrator(shikkiRoot: URL) -> ConvergeOrchestrator {
        ConvergeOrchestrator(
            shikkiRoot: shikkiRoot,
            secretsResolver: MockSecretsResolver(),
            recordPersistor: MockConvergeRecordPersistor(),
            natsEmitter: MockNATSEmitter()
        )
    }

    private func makeManifest() -> EnvironmentManifest {
        EnvironmentManifest(
            addressing: EnvAddressing(workspace: "obyw-one", project: "obyw-one", environment: "prod"),
            provider: ProviderBlock(
                kind: .ovhVps,
                host: "192.0.2.1",
                ssh: ProviderSSH(user: "jeo", key_ref: "shi-secret://obyw/deploy-key")
            )
        )
    }

    func test_applyWithYes_doesNotThrowConfirmationError() async throws {
        let shikkiRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "shienv-confirm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: shikkiRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: shikkiRoot) }

        let orchestrator = makeOrchestrator(shikkiRoot: shikkiRoot)
        let manifest = makeManifest()

        let history = ApplyHistory(shikkiRoot: shikkiRoot)
        try await history.recordDryRun(host: "192.0.2.1")

        var output = ""
        let opts = ApplyOptions(
            dryRun: false,
            apply: true,
            yes: true,
            targetHost: "192.0.2.1"
        )

        do {
            _ = try await orchestrator.run(
                manifest: manifest,
                host: "192.0.2.1",
                options: opts,
                output: &output
            )
        } catch let err as ApplyError {
            if case .applyRequiresConfirmation = err {
                XCTFail("--yes flag should bypass confirmation requirement")
            }
        } catch {}
    }

    func test_applyWithoutYes_throwsConfirmationError() async throws {
        let shikkiRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "shienv-noyes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: shikkiRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: shikkiRoot) }

        let orchestrator = makeOrchestrator(shikkiRoot: shikkiRoot)
        let manifest = makeManifest()

        var output = ""
        let opts = ApplyOptions(
            dryRun: false,
            apply: true,
            yes: false,
            targetHost: "192.0.2.1"
        )

        do {
            _ = try await orchestrator.run(
                manifest: manifest,
                host: "192.0.2.1",
                options: opts,
                output: &output
            )
            XCTFail("Expected applyRequiresConfirmation error")
        } catch let err as ApplyError {
            if case .applyRequiresConfirmation = err {
            } else {
                XCTFail("Wrong error: \(err)")
            }
        }
    }

    func test_allFlagWithoutConfirmation_throws() async throws {
        let shikkiRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "shienv-all-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: shikkiRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: shikkiRoot) }

        let orchestrator = makeOrchestrator(shikkiRoot: shikkiRoot)
        let manifest = makeManifest()

        var output = ""
        let opts = ApplyOptions(
            dryRun: true,
            apply: false,
            yes: false,
            all: true,
            iKnowWhatImDoing: false
        )

        do {
            _ = try await orchestrator.run(
                manifest: manifest,
                host: "192.0.2.1",
                options: opts,
                output: &output
            )
            XCTFail("Expected allFlagRequiresConfirmation error")
        } catch let err as ApplyError {
            if case .allFlagRequiresConfirmation = err {
            } else {
                XCTFail("Wrong error: \(err)")
            }
        }
    }

    func test_allFlagWithConfirmation_passesGate() async throws {
        let shikkiRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "shienv-all-ok-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: shikkiRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: shikkiRoot) }

        let orchestrator = makeOrchestrator(shikkiRoot: shikkiRoot)
        let manifest = makeManifest()

        var output = ""
        let opts = ApplyOptions(
            dryRun: true,
            apply: false,
            all: true,
            iKnowWhatImDoing: true
        )

        do {
            _ = try await orchestrator.run(
                manifest: manifest,
                host: "192.0.2.1",
                options: opts,
                output: &output
            )
        } catch let err as ApplyError {
            if case .allFlagRequiresConfirmation = err {
                XCTFail("--i-know-what-im-doing should clear the --all gate")
            }
        } catch {}
    }
}
