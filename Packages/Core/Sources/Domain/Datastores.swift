import Foundation

// Proxmox Backup Server: where the backups are, how full it is, and what is in there.

public struct Datastore: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public var name: String
    public var comment: String?
    /// 0 when the server cannot read the datastore right now.
    public var totalBytes: Int64
    public var usedBytes: Int64
    /// The server's own estimate. `nil` when it has too little history or the usage is not growing.
    public var estimatedFull: Date?
    /// 12.5 means the backups would need 12.5 times the space without deduplication.
    public var deduplication: Double?
    /// "offline", "read-only" …, set by the administrator.
    public var maintenance: String?
    /// A removable datastore that is not plugged in.
    public var isUnplugged: Bool
    /// Why the server cannot read the datastore.
    public var error: String?

    public init(
        name: String, comment: String? = nil, totalBytes: Int64 = 0, usedBytes: Int64 = 0, estimatedFull: Date? = nil,
        deduplication: Double? = nil, maintenance: String? = nil, isUnplugged: Bool = false, error: String? = nil
    ) {
        self.name = name
        self.comment = comment
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.estimatedFull = estimatedFull
        self.deduplication = deduplication
        self.maintenance = maintenance
        self.isUnplugged = isUnplugged
        self.error = error
    }

    /// Unplugged and maintenance are the administrator's choice, not a problem.
    public var status: HealthStatus {
        if isUnplugged { return .unknown }
        if error != nil { return maintenance == nil ? .crashed : .unknown }
        return .normal
    }

    public var usage: Double {
        totalBytes > 0 ? min(1, Double(usedBytes) / Double(totalBytes)) : 0
    }
}

/// All backups of one VM, container or host.
public struct BackupGroup: Identifiable, Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case virtualMachine = "vm"
        case container = "ct"
        case host
    }

    public var id: String { "\(store)/\(namespace)/\(kind.rawValue)/\(backupID)" }
    public var store: String
    /// "" is the root namespace, "site/lab" a nested one.
    public var namespace: String
    public var kind: Kind
    /// VM or container number, or the host name.
    public var backupID: String
    public var comment: String?
    public var owner: String?
    public var count: Int
    public var lastBackup: Date?

    public init(store: String, namespace: String, kind: Kind, backupID: String, comment: String? = nil, owner: String? = nil, count: Int, lastBackup: Date? = nil) {
        self.store = store
        self.namespace = namespace
        self.kind = kind
        self.backupID = backupID
        self.comment = comment
        self.owner = owner
        self.count = count
        self.lastBackup = lastBackup
    }
}

public struct BackupSnapshot: Identifiable, Sendable, Hashable {
    public enum Verification: String, Sendable, Hashable {
        case ok, failed
    }

    public var id: Date { date }
    public var date: Date
    public var sizeBytes: Int64?
    public var comment: String?
    /// Prune jobs leave it alone.
    public var isProtected: Bool
    public var isEncrypted: Bool
    /// `nil`: never verified.
    public var verification: Verification?

    public init(date: Date, sizeBytes: Int64? = nil, comment: String? = nil, isProtected: Bool = false, isEncrypted: Bool = false, verification: Verification? = nil) {
        self.date = date
        self.sizeBytes = sizeBytes
        self.comment = comment
        self.isProtected = isProtected
        self.isEncrypted = isEncrypted
        self.verification = verification
    }
}

extension ServerBackend {
    public func datastores() async throws -> [Datastore] { throw BackendError.notSupported }
    public func namespaces(in store: String) async throws -> [String] { throw BackendError.notSupported }
    public func backupGroups(in store: String, namespace: String) async throws -> [BackupGroup] { throw BackendError.notSupported }
    public func backupSnapshots(of group: BackupGroup) async throws -> [BackupSnapshot] { throw BackendError.notSupported }
    public func verify(_ group: BackupGroup, snapshot: BackupSnapshot?) async throws { throw BackendError.notSupported }
    public func setProtection(_ isProtected: Bool, of snapshot: BackupSnapshot, in group: BackupGroup) async throws { throw BackendError.notSupported }
    public func comment(of snapshot: BackupSnapshot, in group: BackupGroup) async throws -> String { throw BackendError.notSupported }
    public func setComment(_ comment: String, of snapshot: BackupSnapshot, in group: BackupGroup) async throws { throw BackendError.notSupported }
    public func delete(_ snapshot: BackupSnapshot, in group: BackupGroup) async throws { throw BackendError.notSupported }
    public func taskLog(_ id: String, from line: Int?, limit: Int) async throws -> TaskLogPage { throw BackendError.notSupported }
}
