import CoreKit
import Foundation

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
public final class KotobaSubscriber: Sendable {

    public let subject: String
    public let streams: [String]

    /// The child and the delegate behind the same lock as the state.
    ///
    /// Both were stored mutably beside a `LockedState` and were the only reason this
    /// type carried `@unchecked`. The delegate stays WEAK — it is the owner — and a
    /// weak field in a struct whose every member is `Sendable` keeps the struct
    /// `Sendable`, so the compiler now checks what the annotation asserted.
    private struct Runtime: Sendable {
        weak var delegate: (any KotobaSubscriberDelegate)?
        var process: Process?
    }

    private let runtime: LockedState<Runtime>
    private let lockedState = LockedState<KotobaSubscriptionState>(.closed)

    private var delegate: (any KotobaSubscriberDelegate)? { runtime.withLock { $0.delegate } }
    private var process: Process? { runtime.withLock { $0.process } }

    public var state: KotobaSubscriptionState {
        lockedState.withLock { $0 }
    }

    public init(subject: String, streams: [String], delegate: (any KotobaSubscriberDelegate)? = nil) {
        self.subject = subject
        self.streams = streams
        self.runtime = LockedState(Runtime(delegate: delegate, process: nil))
    }

    // MARK: - Subscribe

    /// Begin subscribing to the kotoba NATS subject.
    ///
    /// Checks for `kotoba` CLI on PATH; if found, launches it and reads events.
    /// If not found, returns `.degraded`.
    public func subscribe() async throws {
        setState(.connecting)

        guard let kotobaPath = findKotobaCLI() else {
            let reason = "kotoba CLI not found on PATH — install gh:obyw-one/kotoba"
            setState(.degraded(reason: reason))
            return
        }

        // WHY: the subscription owns this child and terminates it on teardown.
        // swiftlint:disable:next process_outside_shellkit superfluous_disable_command
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: kotobaPath)
        var args = ["attach", subject]
        if !streams.isEmpty {
            args += ["--streams", streams.joined(separator: ",")]
        }
        proc.arguments = args

        let outPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        proc.standardError = Pipe()

        proc.terminationHandler = { [weak self] _ in
            self?.setState(.closed)
        }

        try proc.run()
        runtime.withLock { $0.process = proc }

        setState(.active(subject: subject, streams: streams))

        Task.detached { [weak self] in
            guard let self else { return }
            let handle = outPipe.fileHandleForReading
            var buffer = Data()
            while self.process?.isRunning == true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    let lineData = buffer[buffer.startIndex...newline]
                    if let line = String(data: lineData, encoding: .utf8)?.trimmingCharacters(in: .newlines),
                       !line.isEmpty {
                        self.delegate?.kotobaSubscriber(self, didReceiveEvent: line, on: self.subject)
                    }
                    buffer = buffer[buffer.index(after: newline)...]
                }
            }
        }
    }

    // MARK: - Unsubscribe

    /// Gracefully unsubscribe — SIGTERM the kotoba process.
    ///
    /// BR-SEV-17: called FIRST in AttachSession teardown, before SSH exit.
    public func unsubscribe() {
        guard let proc = process, proc.isRunning else {
            setState(.closed)
            return
        }
        proc.terminate()
        runtime.withLock { $0.process = nil }
        setState(.closed)
    }

    // MARK: - Private

    private func setState(_ newState: KotobaSubscriptionState) {
        lockedState.withLock { $0 = newState }
        delegate?.kotobaSubscriber(self, didChangeState: newState)
    }

    private func findKotobaCLI() -> String? {
        if let installed = HostBinaryDirectory.locate(.kotoba) {
            return installed.path
        }
        guard let which = HostBinaryDirectory.locate(.which) else { return nil }

        // swiftlint:disable:next process_outside_shellkit superfluous_disable_command
        let proc = Process()
        proc.executableURL = which
        proc.arguments = [HostBinary.kotoba.rawValue]
        let pipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        proc.terminationHandler = { _ in }
        try? proc.run()
        proc.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (output?.isEmpty == false) ? output : nil
    }
}
