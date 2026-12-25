import Foundation
import Domain

/// Translates Proxmox DTOs into the platform-neutral domain models.
enum PVEMapping {
    // MARK: Dashboard

    static func snapshot(
        node: String, version: VersionDTO?, status: NodeStatusDTO?, storages: [StorageDTO], disks: [DiskDTO], rrd: [RRDPointDTO], capturedAt: Date = .now
    ) -> SystemSnapshot {
        let cpuModel = status?.cpuinfo?.model.map { $0.replacingOccurrences(of: "(R)", with: "").replacingOccurrences(of: "(TM)", with: "") }
        let cores = status?.cpuinfo?.cpus
        var model = node
        if let cpuModel, !cpuModel.isEmpty {
            model += " · " + cpuModel.trimmingCharacters(in: .whitespaces)
            if let cores { model += " (\(cores) threads)" }
        }
        let memoryTotal = status?.memory?.total
        let memoryUsage: Double? = {
            guard let total = memoryTotal, total > 0, let used = status?.memory?.used else { return nil }
            return min(1, Double(used) / Double(total))
        }()
        let last = rrd.last(where: { $0.netin != nil || $0.netout != nil })
        let network = last.map { NetworkThroughput(rxBytesPerSecond: max(0, $0.netin ?? 0), txBytesPerSecond: max(0, $0.netout ?? 0)) }

        var volumes: [VolumeInfo] = []
        if let root = status?.rootfs, let total = root.total, total > 0 {
            volumes.append(VolumeInfo(id: "rootfs", name: String(localized: "Root file system"), status: .normal, totalBytes: total, usedBytes: root.used ?? 0, fileSystem: nil))
        }
        for storage in storages where storage.enabled?.boolValue ?? true {
            let active = storage.active?.boolValue ?? true
            // Shared storages (NFS, PBS) appear on every node; their numbers are the same everywhere.
            volumes.append(VolumeInfo(
                id: storage.storage,
                name: storage.storage,
                status: active ? .normal : .warning,
                totalBytes: storage.total ?? 0,
                usedBytes: storage.used ?? 0,
                fileSystem: storage.type
            ))
        }

        let diskInfos = disks.map { disk in
            var name = disk.devpath.split(separator: "/").last.map(String.init) ?? disk.devpath
            if let type = disk.type?.uppercased(), !type.isEmpty { name += " (\(type))" }
            return DiskInfo(id: disk.devpath, name: name, model: disk.model, temperature: nil, status: diskHealth(disk.health))
        }

        return SystemSnapshot(
            model: model,
            osVersion: versionText(status?.pveversion, fallback: version?.version),
            uptime: status?.uptime,
            temperature: nil,
            temperatureWarning: false,
            cpuLoad: status?.cpu.map { min(1, max(0, $0)) },
            memoryUsage: memoryUsage,
            memoryTotalBytes: memoryTotal,
            network: network,
            diskReadBytesPerSecond: nil,
            diskWriteBytesPerSecond: nil,
            volumes: volumes,
            disks: diskInfos,
            capturedAt: capturedAt
        )
    }

    /// "pve-manager/8.2.2/9355359cd7afbae4" → "Proxmox VE 8.2.2"
    static func versionText(_ pveversion: String?, fallback: String?) -> String {
        if let pveversion {
            let parts = pveversion.split(separator: "/")
            if parts.count >= 2 { return "Proxmox VE \(parts[1])" }
        }
        if let fallback { return "Proxmox VE \(fallback)" }
        return "Proxmox VE"
    }

    /// SMART summary as Proxmox reports it: "PASSED", "OK", "FAILED!", "UNKNOWN" (no SMART).
    static func diskHealth(_ health: String?) -> HealthStatus {
        guard let health = health?.uppercased(), !health.isEmpty else { return .unknown }
        if health.hasPrefix("PASSED") || health == "OK" { return .normal }
        if health.contains("FAIL") { return .crashed }
        if health == "UNKNOWN" || health == "N/A" { return .unknown }
        return .warning
    }

    // MARK: Guests

    static func guests(_ resources: [ResourceDTO]) -> [VirtualGuest] {
        resources.compactMap { resource in
            guard let vmid = resource.vmid, let node = resource.node, let type = resource.type else { return nil }
            let kind: GuestKind
            switch type {
            case "qemu": kind = .virtualMachine
            case "lxc": kind = .container
            default: return nil
            }
            return VirtualGuest(
                id: resource.id ?? "\(type)/\(vmid)",
                vmid: vmid,
                name: resource.name ?? "VM \(vmid)",
                node: node,
                kind: kind,
                status: guestStatus(resource.status),
                cpuLoad: resource.cpu.map { min(1, max(0, $0)) },
                cores: resource.maxcpu.map { Int($0) },
                memoryBytes: resource.mem,
                maxMemoryBytes: resource.maxmem,
                diskBytes: resource.disk,
                maxDiskBytes: resource.maxdisk,
                uptime: resource.uptime.flatMap { $0 > 0 ? $0 : nil },
                isTemplate: resource.template?.boolValue ?? false,
                lock: resource.lock.flatMap { $0.isEmpty ? nil : $0 },
                haState: resource.hastate.flatMap { $0.isEmpty || $0 == "ignored" ? nil : $0 },
                tags: (resource.tags ?? "").split(whereSeparator: { $0 == ";" || $0 == "," }).map(String.init)
            )
        }
        .sorted { $0.vmid < $1.vmid }
    }

    /// Routable addresses of a guest, IPv4 before IPv6; loopback and link-local are left out.
    static func addresses(agent: AgentInterfacesDTO?, container: [ContainerInterfaceDTO]?) -> [String] {
        var v4: [String] = []
        var v6: [String] = []
        func add(_ raw: String?) {
            guard var address = raw?.trimmingCharacters(in: .whitespaces), !address.isEmpty else { return }
            if let slash = address.firstIndex(of: "/") { address = String(address[..<slash]) }
            let lower = address.lowercased()
            if lower == "::1" || lower.hasPrefix("127.") || lower.hasPrefix("fe80") || lower.hasPrefix("169.254.") { return }
            if address.contains(":") {
                if !v6.contains(address) { v6.append(address) }
            } else if !v4.contains(address) {
                v4.append(address)
            }
        }
        for interface in agent?.result ?? [] where interface.name != "lo" {
            for entry in interface.addresses ?? [] { add(entry.address) }
        }
        for interface in container ?? [] where interface.name != "lo" {
            add(interface.inet)
            add(interface.inet6)
        }
        return v4 + v6
    }

    static func guestStatus(_ raw: String?) -> GuestStatus {
        switch raw?.lowercased() {
        case "running": .running
        case "stopped": .stopped
        case "paused": .paused
        case "suspended", "prelaunch": .suspended
        default: .unknown
        }
    }

    // MARK: Updates

    static func updates(_ packages: [AptUpdateDTO], serverID: ServerID) -> [UpdateItem] {
        packages.compactMap { package in
            guard let name = package.package, let version = package.version else { return nil }
            return UpdateItem(
                serverID: serverID,
                kind: .package(id: name),
                name: name,
                installedVersion: package.oldVersion,
                availableVersion: version,
                requiresReboot: name.contains("kernel") || name.hasPrefix("linux-image") || name.hasPrefix("pve-firmware")
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Proxmox has no "restart required" flag. It boots the newest installed kernel, so a restart is due when
    /// that is not the one that is running. Kernels the app cannot compare (self-built) give no hint.
    static func pendingRestart(_ packages: [AptVersionDTO]) -> PendingRestart? {
        guard let running = packages.lazy.compactMap(\.kernel).first, let runningVersion = kernelVersion(running) else { return nil }
        let installed = packages
            // The Backup Server lists only installed packages and sends no state.
            .filter { ($0.currentState ?? "Installed") == "Installed" }
            .compactMap { kernelRelease(ofPackage: $0.package ?? "") }
            .compactMap { release in kernelVersion(release).map { (release, $0) } }
        guard let newest = installed.max(by: { $0.1.lexicographicallyPrecedes($1.1) }),
              runningVersion.lexicographicallyPrecedes(newest.1) else { return nil }
        return PendingRestart(running: running, installed: newest.0)
    }

    /// "proxmox-kernel-6.8.12-8-pve-signed" → "6.8.12-8-pve". `nil` for packages without a kernel image, such as
    /// the meta package "proxmox-kernel-6.8" or "proxmox-kernel-helper".
    static func kernelRelease(ofPackage name: String) -> String? {
        for prefix in ["proxmox-kernel-", "pve-kernel-"] where name.hasPrefix(prefix) {
            var release = String(name.dropFirst(prefix.count))
            if release.hasSuffix("-signed") { release.removeLast("-signed".count) }
            return kernelVersion(release) == nil ? nil : release
        }
        return nil
    }

    /// "6.8.12-8-pve" → [6, 8, 12, 8]. Only releases built by Proxmox have this form.
    static func kernelVersion(_ release: String) -> [Int]? {
        guard release.hasSuffix("-pve") else { return nil }
        let parts = release.dropLast("-pve".count).split(omittingEmptySubsequences: false) { $0 == "." || $0 == "-" }.map { Int($0) }
        guard parts.count >= 3, !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }
    }

    // MARK: Backups

    /// One `BackupTask` per vzdump job. The last run is the newest vzdump task that fits the job
    /// (same node when the job is bound to one; task ID empty or one of the job's guests).
    static func backupTasks(jobs: [BackupJobDTO], tasks: [TaskListEntryDTO], archives: [ContentDTO]) -> [BackupTask] {
        let finished = tasks.filter { !$0.isRunning }.sorted { ($0.starttime ?? 0) > ($1.starttime ?? 0) }
        let running = tasks.filter(\.isRunning)
        return jobs.map { job in
            let vmids = job.vmids
            func fits(_ task: TaskListEntryDTO) -> Bool {
                if let node = job.node, let taskNode = task.node, node != taskNode { return false }
                guard let id = task.id, !id.isEmpty, let vmid = Int(id) else { return true }
                return job.backsUpAll || vmids.contains(vmid)
            }
            let last = finished.first(where: fits)
            let current = running.first(where: fits)
            let newestArchive = archives
                .filter { job.backsUpAll || $0.vmid.map(vmids.contains) ?? false }
                .compactMap(\.ctime).max().map { Date(timeIntervalSince1970: $0) }
            let lastRun = last?.starttime.map { Date(timeIntervalSince1970: $0) }
            let name: String = {
                if let comment = job.comment, !comment.isEmpty { return comment }
                if job.backsUpAll { return String(localized: "All guests") }
                let ids = vmids.sorted().map(String.init).joined(separator: ", ")
                return ids.isEmpty ? String(localized: "Backup job") : String(localized: "Guests \(ids)")
            }()
            return BackupTask(
                id: job.id,
                name: name,
                destination: .other(job.storage ?? ""),
                activity: current != nil ? .running(progress: nil) : (job.enabled ? .idle : .suspended),
                lastResult: last?.result,
                lastBackup: [lastRun, newestArchive].compactMap { $0 }.max(),
                nextBackup: job.enabled ? job.nextRun : nil,
                lastTaskID: (current ?? last)?.upid
            )
        }
    }

    /// Exit status of a task.
    static func result(_ status: String) -> BackupResult {
        let status = status.uppercased()
        if status == "OK" { return .success }
        if status.hasPrefix("WARNINGS") { return .partial }
        // What a task writes when someone stops it.
        if status.contains("INTERRUPTED BY SIGNAL") || status.contains("RECEIVED INTERRUPT") { return .cancelled }
        return .failed
    }

    static func backupStorage(_ storage: StorageDTO) -> BackupStorage {
        BackupStorage(name: storage.storage, totalBytes: storage.total ?? 0, freeBytes: storage.avail ?? 0, isBackupServer: storage.type == "pbs")
    }

    static func guestBackups(_ list: [ContentDTO], storage: String) -> [GuestBackup] {
        list.compactMap { item in
            guard let id = item.volid else { return nil }
            let notes = item.notes?.trimmingCharacters(in: .whitespacesAndNewlines)
            return GuestBackup(
                id: id, storage: storage, date: item.ctime.map { Date(timeIntervalSince1970: $0) }, sizeBytes: item.size,
                notes: notes?.isEmpty == false ? notes : nil,
                isProtected: item.protected?.boolValue ?? false,
                isEncrypted: item.encrypted.map { !["", "0"].contains($0.stringValue) } ?? false,
                verification: item.verification?.state.flatMap(BackupSnapshot.Verification.init(rawValue:))
            )
        }
    }

    static func backupRun(_ task: TaskListEntryDTO) -> GuestBackupRun? {
        guard let upid = task.upid else { return nil }
        let result = task.result
        return GuestBackupRun(
            taskID: upid, started: task.starttime.map { Date(timeIntervalSince1970: $0) }, result: result,
            message: result == nil || result == .success ? nil : task.status
        )
    }

    /// The same settings the web interface sends for "Backup now". `remove` is on by default and would apply the
    /// retention rules of the storage, so it is always sent.
    static func vzdumpParameters(_ guest: VirtualGuest, _ options: GuestBackupOptions) -> [String: String] {
        // Only "\\" and "\n" are allowed as escapes, and the notes have to fit in one line.
        let notes = options.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\\n")
        return [
            "vmid": String(guest.vmid),
            "storage": options.storage,
            "mode": options.mode.rawValue,
            "compress": "zstd",
            "notes-template": notes.isEmpty ? "{{guestname}}" : notes,
            "protected": options.isProtected ? "1" : "0",
            "remove": options.prunes ? "1" : "0",
        ]
    }

    // MARK: Logs

    /// The task list as a log.
    static func taskLog(_ tasks: [TaskListEntryDTO], names: [Int: String], showsNode: Bool, hasMore: Bool, query: LogQuery) -> LogPage {
        let entries = tasks.enumerated().map { index, task -> LogEntry in
            let type = task.type ?? ""
            var message = taskTitle(type)
            if let id = task.id, !id.isEmpty {
                message += " · " + (Int(id).flatMap { names[$0] }.map { "\($0) (\(id))" } ?? id)
            }
            if showsNode, let node = task.node { message += " · \(node)" }
            let level: LogLevel
            switch task.result {
            case .success, nil: level = .info
            case .partial, .cancelled: level = .warning
            case .failed: level = .error
            }
            if task.isRunning {
                message += " · " + String(localized: "running")
            } else if task.result != .success, let status = task.status {
                message += " · \(status)"
            }
            if let start = task.starttime, let end = task.endtime, end > start {
                message += " · " + Duration.seconds(end - start).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
            }
            return LogEntry(id: query.offset + index, date: task.starttime.map { Date(timeIntervalSince1970: $0) }, level: level,
                            category: type, user: task.user, message: message, taskID: task.upid)
        }
        let next = query.offset + tasks.count
        return LogPage(entries: entries.filter { query.matches($0) && matchesKeyword($0, query.keyword) }, total: next, nextOffset: hasMore ? next : nil)
    }

    /// Tasks after which a guest is down on purpose, or somewhere else.
    static func explainsStop(_ type: String) -> Bool {
        ["stop", "shutdown", "reboot", "suspend", "rollback", "destroy", "restore", "migrate", "template"].contains { action in
            ["qm\(action)", "vz\(action)"].contains(type)
        } || type == "qmigrate"
    }

    static func taskTitle(_ type: String) -> String {
        switch type {
        case "vzdump": String(localized: "Backup")
        case "qmrestore", "vzrestore": String(localized: "Restore")
        case "qmstart", "vzstart", "hastart": String(localized: "Start")
        case "qmstop", "vzstop", "hastop": String(localized: "Stop")
        case "qmshutdown", "vzshutdown", "hashutdown": String(localized: "Shut down")
        case "qmreboot", "vzreboot", "qmreset": String(localized: "Reboot")
        case "qmsuspend", "vzsuspend": String(localized: "Suspend")
        case "qmpause": String(localized: "Pause")
        case "qmresume", "vzresume": String(localized: "Resume")
        case "qmsnapshot", "vzsnapshot": String(localized: "Take snapshot")
        case "qmdelsnapshot", "vzdelsnapshot": String(localized: "Delete snapshot")
        case "qmrollback", "vzrollback": String(localized: "Roll back")
        case "qmcreate", "vzcreate": String(localized: "Create guest")
        case "qmdestroy", "vzdestroy": String(localized: "Delete guest")
        case "qmclone", "vzclone": String(localized: "Clone")
        case "qmtemplate", "vztemplate": String(localized: "Convert to template")
        case "qmigrate", "vzmigrate", "hamigrate": String(localized: "Migrate")
        case "qmmove", "move_volume": String(localized: "Move disk")
        case "resize": String(localized: "Resize disk")
        case "qmconfig": String(localized: "Change settings")
        case "startall": String(localized: "Start all guests")
        case "stopall": String(localized: "Shut down all guests")
        case "suspendall": String(localized: "Suspend all guests")
        case "migrateall": String(localized: "Migrate all guests")
        case "aptupdate": String(localized: "Update package lists")
        case "vncproxy", "spiceproxy", "termproxy": String(localized: "Console")
        case "vncshell", "spiceshell": String(localized: "Host shell")
        case "download": String(localized: "Download")
        case "imgdel": String(localized: "Delete image")
        case "imgcopy": String(localized: "Copy disk")
        case "srvstart": String(localized: "Start service")
        case "srvstop": String(localized: "Stop service")
        case "srvrestart": String(localized: "Restart service")
        case "srvreload": String(localized: "Reload service")
        case "acmenewcert", "acmerenew": String(localized: "Renew certificate")
        default: type
        }
    }

    /// Formatters are not Sendable; a fresh one per call is cheap enough for a log page.
    static func syslogFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d HH:mm:ss"
        return formatter
    }

    static func isoFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }

    /// "Nov 10 12:00:01 pve pvedaemon[1234]: <root@pam> successful auth for user 'root@pam'"
    static func syslogEntry(_ line: String, id: Int, now: Date = .now, calendar: Calendar = .current) -> LogEntry {
        var rest = Substring(line)
        var date: Date?
        // journalctl "short" (no year) or ISO timestamps.
        if let iso = rest.split(separator: " ", maxSplits: 1).first, iso.contains("T"),
           let parsed = isoFormatter().date(from: String(iso)) ?? ISO8601DateFormatter().date(from: String(iso)) {
            date = parsed
            rest = rest.dropFirst(iso.count).drop(while: { $0 == " " })
        } else {
            let parts = rest.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            if parts.count >= 4, let parsed = syslogFormatter().date(from: "\(parts[0]) \(parts[1]) \(parts[2].prefix(8))") {
                var components = calendar.dateComponents([.month, .day, .hour, .minute, .second], from: parsed)
                components.year = calendar.component(.year, from: now)
                if let candidate = calendar.date(from: components) {
                    // Lines from December read in January belong to the previous year.
                    date = candidate > now.addingTimeInterval(86_400) ? calendar.date(byAdding: .year, value: -1, to: candidate) : candidate
                }
                rest = parts[3]
            }
        }
        // "<host> <unit>[pid]: <message>"
        var category = "syslog"
        var message = String(rest)
        let hostSplit = rest.split(separator: " ", maxSplits: 1)
        if hostSplit.count == 2 {
            let afterHost = hostSplit[1]
            if let colon = afterHost.firstIndex(of: ":"), !afterHost[..<colon].contains(" ") {
                var unit = String(afterHost[..<colon])
                if let bracket = unit.firstIndex(of: "[") { unit = String(unit[..<bracket]) }
                category = unit
                message = afterHost[afterHost.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let lower = message.lowercased()
        let level: LogLevel = lower.contains("error") || lower.contains("fail") || lower.contains("fatal") || lower.contains("critical")
            ? .error
            : lower.contains("warn") || lower.contains("denied") ? .warning : .info
        return LogEntry(id: id, date: date, level: level, category: category, user: nil, message: message)
    }

    static func logPage(_ lines: [SyslogLineDTO], total: Int?, query: LogQuery, onlyAuthentication: Bool) -> LogPage {
        var entries = lines.enumerated().map { index, line in
            syslogEntry(line.t ?? "", id: line.n ?? (query.offset + index))
        }
        if onlyAuthentication {
            entries = entries.filter { $0.message.localizedCaseInsensitiveContains("auth") || $0.message.localizedCaseInsensitiveContains("login") }
        }
        entries = entries.filter { query.matches($0) && matchesKeyword($0, query.keyword) }
        let next = query.offset + lines.count
        let totalCount = total ?? next
        return LogPage(entries: entries, total: totalCount, nextOffset: lines.isEmpty || next >= totalCount ? nil : next)
    }

    static func matchesKeyword(_ entry: LogEntry, _ keyword: String?) -> Bool {
        guard let keyword, !keyword.isEmpty else { return true }
        return entry.message.localizedCaseInsensitiveContains(keyword) || entry.category.localizedCaseInsensitiveContains(keyword)
    }
}

extension PVEMapping {
    static func snapshots(_ list: [SnapshotDTO]) -> [GuestSnapshot] {
        list.filter { $0.name != "current" }
            .map { dto in
                GuestSnapshot(
                    name: dto.name,
                    description: (dto.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    date: dto.snaptime?.doubleValue.map { Date(timeIntervalSince1970: $0) },
                    includesMemory: dto.vmstate?.boolValue ?? false,
                    parent: dto.parent
                )
            }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }
}
