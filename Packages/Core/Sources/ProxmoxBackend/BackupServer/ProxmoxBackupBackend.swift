import Foundation
import Domain
import Networking

/// `ServerBackend` adapter for Proxmox Backup Server. Same sign-in and conventions as Proxmox VE, different content:
/// datastores with their backups, and the jobs that check, prune, copy and clean them.
///
/// Only single backups can be deleted. Whole groups and datastores are left to the web interface on purpose.
public actor ProxmoxBackupBackend: ProxmoxHost {
    public nonisolated let serverID: ServerID
    public nonisolated let events: AsyncStream<BackendEvent>
    private let connection: PVEConnection
    private var denied: Set<WriteAction> = [.packageUpdate, .systemUpdate]
    /// Listing the drives runs a SMART query on each, which can wake a sleeping one. So once an hour, not every refresh.
    private var disks: (list: [PBSDiskDTO], read: Date)?

    public init(
        profile: ServerProfile,
        credentials: any CredentialProvider,
        deviceName: String,
        openID: (any OpenIDAuthorizer)? = nil,
        transport: (any HTTPTransport)? = nil
    ) {
        self.init(profile: profile, credentials: credentials, deviceName: deviceName, openID: openID, transport: transport, policy: .standard)
    }

    init(
        profile: ServerProfile,
        credentials: any CredentialProvider,
        deviceName: String,
        openID: (any OpenIDAuthorizer)?,
        transport: (any HTTPTransport)?,
        policy: PVEConnection.Policy
    ) {
        serverID = profile.id
        let (stream, continuation) = AsyncStream.makeStream(of: BackendEvent.self)
        events = stream
        connection = PVEConnection(
            profile: profile,
            transport: transport ?? PinnedTransport(pinnedSPKI: profile.pinnedSPKI, trustedName: profile.trustedCertificateName),
            credentials: credentials,
            deviceName: deviceName,
            openID: openID,
            events: continuation,
            policy: policy
        )
    }

    public static let capabilitySet: Set<Capability> = [.dashboard, .datastores, .backup, .backupLogs, .logs, .settings, .power]

    public func capabilities() async -> Set<Capability> {
        await connection.state.isConnected ? Self.capabilitySet : []
    }

    // MARK: Sign-in

    public func setInteractiveSignIn(_ allowed: Bool) async { await connection.setInteractiveSignIn(allowed) }
    public func connect(otp: String?) async throws { try await connection.connect(otp: otp) }
    public func disconnect() async { await connection.disconnect() }
    public func trustCertificate(_ certificate: CertificateInfo) async { await connection.trust(certificate) }
    public func signedInUser() async -> String { await connection.username }
    public func reachedAddress() async -> ServerAddress? { await connection.activeAddress }
    public func deniedActions() async -> Set<WriteAction> { denied }

    public func availableRealms() async throws -> [(realm: String, type: String, comment: String?)] {
        try await read { try await self.connection.realms().map { ($0.realm, $0.type ?? "", $0.comment) } }
    }

    public func createAPIToken(name: String) async throws -> (tokenID: String, secret: String) {
        try await read {
            let token = try await self.connection.createAPIToken(name: name)
            await self.connection.useAPIToken(token.tokenID)
            return token
        }
    }

    // MARK: Dashboard

    /// An account that may only see datastores gets no host data; one that may only see the host gets no datastores.
    public func systemSnapshot() async throws -> SystemSnapshot {
        try await read {
            async let version = try? self.connection.call(PVEEndpoints.version)
            async let stores = try? self.datastores()
            async let rrd = try? self.connection.call(PBSEndpoints.rrd)
            async let drives = self.drives()
            let status: PBSStatusDTO?
            var failure: (any Error)?
            do {
                status = try await self.connection.call(PBSEndpoints.status)
            } catch {
                status = nil
                failure = error
            }
            let datastores = await stores ?? []
            if let failure, datastores.isEmpty { throw failure }
            return PBSMapping.snapshot(version: await version, status: status, datastores: datastores, disks: await drives, rrd: await rrd ?? [])
        }
    }

    private func drives() async -> [PBSDiskDTO] {
        if let disks, Date.now.timeIntervalSince(disks.read) < 3600 { return disks.list }
        guard let list = try? await connection.call(PBSEndpoints.disks) else { return disks?.list ?? [] }
        disks = (list, .now)
        return list
    }

    // MARK: Datastores

    public func datastores() async throws -> [Datastore] {
        try await read {
            async let details = try? self.connection.call(PBSEndpoints.datastores)
            let usage = try await self.connection.call(PBSEndpoints.usage)
            return PBSMapping.datastores(usage, details: await details ?? [])
        }
    }

    public func namespaces(in store: String) async throws -> [String] {
        try await read { try await self.connection.call(PBSEndpoints.namespaces(store)).map(\.ns).sorted() }
    }

    public func backupGroups(in store: String, namespace: String) async throws -> [BackupGroup] {
        try await read {
            PBSMapping.groups(try await self.connection.call(PBSEndpoints.groups(store, namespace: namespace)), store: store, namespace: namespace)
        }
    }

    public func backupSnapshots(of group: BackupGroup) async throws -> [BackupSnapshot] {
        try await read { PBSMapping.snapshots(try await self.connection.call(PBSEndpoints.snapshots(group))) }
    }

    public func verify(_ group: BackupGroup, snapshot: BackupSnapshot?) async throws {
        try await write(nil) { _ = try await self.connection.call(PBSEndpoints.verify(group, snapshot: snapshot)) }
    }

    public func setProtection(_ isProtected: Bool, of snapshot: BackupSnapshot, in group: BackupGroup) async throws {
        try await write(nil) { _ = try await self.connection.call(PBSEndpoints.setProtection(isProtected, group, snapshot)) }
    }

    public func comment(of snapshot: BackupSnapshot, in group: BackupGroup) async throws -> String {
        try await read { try await self.connection.call(PBSEndpoints.notes(group, snapshot)) }
    }

    public func setComment(_ comment: String, of snapshot: BackupSnapshot, in group: BackupGroup) async throws {
        try await write(nil) { _ = try await self.connection.call(PBSEndpoints.setNotes(comment, group, snapshot)) }
    }

    public func delete(_ snapshot: BackupSnapshot, in group: BackupGroup) async throws {
        try await write(nil) { _ = try await self.connection.call(PBSEndpoints.delete(group, snapshot)) }
    }

    // MARK: Jobs

    public func backupTasks() async throws -> [BackupTask] {
        try await read {
            let (jobs, running) = try await self.jobs()
            let collecting = Dictionary(running.compactMap { task in task.id.flatMap { id in task.upid.map { (id, $0) } } }) { first, _ in first }
            return jobs.compactMap { PBSMapping.task($0.kind, $0.job, collecting: collecting) }
        }
    }

    /// All jobs, plus the garbage collections that are running.
    private func jobs() async throws -> (jobs: [(kind: PBSJobKind, job: PBSJobDTO)], running: [PBSTaskDTO]) {
        async let verify = connection.call(PBSEndpoints.jobs(.verify))
        async let prune = connection.call(PBSEndpoints.jobs(.prune))
        async let pull = connection.call(PBSEndpoints.jobs(.sync))
        // Both came later than the rest: a server without them answers with an error.
        async let push = try? connection.call(PBSEndpoints.pushJobs)
        async let collections = try? connection.call(PBSEndpoints.jobs(.gc))
        async let running = try? connection.call(PBSEndpoints.runningCollections)

        var sync = try await pull
        let known = Set(sync.compactMap(\.id))
        sync += (await push ?? []).filter { $0.id.map { !known.contains($0) } ?? false }
        let lists: [(PBSJobKind, [PBSJobDTO])] = [(.verify, try await verify), (.prune, try await prune), (.gc, await collections ?? []), (.sync, sync)]
        return (lists.flatMap { kind, jobs in jobs.map { (kind, $0) } }, await running ?? [])
    }

    /// Both return once the server accepted the request.
    public func perform(_ control: BackupControl, backup id: String) async throws {
        try await write(.backupControl) {
            guard let target = PBSJobID(id) else { throw PVEError.auth(.notSupported) }
            switch control {
            case .start:
                _ = try await self.connection.call(PBSEndpoints.run(target))
            case .cancel:
                let (jobs, running) = try await self.jobs()
                let upid = target.kind == .gc
                    ? running.first { $0.id == target.name }?.upid
                    : jobs.first { $0.kind == target.kind && $0.job.id == target.name && $0.job.lastState == nil }?.job.lastUPID
                // Nothing to stop when it has finished in the meantime.
                guard let upid else { return }
                _ = try await self.connection.call(PVEEndpoints.Node.stopTask(PBSEndpoints.node, upid: upid))
            }
        }
    }

    // MARK: Updates

    public func updates() async throws -> [UpdateItem] {
        try await read { PVEMapping.updates(try await self.connection.call(PVEEndpoints.Apt.updates(PBSEndpoints.node)), serverID: self.serverID) }
    }

    public func pendingRestart() async throws -> PendingRestart? {
        try await read { PVEMapping.pendingRestart(try await self.connection.call(PVEEndpoints.Apt.versions(PBSEndpoints.node))) }
    }

    /// `apt update` on the host, then waits for it to finish.
    public func refreshUpdateCatalog() async throws {
        try await write(.refreshCatalog) {
            let upid = try await self.connection.call(PVEEndpoints.Apt.refresh(PBSEndpoints.node))
            try await self.connection.waitForTask(upid) { _ in }
        }
    }

    // MARK: Logs

    public func logs(_ query: LogQuery) async throws -> LogPage {
        try await read {
            switch query.source {
            case .backup:
                PBSMapping.taskLog(try await self.connection.call(PBSEndpoints.tasks(start: query.offset, limit: query.limit)), query: query)
            case .system, .connection:
                try await self.journal(query)
            }
        }
    }

    public func taskLog(_ id: String, from line: Int?, limit: Int) async throws -> TaskLogPage {
        try await read {
            // Asked first: a task that ends in between only means one more look, not a missing last line.
            let status = try? await self.connection.call(PVEEndpoints.Node.taskStatus(PBSEndpoints.node, upid: id))
            var start = line ?? 1
            if line == nil {
                let total = try await self.connection.callWithTotal(PBSEndpoints.taskLog(id, start: 1, limit: 1)).total ?? 0
                start = max(1, total - limit + 1)
            }
            let (list, total) = try await self.connection.callWithTotal(PBSEndpoints.taskLog(id, start: start, limit: limit))
            let lines = list.enumerated().map { TaskLogPage.Line(id: $1.n ?? start + $0, raw: $1.t ?? "") }
            return TaskLogPage(lines: lines, total: total ?? lines.last?.id ?? 0, isRunning: status.map { !$0.isFinished } ?? false)
        }
    }

    /// The API numbers the lines from the oldest one on, so the newest page needs their count first. After that, the
    /// offset is the number of older lines that are left; new lines at the end do not move it.
    private func journal(_ query: LogQuery) async throws -> LogPage {
        // Sign-ins are written by proxmox-backup and proxmox-backup-proxy; journalctl takes a pattern.
        let service = query.source == .connection ? "proxmox-backup*" : nil
        func lines(from start: Int, limit: Int) async throws -> (value: [SyslogLineDTO], total: Int?) {
            try await self.connection.callWithTotal(
                PVEEndpoints.Node.syslog(PBSEndpoints.node, start: start, limit: limit, since: query.from, until: query.to, service: service)
            )
        }
        var remaining = query.offset
        if remaining == 0 { remaining = try await lines(from: 0, limit: 0).total ?? 0 }
        guard remaining > 0 else { return LogPage(entries: [], total: 0, nextOffset: nil) }
        let start = max(1, remaining - query.limit + 1)
        // An empty log comes as one line, "no content".
        let page = try await lines(from: start, limit: remaining - start + 1).value.filter { $0.t != "no content" }
        let mapped = PVEMapping.logPage(page.reversed(), total: nil, query: query, onlyAuthentication: query.source == .connection)
        return LogPage(entries: mapped.entries, total: remaining, nextOffset: start > 1 ? start - 1 : nil)
    }

    // MARK: Host

    public func perform(_ action: PowerAction, progress: @escaping ProgressHandler) async throws {
        try await write(.power) {
            _ = try await self.connection.call(PVEEndpoints.Node.power(PBSEndpoints.node, action))
            progress(nil)
            switch action {
            case .restart: try await self.connection.awaitReboot()
            case .shutDown: await self.connection.markShutDown()
            }
            progress(1)
        }
    }

    public func guests() async throws -> [VirtualGuest] { throw BackendError.notSupported }
    public func perform(_ action: GuestAction, guest: VirtualGuest, progress: @escaping ProgressHandler) async throws { throw BackendError.notSupported }
    public func guestAddresses(_ guest: VirtualGuest) async throws -> [String] { throw BackendError.notSupported }

    // MARK: Helpers

    private func read<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            throw PVEError.backendError(from: error)
        }
    }

    /// Maps errors and remembers 403 so the UI can hide the action for this host. `nil`: rights differ between
    /// datastores and owners, so a 403 says nothing about the next backup.
    private func write(_ action: WriteAction?, _ body: () async throws -> Void) async throws {
        do {
            try await body()
        } catch PVEError.permissionDenied {
            if let action { denied.insert(action) }
            throw BackendError.actionNotPermitted
        } catch {
            throw PVEError.backendError(from: error)
        }
    }
}
