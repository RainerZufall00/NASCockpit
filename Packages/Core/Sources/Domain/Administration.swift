import Foundation

// Control Panel: what an admin needs on the go.

/// How DSM handles new DSM versions.
public enum UpdatePolicy: String, Sendable, Hashable, CaseIterable {
    /// Notify only; the admin decides.
    case notifyOnly
    /// Install important (security) updates automatically.
    case importantOnly
    /// Install every DSM update automatically.
    case all
}

public struct UpdateSettings: Sendable, Hashable {
    public var policy: UpdatePolicy
    /// Human-readable schedule as DSM reports it, e.g. "Sunday 03:00". nil if unknown.
    public var schedule: String?

    public init(policy: UpdatePolicy, schedule: String? = nil) {
        self.policy = policy
        self.schedule = schedule
    }
}

public struct NASUser: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public var name: String
    public var fullName: String?
    public var email: String?
    /// Account disabled ("expired") in DSM.
    public var isDisabled: Bool

    public init(name: String, fullName: String? = nil, email: String? = nil, isDisabled: Bool) {
        self.name = name
        self.fullName = fullName
        self.email = email
        self.isDisabled = isDisabled
    }
}

public struct TerminalSettings: Sendable, Hashable {
    public var sshEnabled: Bool
    public var sshPort: Int?

    public init(sshEnabled: Bool, sshPort: Int? = nil) {
        self.sshEnabled = sshEnabled
        self.sshPort = sshPort
    }
}

/// Someone signed in to the NAS right now (DSM, SMB, AFP, SSH …).
public struct ActiveConnection: Identifiable, Sendable, Hashable {
    public var id: String { "\(user)|\(address)|\(kind)|\(since?.timeIntervalSince1970 ?? 0)" }
    public var user: String
    public var address: String
    public var kind: String
    public var since: Date?

    public init(user: String, address: String, kind: String, since: Date?) {
        self.user = user
        self.address = address
        self.kind = kind
        self.since = since
    }
}

/// An address DSM refuses after too many failed sign-ins (Auto Block), or that an admin blocked.
public struct BlockedAddress: Identifiable, Sendable, Hashable {
    public var id: String { address }
    public var address: String
    public var blockedAt: Date?
    /// `nil`: blocked until someone removes it.
    public var expires: Date?

    public init(address: String, blockedAt: Date? = nil, expires: Date? = nil) {
        self.address = address
        self.blockedAt = blockedAt
        self.expires = expires
    }
}

/// A task of the DSM Task Scheduler.
public struct ScheduledTask: Identifiable, Sendable, Hashable {
    public var id: Int
    public var name: String
    /// What it does, e.g. "Run: rsync …".
    public var action: String?
    public var owner: String
    public var isEnabled: Bool
    public var nextRun: Date?

    public init(id: Int, name: String, action: String? = nil, owner: String, isEnabled: Bool, nextRun: Date? = nil) {
        self.id = id
        self.name = name
        self.action = action
        self.owner = owner
        self.isEnabled = isEnabled
        self.nextRun = nextRun
    }
}

/// One past run of a scheduled task.
public struct ScheduledTaskRun: Identifiable, Sendable, Hashable {
    public var id: String
    public var started: Date?
    public var finished: Date?
    public var exitCode: Int?

    public init(id: String, started: Date?, finished: Date?, exitCode: Int?) {
        self.id = id
        self.started = started
        self.finished = finished
        self.exitCode = exitCode
    }

    public var hasFailed: Bool { (exitCode ?? 0) != 0 }
}

public enum PowerAction: String, Sendable, Hashable {
    case restart, shutDown
}
