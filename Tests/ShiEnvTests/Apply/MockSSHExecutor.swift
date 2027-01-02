import CoreKit
import Foundation
@testable import ShiEnv

/// One recorded `run` call.
struct MockSSHCall: Sendable {
    let host: String
    let user: String
    let command: String
}

// MARK: - MockSSHExecutor
//
// Test double for SSHExecutorProtocol. Records commands and returns canned responses.
// Shared across all Apply tests.

final class MockSSHExecutor: SSHExecutorProtocol, Sendable {
    private struct State: Sendable {
        var calls: [MockSSHCall] = []
        var responses: [String: String] = [:]
        var forcedError: Error?
        var writeCommands: [String] = []
    }

    private let state = LockedState(State())

    var calls: [MockSSHCall] { state.withLock { $0.calls } }
    var writeCommands: [String] { state.withLock { $0.writeCommands } }
    var forcedError: Error? {
        get { state.withLock { $0.forcedError } }
        set { state.withLock { $0.forcedError = newValue } }
    }

    func stub(prefix: String, response: String) {
        state.withLock { $0.responses[prefix] = response }
    }

    func run(host: String, user: String, command: String) async throws -> String {
        let isMutating = command.contains("systemctl start")
            || command.contains("systemctl enable")
            || command.contains("apt-get install")
            || command.contains("mkdir -p")
            || (command.contains(" > ") && !command.contains("2>/dev/null"))
            || command.contains("mv -f")
            || command.contains("caddy reload")

        let outcome: Result<String, Error> = state.withLock { st in
            st.calls.append(MockSSHCall(host: host, user: user, command: command))
            if let error = st.forcedError { return .failure(error) }
            if isMutating { st.writeCommands.append(command) }
            for (prefix, response) in st.responses where command.hasPrefix(prefix) || command.contains(prefix) {
                return .success(response)
            }
            return .success("")
        }
        return try outcome.get()
    }

    func run(host: String, user: String, command: String, timeout: TimeInterval) async throws -> String {
        try await run(host: host, user: user, command: command)
    }
}

// MARK: - MockSecretsResolver

final class MockSecretsResolver: SecretsResolverProtocol, Sendable {
    private struct State: Sendable {
        var keyPath: String
        var secretValues: [String: String] = [:]
        var shouldFail = false
    }

    private let state: LockedState<State>

    var keyPath: String {
        get { state.withLock { $0.keyPath } }
        set { state.withLock { $0.keyPath = newValue } }
    }

    var secretValues: [String: String] {
        get { state.withLock { $0.secretValues } }
        set { state.withLock { $0.secretValues = newValue } }
    }

    var shouldFail: Bool {
        get { state.withLock { $0.shouldFail } }
        set { state.withLock { $0.shouldFail = newValue } }
    }

    init(keyPath: String = FileManager.default.temporaryDirectory.appending(path: "test-ssh-key").path) {
        state = LockedState(State(keyPath: keyPath))
    }

    func resolve(uri: String) async throws -> String {
        try state.withLock { st in
            if st.shouldFail { throw MockError.resolverFailed }
            return st.secretValues[uri] ?? "test-secret-value"
        }
    }

    func resolveSSHKeyPath(uri: String) async throws -> String {
        try state.withLock { st in
            if st.shouldFail { throw MockError.resolverFailed }
            return st.keyPath
        }
    }
}

// MARK: - MockConvergeRecordPersistor

actor MockConvergeRecordPersistor: ConvergeRecordPersistorProtocol {
    private(set) var savedRecords: [ConvergeRecord] = []
    private var storedRecords: [ConvergeRecord] = []

    func save(record: ConvergeRecord) async throws {
        savedRecords.append(record)
        storedRecords.append(record)
    }

    func load(host: String, limit: Int) async throws -> [ConvergeRecord] {
        storedRecords.filter { $0.host == host }.suffix(limit).map { $0 }
    }
}

// MARK: - MockNATSEmitter

actor MockNATSEmitter: NATSEventEmitterProtocol {
    private(set) var published: [(subject: String, payload: Data)] = []

    func publish(subject: String, payload: Data) async throws {
        published.append((subject: subject, payload: payload))
    }
}

// MARK: - MockKurmaClient

actor MockKurmaClient: KurmaClientProtocol {
    private(set) var registeredMonitors: [KurmaMonitor] = []
    private(set) var deregisteredSlugs: [String] = []
    var shouldFailRegistration: Bool = false

    func isRegistered(slug: String) async throws -> Bool {
        registeredMonitors.contains { $0.slug == slug }
    }

    func registerMonitor(_ monitor: KurmaMonitor) async throws {
        if shouldFailRegistration { throw KurmaError.registrationFailed(slug: monitor.slug, httpStatus: 500) }
        registeredMonitors.append(monitor)
    }

    func deregisterMonitor(slug: String) async throws {
        deregisteredSlugs.append(slug)
        registeredMonitors.removeAll { $0.slug == slug }
    }
}

// MARK: - MockError

enum MockError: Error, Equatable {
    case resolverFailed
    case brokerUnavailable
}
