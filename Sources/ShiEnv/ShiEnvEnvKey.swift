import CoreKit

/// The environment variables shi-env reads.
///
/// One declaration per variable, so a name is spelled once rather than at each
/// `ProcessInfo.processInfo.environment[...]` call site.
public enum ShiEnvEnvKey: String, EnvKeyProviding {
    /// An operator-supplied SSH key path, overriding what the broker resolves.
    case bridgeSSHKeyPath = "BRIDGE_SSH_KEY_PATH"

    /// No defaults here: this key names a path, and a path is injected by the
    /// host rather than defaulted by a key.
    public var defaultValue: String? { nil }
}
