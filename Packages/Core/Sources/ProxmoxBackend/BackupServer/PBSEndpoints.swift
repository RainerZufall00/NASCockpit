import Foundation
import Domain

/// Endpoints that only Proxmox Backup Server has, or that differ from Proxmox VE. Host status, power, tasks, journal
/// and apt share their paths with Proxmox VE (`PVEEndpoints`), with "localhost" as the node.
enum PBSEndpoints {
    static let node = "localhost"
    private static let host = "nodes/\(node)"

    /// Takes no `privsep`: a token never has more rights than its user, and none at all before `grantAdmin`.
    static func createToken(user: String, name: String, comment: String) -> PVEEndpoint<TokenCreateDTO> {
        PVEEndpoint(.post, tokenPath(user, name), params: ["comment": comment], timeout: 20)
    }

    static func deleteToken(user: String, name: String) -> PVEEndpoint<PVEEmpty> {
        PVEEndpoint(.delete, tokenPath(user, name), timeout: 20)
    }

    /// Users may set the rights of their own tokens.
    static func grantAdmin(tokenID: String) -> PVEEndpoint<PVEEmpty> {
        PVEEndpoint(.put, "access/acl", params: ["path": "/", "role": "Admin", "auth-id": tokenID, "propagate": "1"], timeout: 20)
    }

    private static func tokenPath(_ user: String, _ name: String) -> String {
        "access/users/\(PVEEndpoints.escape(user))/token/\(PVEEndpoints.escape(name))"
    }

    // MARK: Host

    static var status: PVEEndpoint<PBSStatusDTO> { PVEEndpoint(.get, "\(host)/status") }
    static var disks: PVEEndpoint<[PBSDiskDTO]> { PVEEndpoint(.get, "\(host)/disks/list", timeout: 30) }
    static var rrd: PVEEndpoint<[PBSRRDPointDTO]> {
        PVEEndpoint(.get, "\(host)/rrd", params: ["timeframe": "hour", "cf": "AVERAGE"])
    }

    /// Newest first, all kinds of tasks.
    static func tasks(start: Int, limit: Int) -> PVEEndpoint<[PBSTaskDTO]> {
        PVEEndpoint(.get, "\(host)/tasks", params: ["start": String(start), "limit": String(limit)])
    }

    static var runningCollections: PVEEndpoint<[PBSTaskDTO]> {
        PVEEndpoint(.get, "\(host)/tasks", params: ["running": "1", "typefilter": "garbage_collection"])
    }

    /// `start` counts from 1. The answer's `total` is the length of the whole log.
    static func taskLog(_ upid: String, start: Int, limit: Int) -> PVEEndpoint<[SyslogLineDTO]> {
        PVEEndpoint(.get, "\(host)/tasks/\(PVEEndpoints.escape(upid))/log", params: ["start": String(start), "limit": String(limit)], timeout: 30)
    }

    // MARK: Datastores

    static var usage: PVEEndpoint<[PBSUsageDTO]> { PVEEndpoint(.get, "status/datastore-usage", timeout: 20) }
    /// Adds comment and maintenance mode to the usage.
    static var datastores: PVEEndpoint<[PBSDatastoreDTO]> { PVEEndpoint(.get, "admin/datastore") }

    static func namespaces(_ store: String) -> PVEEndpoint<[PBSNamespaceDTO]> {
        PVEEndpoint(.get, "\(datastore(store))/namespace", timeout: 20)
    }

    static func groups(_ store: String, namespace: String) -> PVEEndpoint<[PBSGroupDTO]> {
        PVEEndpoint(.get, "\(datastore(store))/groups", params: scope(namespace), timeout: 60)
    }

    static func snapshots(_ group: BackupGroup) -> PVEEndpoint<[PBSSnapshotDTO]> {
        PVEEndpoint(.get, "\(datastore(group.store))/snapshots", params: scope(group), timeout: 60)
    }

    /// One backup: always checked. A group: like the web interface, only backups without a check in the last 30 days.
    static func verify(_ group: BackupGroup, snapshot: BackupSnapshot?) -> PVEEndpoint<PVEUPID> {
        var params = scope(group, snapshot)
        if snapshot != nil {
            params["ignore-verified"] = "0"
        } else {
            params["ignore-verified"] = "1"
            params["outdated-after"] = "30"
        }
        return PVEEndpoint(.post, "\(datastore(group.store))/verify", params: params, timeout: 30)
    }

    static func setProtection(_ isProtected: Bool, _ group: BackupGroup, _ snapshot: BackupSnapshot) -> PVEEndpoint<PVEEmpty> {
        PVEEndpoint(.put, "\(datastore(group.store))/protected", params: scope(group, snapshot).merging(["protected": isProtected ? "1" : "0"]) { $1 }, timeout: 30)
    }

    static func notes(_ group: BackupGroup, _ snapshot: BackupSnapshot) -> PVEEndpoint<String> {
        PVEEndpoint(.get, "\(datastore(group.store))/notes", params: scope(group, snapshot))
    }

    static func setNotes(_ notes: String, _ group: BackupGroup, _ snapshot: BackupSnapshot) -> PVEEndpoint<PVEEmpty> {
        PVEEndpoint(.put, "\(datastore(group.store))/notes", params: scope(group, snapshot).merging(["notes": notes]) { $1 }, timeout: 30)
    }

    /// Always with all four parts of the key; DELETE on `groups` would remove every backup of the group.
    static func delete(_ group: BackupGroup, _ snapshot: BackupSnapshot) -> PVEEndpoint<PVEEmpty> {
        PVEEndpoint(.delete, "\(datastore(group.store))/snapshots", params: scope(group, snapshot), timeout: 60)
    }

    private static func datastore(_ name: String) -> String { "admin/datastore/\(PVEEndpoints.escape(name))" }

    private static func scope(_ namespace: String) -> [String: String] {
        namespace.isEmpty ? [:] : ["ns": namespace]
    }

    private static func scope(_ group: BackupGroup) -> [String: String] {
        scope(group.namespace).merging(["backup-type": group.kind.rawValue, "backup-id": group.backupID]) { $1 }
    }

    private static func scope(_ group: BackupGroup, _ snapshot: BackupSnapshot?) -> [String: String] {
        guard let snapshot else { return scope(group) }
        return scope(group).merging(["backup-time": String(Int(snapshot.date.timeIntervalSince1970))]) { $1 }
    }

    // MARK: Jobs

    /// Verification, prune, sync or garbage collection jobs with their last run and next start.
    static func jobs(_ kind: PBSJobKind) -> PVEEndpoint<[PBSJobDTO]> {
        PVEEndpoint(.get, "admin/\(kind.rawValue)", timeout: 20)
    }

    /// Without the parameter the server lists only jobs that pull. Servers before 3.3 reject it (no push jobs there).
    static var pushJobs: PVEEndpoint<[PBSJobDTO]> {
        PVEEndpoint(.get, "admin/sync", params: ["sync-direction": "push"], timeout: 20)
    }

    static func run(_ job: PBSJobID) -> PVEEndpoint<PVEUPID> {
        switch job.kind {
        case .gc: PVEEndpoint(.post, "\(datastore(job.name))/gc", timeout: 30)
        case .verify, .prune, .sync: PVEEndpoint(.post, "admin/\(job.kind.rawValue)/\(PVEEndpoints.escape(job.name))/run", timeout: 30)
        }
    }
}

/// The raw value is the path below `admin/`.
enum PBSJobKind: String, Sendable, CaseIterable {
    case verify, prune, sync, gc
}

/// "verify:v-1a2b3c4d", "gc:main": unique across the four kinds of jobs.
struct PBSJobID: Sendable, Equatable {
    let kind: PBSJobKind
    /// The job's ID; for a garbage collection the datastore.
    let name: String

    init(kind: PBSJobKind, name: String) {
        self.kind = kind
        self.name = name
    }

    init?(_ value: String) {
        let parts = value.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let kind = PBSJobKind(rawValue: String(parts[0])) else { return nil }
        self.init(kind: kind, name: String(parts[1]))
    }

    var value: String { "\(kind.rawValue):\(name)" }
}
