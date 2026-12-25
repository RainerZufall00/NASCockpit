import Foundation

// Backups of a single Proxmox VM or container, made with `vzdump`.

/// Where a guest can be backed up to.
public struct BackupStorage: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public var name: String
    /// 0 when the storage does not say.
    public var totalBytes: Int64
    public var freeBytes: Int64
    /// A Proxmox Backup Server, which stores only what changed.
    public var isBackupServer: Bool

    public init(name: String, totalBytes: Int64 = 0, freeBytes: Int64 = 0, isBackupServer: Bool = false) {
        self.name = name
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.isBackupServer = isBackupServer
    }
}

public struct GuestBackup: Identifiable, Sendable, Hashable {
    /// Proxmox' volume ID.
    public var id: String
    public var storage: String
    public var date: Date?
    /// On a Backup Server the full size, not what the backup added.
    public var sizeBytes: Int64?
    public var notes: String?
    public var isProtected: Bool
    public var isEncrypted: Bool
    /// Only a Backup Server verifies backups.
    public var verification: BackupSnapshot.Verification?

    public init(
        id: String, storage: String, date: Date? = nil, sizeBytes: Int64? = nil, notes: String? = nil,
        isProtected: Bool = false, isEncrypted: Bool = false, verification: BackupSnapshot.Verification? = nil
    ) {
        self.id = id
        self.storage = storage
        self.date = date
        self.sizeBytes = sizeBytes
        self.notes = notes
        self.isProtected = isProtected
        self.isEncrypted = isEncrypted
        self.verification = verification
    }
}

/// The newest backup task that ran for one guest alone. A job that covers several guests is not in here.
public struct GuestBackupRun: Sendable, Hashable {
    /// For `ServerBackend.taskLog`.
    public var taskID: String
    public var started: Date?
    /// `nil` while it runs.
    public var result: BackupResult?
    /// Proxmox' own words when it did not end well.
    public var message: String?

    public init(taskID: String, started: Date? = nil, result: BackupResult? = nil, message: String? = nil) {
        self.taskID = taskID
        self.started = started
        self.result = result
        self.message = message
    }

    public var isRunning: Bool { result == nil }
}

public struct GuestBackupOverview: Sendable, Hashable {
    /// Newest first.
    public var backups: [GuestBackup]
    /// Storages for new backups that are reachable right now.
    public var storages: [BackupStorage]
    /// Storages that did not answer: their backups are missing in the list.
    public var unreadableStorages: [String]
    public var lastRun: GuestBackupRun?

    public init(backups: [GuestBackup] = [], storages: [BackupStorage] = [], unreadableStorages: [String] = [], lastRun: GuestBackupRun? = nil) {
        self.backups = backups
        self.storages = storages
        self.unreadableStorages = unreadableStorages
        self.lastRun = lastRun
    }

    /// Where the newest backup went, otherwise a Backup Server, otherwise the first one.
    public var suggestedStorage: String? {
        let names = Set(storages.map(\.name))
        return backups.first { names.contains($0.storage) }?.storage ?? (storages.first(where: \.isBackupServer) ?? storages.first)?.name
    }
}

public struct GuestBackupOptions: Sendable, Hashable {
    public enum Mode: String, Sendable, Hashable, CaseIterable {
        /// The guest keeps running.
        case snapshot
        /// The guest is paused, a VM for most of the backup.
        case suspend
        /// The guest shuts down, and starts again if it was running.
        case stop
    }

    public var storage: String
    public var mode: Mode
    /// Empty: the name of the guest, like in Proxmox' web interface.
    public var notes: String
    public var isProtected: Bool
    /// Deletes the older backups of this guest that the rules of the storage no longer keep.
    public var prunes: Bool

    public init(storage: String, mode: Mode = .snapshot, notes: String = "", isProtected: Bool = false, prunes: Bool = false) {
        self.storage = storage
        self.mode = mode
        self.notes = notes
        self.isProtected = isProtected
        self.prunes = prunes
    }
}

/// A member of a Proxmox cluster. A single host is a cluster of one.
public struct ClusterNode: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public var name: String
    public var isOnline: Bool

    public init(name: String, isOnline: Bool) {
        self.name = name
        self.isOnline = isOnline
    }
}

extension ServerBackend {
    public func backups(of guest: VirtualGuest) async throws -> GuestBackupOverview { throw BackendError.notSupported }
    public func backUp(_ guest: VirtualGuest, options: GuestBackupOptions) async throws { throw BackendError.notSupported }
    public func stopTask(_ id: String) async throws { throw BackendError.notSupported }
    public func clusterNodes() async throws -> [ClusterNode] { throw BackendError.notSupported }
    public func explainedStops(of guests: [VirtualGuest], since: Date) async throws -> Set<VirtualGuest.ID> { throw BackendError.notSupported }
}
