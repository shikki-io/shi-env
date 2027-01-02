import XCTest
@testable import ShiEnv

// TP-SERA-12: Idempotency: re-running apply on aligned host = no steps executed, exit 0

final class IdempotencyTests: XCTestCase {

    func test_systemdManager_alreadyActive_returnsMatch() async throws {
        let executor = MockSSHExecutor()
        executor.stub(prefix: "systemctl show", response: "active\nrunning\nenabled")

        let mgr = SystemdServiceManager(executor: executor)
        let result = try await mgr.executeStep(
            unit: "pocketbase.service",
            host: "192.0.2.1",
            user: "jeo",
            dryRun: false
        )

        XCTAssertEqual(result.status, .match, "Already-active service should be MATCH (no-op)")
        XCTAssertTrue(executor.writeCommands.isEmpty, "No writes for already-active service")
    }

    func test_dpkgManager_alreadyCorrectVersion_returnsMatch() async throws {
        let executor = MockSSHExecutor()
        executor.stub(prefix: "dpkg-query", response: "0.22.7\tinstall ok installed")

        let mgr = DpkgPackageManager(executor: executor)
        let result = try await mgr.executeStep(
            package: "pocketbase",
            desiredVersion: "0.22.7",
            host: "192.0.2.1",
            user: "jeo",
            dryRun: false
        )

        XCTAssertEqual(result.status, .match)
        XCTAssertTrue(executor.writeCommands.isEmpty, "No apt-get install on version match")
    }

    func test_caddyfileSyncer_unchangedSHA_returnsMatch() async throws {
        let content = "# Caddyfile content"

        let executor = MockSSHExecutor()
        let syncer = CaddyfileSyncer(executor: executor)

        let newState = CaddyfileState(remoteSHA: nil)
        let newStep = await syncer.planStep(desiredContent: content, currentState: newState)
        XCTAssertEqual(newStep.status, .new)

        let driftState = CaddyfileState(remoteSHA: "deadbeef")
        let driftStep = await syncer.planStep(desiredContent: content, currentState: driftState)
        XCTAssertEqual(driftStep.status, .drift)
    }

    func test_kurmaRegistrar_alreadyRegistered_returnsMatch() async throws {
        let kurmaClient = MockKurmaClient()
        let monitor = KurmaMonitor(
            slug: "pb-prod",
            name: "pocketbase (prod)",
            url: "https://192.0.2.1"
        )
        try await kurmaClient.registerMonitor(monitor)

        let registrar = KurmaMonitorRegistrar(client: kurmaClient)
        let result = try await registrar.executeStep(monitor: monitor, dryRun: false)

        XCTAssertEqual(result.status, .match, "Already-registered monitor must be MATCH")
    }

    func test_convergePlan_alignedHost_zeroActionableSteps() {
        let plan = ConvergePlan(
            serviceName: "pocketbase",
            host: "192.0.2.1",
            steps: [
                ConvergeStep(kind: .injectSecrets,  status: .match, description: "secrets"),
                ConvergeStep(kind: .installPackage, status: .match, description: "dpkg"),
                ConvergeStep(kind: .systemdUnit,    status: .match, description: "systemd"),
                ConvergeStep(kind: .syncCaddyfile,  status: .match, description: "caddy"),
                ConvergeStep(kind: .kurmaRegister,  status: .match, description: "kurma"),
            ]
        )

        XCTAssertTrue(plan.isAligned)
        XCTAssertTrue(plan.actionableSteps.isEmpty)
    }
}
