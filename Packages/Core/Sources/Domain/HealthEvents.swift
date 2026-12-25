import Foundation

/// Something worth a local notification. Platform-neutral, so other backends can reuse the detection.
public enum HealthEvent: Sendable, Hashable {
    public enum StorageProblem: Sendable, Hashable {
        case volume(name: String, status: HealthStatus)
        case volumeFull(name: String, usage: Double)
        case disk(name: String, status: HealthStatus)
    }

    public enum PoolChange: Sendable, Hashable {
        case started(StoragePoolInfo.Activity)
        /// Finished; `status` tells whether the pool is healthy again.
        case finished(StoragePoolInfo.Activity, status: HealthStatus)
    }

    case storageProblems([StorageProblem])
    /// Names of packages with an update that was not known at the last run.
    case packageUpdates([String])
    case systemUpdate(version: String)
    case containerFailed(name: String, exitCode: Int)
    /// A Hyper Backup task whose last run failed, or finished with skipped files (`partial`).
    case backupFailed(task: String, partial: Bool)
    /// A repair, expansion or check of a storage pool started or ended.
    case poolActivity(name: String, PoolChange)
    /// `charge` 0…1
    case upsOnBattery(name: String, charge: Double?)
    case upsBackOnline(name: String)
    /// A certificate in use that expires soon (or has expired).
    case certificateExpiring(name: String, validUntil: Date)
    /// A newer kernel is installed, but the host has not restarted yet.
    case restartPending(PendingRestart)
    /// A VM or container that ran at the last look is down, and no task on the host explains it.
    case guestStopped(name: String, vmid: Int)
    case nodeOffline(String)
    case nodeOnline(String)
}

extension NotificationMatrix {
    public func allows(_ event: HealthEvent) -> Bool {
        switch event {
        case .storageProblems, .poolActivity: storageProblems
        case .packageUpdates: packageUpdates
        case .systemUpdate: systemUpdates
        case .containerFailed: containerFailures
        // Not part of the matrix (its stored shape stays as it is); see `ServerProfile.allowsNotification`.
        case .backupFailed: true
        // App-wide options on this device; the caller only passes in what the user wants to hear about.
        case .upsOnBattery, .upsBackOnline, .certificateExpiring, .restartPending, .guestStopped, .nodeOffline, .nodeOnline: true
        }
    }
}

extension ServerProfile {
    public func allowsNotification(for event: HealthEvent) -> Bool {
        switch event {
        case .backupFailed: notifyBackupFailures
        default: notifications.allows(event)
        }
    }
}

/// What the last run saw on one NAS. Comparing against it makes every problem report once.
public struct HealthState: Codable, Sendable, Hashable {
    /// Open storage problems, e.g. "volume/volume_1/degraded". Gone once fixed, so a relapse reports again.
    public var storageProblems: Set<String>
    /// "package-id@version"
    public var knownPackageUpdates: Set<String>
    public var knownSystemVersion: String?
    public var runningContainers: Set<String>
    /// Failed containers that were already reported; cleared when they run again.
    public var failedContainers: Set<String>
    /// "task-id@time of the last run" of backups that were already reported.
    public var failedBackups: Set<String>
    /// Pool id → what was running at the last run.
    public var poolActivities: [String: StoragePoolInfo.Activity]
    public var upsOnBattery: Bool
    /// "certificate-id@expiry" of certificates that were already reported. A renewed one has a new expiry.
    public var expiringCertificates: Set<String>
    /// Newest installed kernel whose restart was already reported. Kept, so each kernel reports once.
    public var reportedKernel: String?
    /// IDs of the VMs and containers that ran, and when that was read.
    public var runningGuests: Set<String>
    public var guestsReadAt: Date?
    public var offlineNodes: Set<String>

    public init(
        storageProblems: Set<String> = [],
        knownPackageUpdates: Set<String> = [],
        knownSystemVersion: String? = nil,
        runningContainers: Set<String> = [],
        failedContainers: Set<String> = [],
        failedBackups: Set<String> = [],
        poolActivities: [String: StoragePoolInfo.Activity] = [:],
        upsOnBattery: Bool = false,
        expiringCertificates: Set<String> = [],
        reportedKernel: String? = nil,
        runningGuests: Set<String> = [],
        guestsReadAt: Date? = nil,
        offlineNodes: Set<String> = []
    ) {
        self.storageProblems = storageProblems
        self.knownPackageUpdates = knownPackageUpdates
        self.knownSystemVersion = knownSystemVersion
        self.runningContainers = runningContainers
        self.failedContainers = failedContainers
        self.failedBackups = failedBackups
        self.poolActivities = poolActivities
        self.upsOnBattery = upsOnBattery
        self.expiringCertificates = expiringCertificates
        self.reportedKernel = reportedKernel
        self.runningGuests = runningGuests
        self.guestsReadAt = guestsReadAt
        self.offlineNodes = offlineNodes
    }

    /// Guests that ran at the last look and are stopped now. One that is locked is in the middle of a backup or
    /// a migration and usually comes back.
    public func newlyStopped(_ guests: [VirtualGuest]) -> [VirtualGuest] {
        guests.filter { $0.status == .stopped && $0.lock == nil && runningGuests.contains($0.id) }
    }

    /// Every part is optional: a state saved by an older version keeps its baseline instead of being thrown away.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        storageProblems = try c.decodeIfPresent(Set<String>.self, forKey: .storageProblems) ?? []
        knownPackageUpdates = try c.decodeIfPresent(Set<String>.self, forKey: .knownPackageUpdates) ?? []
        knownSystemVersion = try c.decodeIfPresent(String.self, forKey: .knownSystemVersion)
        runningContainers = try c.decodeIfPresent(Set<String>.self, forKey: .runningContainers) ?? []
        failedContainers = try c.decodeIfPresent(Set<String>.self, forKey: .failedContainers) ?? []
        failedBackups = try c.decodeIfPresent(Set<String>.self, forKey: .failedBackups) ?? []
        poolActivities = try c.decodeIfPresent([String: StoragePoolInfo.Activity].self, forKey: .poolActivities) ?? [:]
        upsOnBattery = try c.decodeIfPresent(Bool.self, forKey: .upsOnBattery) ?? false
        expiringCertificates = try c.decodeIfPresent(Set<String>.self, forKey: .expiringCertificates) ?? []
        reportedKernel = try c.decodeIfPresent(String.self, forKey: .reportedKernel)
        runningGuests = try c.decodeIfPresent(Set<String>.self, forKey: .runningGuests) ?? []
        guestsReadAt = try c.decodeIfPresent(Date.self, forKey: .guestsReadAt)
        offlineNodes = try c.decodeIfPresent(Set<String>.self, forKey: .offlineNodes) ?? []
    }
}

public enum HealthEventDetector {
    /// Volumes above this fill level count as a storage problem, unless the user chose another level.
    public static let defaultVolumeFullThreshold = 0.9

    /// Compares what was just read with the previous run. An input that is `nil` was not read
    /// (missing package, failed call) and leaves its part of the state untouched.
    ///
    /// The first run (`previous == nil`) only reports storage problems: updates and containers
    /// need a baseline first, otherwise enabling the refresh would report everything at once.
    public static func evaluate(
        previous: HealthState?,
        snapshot: SystemSnapshot?,
        updates: [UpdateItem]?,
        containers: [ContainerItem]?,
        backups: [BackupTask]? = nil,
        ups: UPSInfo? = nil,
        certificates: [CertificateItem]? = nil,
        pendingRestart: PendingRestart? = nil,
        guests: [VirtualGuest]? = nil,
        explainedStops: Set<VirtualGuest.ID> = [],
        nodes: [ClusterNode]? = nil,
        volumeFullThreshold: Double = defaultVolumeFullThreshold,
        now: Date = .now
    ) -> (state: HealthState, events: [HealthEvent]) {
        var state = previous ?? HealthState()
        var events: [HealthEvent] = []
        let isFirstRun = previous == nil

        if let snapshot {
            var open: [String: HealthEvent.StorageProblem] = [:]
            for volume in snapshot.volumes {
                if volume.status.isProblem {
                    open["volume/\(volume.id)/\(volume.status.rawValue)"] = .volume(name: volume.name, status: volume.status)
                }
                if volume.usage > volumeFullThreshold {
                    open["volume/\(volume.id)/full"] = .volumeFull(name: volume.name, usage: volume.usage)
                }
            }
            for disk in snapshot.disks where disk.status.isProblem {
                open["disk/\(disk.id)/\(disk.status.rawValue)"] = .disk(name: disk.name, status: disk.status)
            }
            for pool in snapshot.pools ?? [] where pool.status.isProblem {
                open["pool/\(pool.id)/\(pool.status.rawValue)"] = .volume(name: pool.name, status: pool.status)
            }
            let new = open.filter { !state.storageProblems.contains($0.key) }
            if !new.isEmpty {
                events.append(.storageProblems(new.sorted { $0.key < $1.key }.map(\.value)))
            }
            state.storageProblems = Set(open.keys)
        }

        if let pools = snapshot?.pools {
            for pool in pools {
                let before = state.poolActivities[pool.id]
                if let before, before != pool.activity {
                    events.append(.poolActivity(name: pool.name, .finished(before, status: pool.status)))
                }
                if let activity = pool.activity, activity != before {
                    events.append(.poolActivity(name: pool.name, .started(activity)))
                }
            }
            state.poolActivities = pools.reduce(into: [:]) { $0[$1.id] = $1.activity }
        }

        if let ups, ups.power != .unknown {
            if ups.power.isOnBattery, !state.upsOnBattery {
                events.append(.upsOnBattery(name: ups.name, charge: ups.charge))
            } else if !ups.power.isOnBattery, state.upsOnBattery {
                events.append(.upsBackOnline(name: ups.name))
            }
            state.upsOnBattery = ups.power.isOnBattery
        }

        if let certificates {
            var reported: Set<String> = []
            for certificate in certificates where certificate.isInUse && certificate.expiresSoon(at: now) {
                guard let validUntil = certificate.validUntil else { continue }
                let key = "\(certificate.id)@\(Int(validUntil.timeIntervalSince1970))"
                reported.insert(key)
                if !state.expiringCertificates.contains(key) {
                    events.append(.certificateExpiring(name: certificate.name, validUntil: validUntil))
                }
            }
            state.expiringCertificates = reported
        }

        if let pendingRestart, pendingRestart.installed != state.reportedKernel {
            events.append(.restartPending(pendingRestart))
            state.reportedKernel = pendingRestart.installed
        }

        if let guests {
            for guest in state.newlyStopped(guests) where !explainedStops.contains(guest.id) {
                events.append(.guestStopped(name: guest.name, vmid: guest.vmid))
            }
            // Unknown (its node is offline) or locked: still counts as running until there is a clear answer.
            let undecided = guests.filter { $0.status == .unknown || ($0.status == .stopped && $0.lock != nil) }
            state.runningGuests = state.runningGuests.intersection(undecided.map(\.id)).union(guests.filter(\.status.isRunning).map(\.id))
            state.guestsReadAt = now
        }

        if let nodes {
            let offline = Set(nodes.filter { !$0.isOnline }.map(\.name))
            for name in offline.subtracting(state.offlineNodes).sorted() { events.append(.nodeOffline(name)) }
            for name in state.offlineNodes.subtracting(offline).sorted() where nodes.contains(where: { $0.name == name }) {
                events.append(.nodeOnline(name))
            }
            state.offlineNodes = offline
        }

        if let updates {
            var packages: [String: String] = [:]
            var systemVersion: String?
            for update in updates {
                switch update.kind {
                case .package(let id): packages["\(id)@\(update.availableVersion)"] = update.name
                case .system: systemVersion = update.availableVersion
                }
            }
            let new = packages.filter { !state.knownPackageUpdates.contains($0.key) }
            if !new.isEmpty, !isFirstRun {
                events.append(.packageUpdates(new.values.sorted()))
            }
            state.knownPackageUpdates = Set(packages.keys)

            if let systemVersion, systemVersion != state.knownSystemVersion, !isFirstRun {
                events.append(.systemUpdate(version: systemVersion))
            }
            // Keep the version after it was installed: the same version never reports twice.
            if let systemVersion { state.knownSystemVersion = systemVersion }
        }

        if let containers {
            var failed = state.failedContainers.intersection(containers.map(\.name))
            for container in containers.sorted(by: { $0.name < $1.name }) {
                if container.status.isRunning {
                    failed.remove(container.name)
                } else if container.hasFailed, state.runningContainers.contains(container.name), !failed.contains(container.name) {
                    failed.insert(container.name)
                    events.append(.containerFailed(name: container.name, exitCode: container.exitCode ?? 0))
                }
            }
            state.failedContainers = failed
            state.runningContainers = Set(containers.filter(\.status.isRunning).map(\.name))
        }

        if let backups {
            var failed: Set<String> = []
            for task in backups.sorted(by: { $0.name < $1.name }) where task.needsAttention {
                let key = "\(task.id)@\(task.lastBackup.map { String(Int($0.timeIntervalSince1970)) } ?? "-")"
                failed.insert(key)
                if !state.failedBackups.contains(key) {
                    events.append(.backupFailed(task: task.name, partial: task.lastResult == .partial))
                }
            }
            state.failedBackups = failed
        }

        return (state, events)
    }
}
