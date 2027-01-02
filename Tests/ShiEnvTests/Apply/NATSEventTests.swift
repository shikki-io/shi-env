import Foundation
import XCTest
@testable import ShiEnv

// TP-SERA-10: shikki.env.applied event fires on success (NATS mock)

final class NATSEventTests: XCTestCase {

    func test_appliedSubject_carriesWorkspaceAndEnvironment() {
        let subject = EnvAppliedSubject.applied(
            workspace: "acme", environment: "prod", host: "198.51.100.7")

        let tokens = subject.split(separator: ".").map(String.init)
        XCTAssertEqual(tokens.suffix(3), ["acme", "prod", "198-51-100-7"])
        XCTAssertEqual(tokens.count, 6)
    }

    /// A dotted host would otherwise add NATS tokens and change the subject's shape.
    func test_appliedSubject_sanitizesHostDots() {
        let subject = EnvAppliedSubject.applied(
            workspace: "acme", environment: "prod", host: "192.0.2.1")

        XCTAssertFalse(subject.hasSuffix("192.0.2.1"))
        XCTAssertEqual(subject.split(separator: ".").count, 6)
    }

    func test_mockNATSEmitter_capturesPublishedEvents() async throws {
        let nats = MockNATSEmitter()
        let subject = EnvAppliedSubject.applied(
            workspace: "acme", environment: "prod", host: "192.0.2.1")

        try await nats.publish(subject: subject, payload: Data("test".utf8))

        let published = await nats.published
        XCTAssertEqual(published.count, 1)
        XCTAssertEqual(published[0].subject, subject)
    }
}
