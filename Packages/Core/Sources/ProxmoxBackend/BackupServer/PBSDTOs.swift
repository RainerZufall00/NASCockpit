import Foundation

// Shapes of the Proxmox Backup Server REST API (https://pbs.proxmox.com/docs/api-viewer/). Everything is optional so
// a field that a future release drops or renames never breaks the whole screen.

struct PBSStatusDTO: Decodable, Sendable {
    struct Space: Decodable, Sendable {
        let total: Int64?
        let used: Int64?
    }

    struct CPUInfo: Decodable, Sendable {
        let cpus: Int?
        let model: String?
    }

    let cpu: Double?
    let memory: Space?
    let root: Space?
    let uptime: Double?
    let cpuinfo: CPUInfo?
}

struct PBSDiskDTO: Decodable, Sendable {
    let name: String
    let devpath: String?
    let model: String?
    /// "hdd", "ssd", "usb", "unknown".
    let type: String?
    /// SMART: "passed", "failed", "unknown".
    let status: String?

    private enum CodingKeys: String, CodingKey { case name, devpath, model, type = "disk-type", status }
}

struct PBSRRDPointDTO: Decodable, Sendable {
    let netin: Double?
    let netout: Double?
    let read: Double?
    let write: Double?

    private enum CodingKeys: String, CodingKey { case netin, netout, read = "read_bytes", write = "write_bytes" }
}

struct PBSUsageDTO: Decodable, Sendable {
    struct Collection: Decodable, Sendable {
        let indexBytes: Double?
        let diskBytes: Double?

        private enum CodingKeys: String, CodingKey { case indexBytes = "index-data-bytes", diskBytes = "disk-bytes" }
    }

    let store: String
    let total: Int64?
    let used: Int64?
    let estimatedFull: Double?
    let error: String?
    let collection: Collection?
    /// Since 3.3: "mounted", "notmounted", "nonremovable".
    let mountStatus: String?

    private enum CodingKeys: String, CodingKey {
        case store, total, used, error
        case estimatedFull = "estimated-full-date", collection = "gc-status", mountStatus = "mount-status"
    }
}

struct PBSDatastoreDTO: Decodable, Sendable {
    let store: String
    let comment: String?
    /// "offline", "read-only,message=…" or "type=offline,message=…".
    let maintenance: String?
}

struct PBSNamespaceDTO: Decodable, Sendable {
    let ns: String
}

struct PBSGroupDTO: Decodable, Sendable {
    let type: String?
    let id: String?
    let lastBackup: Double?
    let count: Int?
    let owner: String?
    let comment: String?

    private enum CodingKeys: String, CodingKey {
        case type = "backup-type", id = "backup-id", lastBackup = "last-backup", count = "backup-count", owner, comment
    }
}

struct PBSSnapshotDTO: Decodable, Sendable {
    struct Verification: Decodable, Sendable {
        let state: String?
    }

    struct File: Decodable, Sendable {
        let cryptMode: String?

        private enum CodingKeys: String, CodingKey { case cryptMode = "crypt-mode" }
    }

    let time: Double?
    /// Missing while the backup is still running.
    let size: Int64?
    let protected: Bool?
    let comment: String?
    let verification: Verification?
    let files: [File]?

    private enum CodingKeys: String, CodingKey { case time = "backup-time", size, protected, comment, verification, files }
}

/// One job of any kind. A garbage collection has no `id`: there is exactly one per datastore.
struct PBSJobDTO: Decodable, Sendable {
    let id: String?
    let store: String?
    let namespace: String?
    let comment: String?
    let disable: Bool?
    let remote: String?
    let remoteStore: String?
    /// "pull" or, since 3.3, "push".
    let direction: String?
    let nextRun: Double?
    /// "OK", "WARNINGS: 2", an error text, "unknown", or missing while the job runs.
    let lastState: String?
    let lastEnd: Double?
    let lastUPID: String?
    /// The same for a garbage collection.
    let upid: String?

    private enum CodingKeys: String, CodingKey {
        case id, store, comment, disable, remote, upid
        case namespace = "ns", remoteStore = "remote-store", direction = "sync-direction", nextRun = "next-run"
        case lastState = "last-run-state", lastEnd = "last-run-endtime", lastUPID = "last-run-upid"
    }
}

struct PBSTaskDTO: Decodable, Sendable {
    let upid: String?
    let type: String?
    let id: String?
    let user: String?
    let start: Double?
    let end: Double?
    /// "OK", "WARNINGS: 2", an error text, or missing while the task runs.
    let status: String?

    private enum CodingKeys: String, CodingKey {
        case upid, user, status, type = "worker_type", id = "worker_id", start = "starttime", end = "endtime"
    }
}
