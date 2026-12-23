import Foundation

/// A newer kernel is installed than the one that is running, so the host still has to restart.
public struct PendingRestart: Sendable, Hashable {
    /// Kernel releases as `uname -r` prints them, e.g. "6.8.12-5-pve".
    public var running: String
    public var installed: String

    public init(running: String, installed: String) {
        self.running = running
        self.installed = installed
    }
}

/// The kernel the user does not want to be reminded of, per server and on this device. Needed for hosts pinned
/// to an older kernel: the API does not tell about the pin, and a restart would change nothing there.
public enum IgnoredKernel {
    private static func key(_ id: ServerID) -> String { "restart.ignoredKernel.\(id.uuidString)" }

    public static func ignore(_ restart: PendingRestart, on id: ServerID, defaults: UserDefaults = .standard) {
        defaults.set(restart.installed, forKey: key(id))
    }

    /// A newer kernel than the ignored one reminds again.
    public static func contains(_ restart: PendingRestart, on id: ServerID, defaults: UserDefaults = .standard) -> Bool {
        defaults.string(forKey: key(id)) == restart.installed
    }

    public static func clear(_ id: ServerID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(id))
    }
}

extension ServerBackend {
    /// The restart to remind of: `nil` when none is due or the user ignores this kernel.
    public func restartHint() async throws -> PendingRestart? {
        guard let restart = try await pendingRestart(), !IgnoredKernel.contains(restart, on: serverID) else { return nil }
        return restart
    }
}
