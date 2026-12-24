import Foundation
import Domain

/// Translates Backup Server DTOs into the platform-neutral domain models.
enum PBSMapping {
    // MARK: Dashboard

    static func snapshot(
        version: VersionDTO?, status: PBSStatusDTO?, datastores: [Datastore], disks: [PBSDiskDTO], rrd: [PBSRRDPointDTO], capturedAt: Date = .now
    ) -> SystemSnapshot {
        var model = "Backup Server"
        if let cpu = status?.cpuinfo?.model?.replacingOccurrences(of: "(R)", with: "").replacingOccurrences(of: "(TM)", with: "").trimmingCharacters(in: .whitespaces), !cpu.isEmpty {
            model = cpu
            if let cores = status?.cpuinfo?.cpus { model += " (\(cores) threads)" }
        }
        var volumes = datastores.map {
            VolumeInfo(id: "datastore/\($0.name)", name: $0.name, status: $0.status, totalBytes: $0.totalBytes, usedBytes: $0.usedBytes)
        }
        if let root = status?.root, let total = root.total, total > 0 {
            volumes.append(VolumeInfo(id: "rootfs", name: String(localized: "Root file system"), status: .normal, totalBytes: total, usedBytes: root.used ?? 0))
        }
        let last = rrd.last { $0.netin != nil || $0.netout != nil }
        return SystemSnapshot(
            model: model,
            // "3.2" and "4" are 3.2.4.
            osVersion: "Proxmox Backup Server " + [version?.version, version?.release].compactMap { $0 }.joined(separator: "."),
            uptime: status?.uptime,
            temperature: nil,
            temperatureWarning: false,
            cpuLoad: status?.cpu.map { min(1, max(0, $0)) },
            memoryUsage: status?.memory.flatMap { memory in
                guard let total = memory.total, total > 0, let used = memory.used else { return nil }
                return min(1, Double(used) / Double(total))
            },
            memoryTotalBytes: status?.memory?.total,
            network: last.map { NetworkThroughput(rxBytesPerSecond: max(0, $0.netin ?? 0), txBytesPerSecond: max(0, $0.netout ?? 0)) },
            diskReadBytesPerSecond: last?.read,
            diskWriteBytesPerSecond: last?.write,
            volumes: volumes,
            disks: disks.map { disk in
                let kind = disk.type.flatMap { $0 == "unknown" ? nil : " (\($0.uppercased()))" } ?? ""
                return DiskInfo(id: disk.devpath ?? disk.name, name: disk.name + kind, model: disk.model, temperature: nil, status: PVEMapping.diskHealth(disk.status))
            },
            capturedAt: capturedAt
        )
    }

    // MARK: Datastores

    static func datastores(_ usage: [PBSUsageDTO], details: [PBSDatastoreDTO], now: Date = .now) -> [Datastore] {
        usage.map { entry in
            let detail = details.first { $0.store == entry.store }
            // An estimate in the past means that the usage is not growing.
            let full = entry.estimatedFull.map { Date(timeIntervalSince1970: $0) }.flatMap { $0 > now ? $0 : nil }
            return Datastore(
                name: entry.store,
                comment: text(detail?.comment),
                totalBytes: entry.total ?? 0,
                usedBytes: entry.used ?? 0,
                estimatedFull: full,
                deduplication: entry.collection.flatMap { gc in
                    guard let index = gc.indexBytes, let disk = gc.diskBytes, index > 0, disk > 0 else { return nil }
                    return index / disk
                },
                maintenance: detail?.maintenance.flatMap(maintenanceMode),
                isUnplugged: entry.mountStatus == "notmounted",
                error: text(entry.error)
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// "type=offline,message=…" and "offline,message=…" → "offline"
    static func maintenanceMode(_ raw: String) -> String? {
        guard let first = raw.split(separator: ",").first else { return nil }
        return first.hasPrefix("type=") ? String(first.dropFirst("type=".count)) : String(first)
    }

    static func groups(_ list: [PBSGroupDTO], store: String, namespace: String) -> [BackupGroup] {
        list.compactMap { group in
            guard let kind = group.type.flatMap(BackupGroup.Kind.init(rawValue:)), let id = group.id else { return nil }
            return BackupGroup(
                store: store, namespace: namespace, kind: kind, backupID: id, comment: text(group.comment), owner: group.owner,
                count: group.count ?? 0, lastBackup: date(group.lastBackup)
            )
        }
        .sorted {
            guard $0.kind == $1.kind else { return $0.kind.rawValue < $1.kind.rawValue }
            return $0.backupID.localizedStandardCompare($1.backupID) == .orderedAscending
        }
    }

    static func snapshots(_ list: [PBSSnapshotDTO]) -> [BackupSnapshot] {
        list.compactMap { snapshot in
            guard let date = date(snapshot.time) else { return nil }
            return BackupSnapshot(
                date: date,
                sizeBytes: snapshot.size,
                comment: text(snapshot.comment),
                isProtected: snapshot.protected ?? false,
                isEncrypted: snapshot.files?.contains { $0.cryptMode == "encrypt" } ?? false,
                verification: snapshot.verification?.state.flatMap(BackupSnapshot.Verification.init(rawValue:))
            )
        }
        .sorted { $0.date > $1.date }
    }

    // MARK: Jobs

    /// `collecting`: datastores whose garbage collection is running, with its task; that job does not say so itself.
    static func task(_ kind: PBSJobKind, _ job: PBSJobDTO, collecting: [String: String]) -> BackupTask? {
        guard let store = job.store, let name = kind == .gc ? store : job.id else { return nil }
        let place = text(job.namespace).map { "\(store)/\($0)" } ?? store
        let isRunning = kind == .gc ? collecting[store] != nil : job.lastUPID != nil && job.lastState == nil
        let isDisabled = job.disable ?? false
        return BackupTask(
            id: PBSJobID(kind: kind, name: name).value,
            name: "\(title(kind)) · \(text(job.comment) ?? (kind == .sync ? route(job, place: place) : place))",
            destination: .other(place),
            activity: isRunning ? .running(progress: nil) : isDisabled ? .suspended : .idle,
            lastResult: job.lastState.map(result),
            lastBackup: date(job.lastEnd),
            nextBackup: isDisabled ? nil : date(job.nextRun),
            deletesBackups: kind == .prune,
            lastTaskID: kind == .gc ? collecting[store] ?? job.upid : job.lastUPID
        )
    }

    static func title(_ kind: PBSJobKind) -> String {
        switch kind {
        case .verify: String(localized: "Verification")
        case .prune: String(localized: "Prune")
        case .sync: String(localized: "Sync")
        case .gc: String(localized: "Garbage collection")
        }
    }

    /// "offsite:main → local"; a job that pushes goes the other way.
    private static func route(_ job: PBSJobDTO, place: String) -> String {
        let remote = [job.remote, job.remoteStore].compactMap(text).joined(separator: ":")
        guard !remote.isEmpty else { return place }
        return job.direction == "push" ? "\(place) → \(remote)" : "\(remote) → \(place)"
    }

    static func result(_ state: String) -> BackupResult {
        if state == "OK" { return .success }
        if state.hasPrefix("WARNINGS") { return .partial }
        if state.hasPrefix("abort requested") || ["task aborted", "job aborted", "sync aborted", "pull aborted"].contains(where: state.hasSuffix) { return .cancelled }
        // An error text, or "unknown" when the server went down in the middle of the job.
        return .failed
    }

    // MARK: Logs

    /// The task list as a log, newest first.
    static func taskLog(_ tasks: [PBSTaskDTO], query: LogQuery) -> LogPage {
        let entries = tasks.enumerated().map { index, task -> LogEntry in
            let type = task.type ?? ""
            var message = taskTitle(type)
            if let id = text(task.id) { message += " · \(id)" }
            let level: LogLevel
            if let status = task.status {
                switch result(status) {
                case .success: level = .info
                case .partial, .cancelled: level = .warning
                case .failed: level = .error
                }
                if status != "OK" { message += " · \(status)" }
            } else {
                level = .info
                message += " · " + String(localized: "running")
            }
            if let start = task.start, let end = task.end, end > start {
                message += " · " + Duration.seconds(end - start).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
            }
            return LogEntry(id: query.offset + index, date: date(task.start), level: level, category: type, user: task.user, message: message, taskID: task.upid)
        }
        let next = query.offset + tasks.count
        return LogPage(entries: entries.filter { query.matches($0) && PVEMapping.matchesKeyword($0, query.keyword) }, total: next, nextOffset: tasks.count < query.limit ? nil : next)
    }

    static func taskTitle(_ type: String) -> String {
        switch type {
        case "backup": String(localized: "Backup")
        case "reader": String(localized: "Restore")
        case "verificationjob", "verify", "verify_group", "verify_snapshot": title(.verify)
        case "prunejob", "prune": title(.prune)
        case "syncjob", "sync": title(.sync)
        case "garbage_collection": title(.gc)
        case "aptupdate": String(localized: "Update package lists")
        case "logrotate": String(localized: "Log rotation")
        default: type
        }
    }

    // MARK: Helpers

    private static func text(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func date(_ seconds: Double?) -> Date? {
        seconds.map { Date(timeIntervalSince1970: $0) }
    }
}
