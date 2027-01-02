import Foundation

/// The NATS subject shi-env publishes an apply on.
///
/// One constructor, so production and its tests cannot drift: the tests used to
/// re-interpolate the same shape and assert against their own string, which passes
/// whatever production does.
public enum EnvAppliedSubject {
    /// A dot separates NATS tokens, so a dotted host would add tokens and change
    /// the subject's shape. It is mapped to `-`.
    static let hostSeparatorReplacement = "-"

    /// NATS token separator. CoreKit's `PathVocabulary` deliberately has no entry
    /// for this: its dot is a path component, not a subject token.
    private static let tokenSeparator = "."

    private static let tokens = ["shikki", "env", "applied"]

    /// The subject for one applied host.
    ///
    /// - Parameters:
    ///   - workspace: the manifest's workspace.
    ///   - environment: the manifest's environment.
    ///   - host: the host applied to; its dots are replaced.
    /// - Returns: the fully qualified subject.
    public static func applied(workspace: String, environment: String, host: String) -> String {
        let sanitizedHost = host.replacingOccurrences(
            of: tokenSeparator, with: hostSeparatorReplacement)
        return (tokens + [workspace, environment, sanitizedHost]).joined(separator: tokenSeparator)
    }
}
