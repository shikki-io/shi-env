import Foundation
import ShellKit

// MARK: - KotobaSubscriber
//
// Wraps gh:obyw-one/kotoba L1 lib for NATS stream subscription.
//
// BR-SEV-16: If kotoba Swift API is not ready, shells to `kotoba attach <subject>`
//            CLI as fallback.
//
// The kotoba L1 lib (gh:obyw-one/kotoba) is portable with zero shikki dep
// per [[shikki-tool-sovereignty-three-layer]]. This subscriber shims the
// CLI interface until a Swift Package is available for direct import.
//
// Spec: features/shi-env-verbs-2026-05-31.md §3.5b

/// NATS subscription state for a kotoba subject.
public enum KotobaSubscriptionState: Sendable {
    case connecting
    case active(subject: String, streams: [String])
    case degraded(reason: String)
    case closed
}

/// Delegate to receive kotoba stream events.
public protocol KotobaSubscriberDelegate: AnyObject, Sendable {
    func kotobaSubscriber(_ subscriber: KotobaSubscriber, didReceiveEvent event: String, on subject: String)
    func kotobaSubscriber(_ subscriber: KotobaSubscriber, didChangeState state: KotobaSubscriptionState)
}

/// Manages a kotoba NATS subscription for a given subject.
///
/// Day-1: shells out to `kotoba attach <subject>` CLI (fallback path per BR-SEV-16).
/// When gh:obyw-one/kotoba ships a Swift Package, the shell-out is replaced
/// with a direct import — no caller changes required.
public final class KotobaSubscriber: @unchecked Sendable {

    /// How long each stdout read waits before re-checking that the child is
    /// still running, so termination is noticed without a busy loop.
    public static let readPollInterval: TimeInterval = 0.5

    public let subject: String
    public let streams: [String]
    private weak var delegate: (any KotobaSubscriberDelegate)?

    private var child: InteractiveProcess?
    private let stateLock = NSLock()
    private var _state: KotobaSubscriptionState = .closed

    public var state: KotobaSubscriptionState {
        stateLock.withLock { _state }
    }

    public init(subject: String, streams: [String], delegate: (any KotobaSubscriberDelegate)? = nil) {
        self.subject = subject
        self.streams = streams
        self.delegate = delegate
    }

    // MARK: - Subscribe

    /// Begin subscribing to the kotoba NATS subject.
    ///
    /// Checks for `kotoba` CLI on PATH; if found, launches it and reads events.
    /// If not found, returns `.degraded`.
    public func subscribe() async throws {
        setState(.connecting)

        // Check if kotoba CLI is available
        guard let kotobaPath = findKotobaCLI() else {
            let reason = "kotoba CLI not found on PATH — install gh:obyw-one/kotoba"
            setState(.degraded(reason: reason))
            return
        }

        var args = ["attach", subject]
        if !streams.isEmpty {
            args += ["--streams", streams.joined(separator: ",")]
        }

        let child = try InteractiveProcess(executablePath: kotobaPath, arguments: args)
        self.child = child

        setState(.active(subject: subject, streams: streams))

        Task.detached { [weak self] in
            guard let self else { return }
            while child.isRunning {
                guard let line = child.readLineString(
                    deadline: Date().addingTimeInterval(Self.readPollInterval)
                ) else { continue }
                let event = line.trimmingCharacters(in: .newlines)
                guard !event.isEmpty else { continue }
                self.delegate?.kotobaSubscriber(self, didReceiveEvent: event, on: self.subject)
            }
            self.setState(.closed)
        }
    }

    // MARK: - Unsubscribe

    /// Gracefully unsubscribe — SIGTERM the kotoba process.
    ///
    /// BR-SEV-17: called FIRST in AttachSession teardown, before SSH exit.
    public func unsubscribe() {
        guard let child, child.isRunning else {
            setState(.closed)
            return
        }
        child.terminate()
        self.child = nil
        setState(.closed)
    }

    // MARK: - Private

    private func setState(_ newState: KotobaSubscriptionState) {
        stateLock.withLock { _state = newState }
        delegate?.kotobaSubscriber(self, didChangeState: newState)
    }

    /// Resolves the `kotoba` binary: the fleet install locations first, then
    /// `PATH` via ``ShellKit/ExecutableResolver`` — which replaces the
    /// `/usr/bin/which` subprocess this used to spawn.
    private func findKotobaCLI() -> String? {
        let candidates = [
            "\(NSHomeDirectory())/.local/bin/kotoba",
            "/usr/local/bin/kotoba",
            "/opt/homebrew/bin/kotoba",
            "/usr/bin/kotoba",
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return ExecutableResolver.resolve("kotoba")
    }
}
