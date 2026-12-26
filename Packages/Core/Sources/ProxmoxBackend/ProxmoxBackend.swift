import Foundation
import Domain
import Networking

/// `ServerBackend` adapter for Proxmox VE 8. Translates the REST API into domain models;
/// nothing outside this module knows about Proxmox.
///
/// Sign-in: password (+ TOTP), API token, or OpenID Connect through the app's browser. Host updates
/// are listed and refreshed (`apt update`), but installing them is not offered by the Proxmox API.
public actor ProxmoxBackend: ProxmoxHost {
    public nonisolated let serverID: ServerID
    public nonisolated let events: AsyncStream<BackendEvent>
    private let connection: PVEConnection
    private var denied: Set<WriteAction> = [.packageUpdate, .systemUpdate]
    /// Commands of backup tasks by task ID. They never change, so each log is read once.
    private var commands: [String: VzdumpCommand] = [:]
    /// Backup tasks started here: task ID → job ID.
    private var startedRuns: [String: String] = [:]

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

    /// Everything a Proxmox host offers in this app. Fixed: the API has no feature catalog.
    public static let capabilitySet: Set<Capability> = [.dashboard, .vms, .guestSnapshots, .guestBackups, .guestConsole, .backup, .backupLogs, .logs, .settings, .power]

    public func capabilities() async -> Set<Capability> {
        await connection.state.isConnected ? Self.capabilitySet : []
    }

    public func setInteractiveSignIn(_ allowed: Bool) async {
        await connection.setInteractiveSignIn(allowed)
    }

    public func connect(otp: String?) async throws {
        try await connection.connect(otp: otp)
    }

    public func disconnect() async {
        await connection.disconnect()
    }

    public func trustCertificate(_ certificate: CertificateInfo) async {
        await connection.trust(certificate)
    }

    public func availableRealms() async throws -> [(realm: String, type: String, comment: String?)] {
        do {
            return try await connection.realms().map { ($0.realm, $0.type ?? "", $0.comment) }
        } catch {
            throw PVEError.backendError(from: error)
        }
    }

    public func createAPIToken(name: String) async throws -> (tokenID: String, secret: String) {
        do {
            let token = try await connection.createAPIToken(name: name)
            await connection.useAPIToken(token.tokenID)
            return token
        } catch {
            throw PVEError.backendError(from: error)
        }
    }

    // MARK: Dashboard

    public func systemSnapshot() async throws -> SystemSnapshot {
        try await read {
            let node = try await self.connection.node()
            async let status = try? self.connection.call(PVEEndpoints.Node.status(node))
            async let storages = try? self.connection.call(PVEEndpoints.Node.storage(node))
            async let disks = try? self.connection.call(PVEEndpoints.Node.disks(node))
            async let rrd = try? self.connection.call(PVEEndpoints.Node.rrd(node))
            async let version = try? self.connection.call(PVEEndpoints.version)
            let resolved = await (status, storages, disks, rrd, version)
            guard resolved.0 != nil else { throw PVEError.auth(.invalidResponse) }
            return PVEMapping.snapshot(node: node, version: resolved.4, status: resolved.0, storages: resolved.1 ?? [], disks: resolved.2 ?? [], rrd: resolved.3 ?? [])
        }
    }

    // MARK: Updates (host packages)

    public func updates() async throws -> [UpdateItem] {
        try await read {
            let node = try await self.connection.node()
            return PVEMapping.updates(try await self.connection.call(PVEEndpoints.Apt.updates(node)), serverID: self.serverID)
        }
    }

    public func pendingRestart() async throws -> PendingRestart? {
        try await read {
            let node = try await self.connection.node()
            return PVEMapping.pendingRestart(try await self.connection.call(PVEEndpoints.Apt.versions(node)))
        }
    }

    /// `apt update` on the host, then waits for it to finish.
    public func refreshUpdateCatalog() async throws {
        try await write(.refreshCatalog) {
            let node = try await self.connection.node()
            let upid = try await self.connection.call(PVEEndpoints.Apt.refresh(node))
            try await self.connection.waitForTask(upid) { _ in }
        }
    }

    // MARK: Logs

    public func logs(_ query: LogQuery) async throws -> LogPage {
        try await read {
            switch query.source {
            case .backup, .tasks:
                return try await self.taskList(query)
            case .system, .connection:
                let node = try await self.connection.node()
                let service = query.source == .connection ? "pvedaemon" : nil
                let result = try await self.connection.callWithTotal(
                    PVEEndpoints.Node.syslog(node, start: query.offset, limit: query.limit, since: query.from, until: query.to, service: service)
                )
                return PVEMapping.logPage(result.value, total: result.total, query: query, onlyAuthentication: query.source == .connection)
            }
        }
    }

    /// The task lists of all nodes that answer, as one, newest first. Every node keeps its own.
    private func taskList(_ query: LogQuery) async throws -> LogPage {
        let nodes = try await onlineNodes()
        let end = query.offset + query.limit
        async let guests = try? connection.call(PVEEndpoints.Cluster.guests)
        let lists = await perNode(nodes) {
            PVEEndpoints.Node.tasks(
                $0, type: query.source == .backup ? "vzdump" : nil, guest: query.guest, onlyProblems: !query.levels.contains(.info),
                since: query.from, until: query.to, limit: end
            )
        }
        // One answer is enough: another node may be busy or shutting down.
        let answers = lists.values.compactMap { try? $0.get() }
        if answers.isEmpty, case .failure(let error)? = lists.values.first { throw error }
        let all = answers.joined().sorted { ($0.starttime ?? 0) > ($1.starttime ?? 0) }
        let names = Dictionary((await guests ?? []).compactMap { guest in guest.vmid.flatMap { id in guest.name.map { (id, $0) } } }, uniquingKeysWith: { first, _ in first })
        return PVEMapping.taskLog(Array(all.dropFirst(query.offset).prefix(query.limit)), names: names, showsNode: nodes.count > 1, hasMore: all.count > end, query: query)
    }

    /// Asks several nodes at the same time.
    private func perNode<R: Decodable & Sendable>(_ nodes: [String], _ endpoint: (String) -> PVEEndpoint<R>) async -> [String: Result<R, any Error>] {
        await withTaskGroup(of: (String, Result<R, any Error>).self) { group in
            for node in nodes {
                let endpoint = endpoint(node), connection = connection
                group.addTask {
                    do { return (node, .success(try await connection.call(endpoint))) } catch { return (node, .failure(error)) }
                }
            }
            var answers: [String: Result<R, any Error>] = [:]
            for await (node, answer) in group { answers[node] = answer }
            return answers
        }
    }

    public func taskLog(_ id: String, from line: Int?, limit: Int) async throws -> TaskLogPage {
        try await read { try await self.connection.taskLog(id, node: try self.node(of: id), from: line, limit: limit) }
    }

    /// Everyone may stop their own tasks, others need `Sys.Modify`: a 403 says nothing about the next task.
    public func stopTask(_ id: String) async throws {
        try await write(nil) { _ = try await self.connection.call(PVEEndpoints.Node.stopTask(try self.node(of: id), upid: id)) }
    }

    private func node(of upid: String) throws -> String {
        guard upid.hasPrefix("UPID:"), let node = PVEUPID(upid).node else { throw PVEError.auth(.notSupported) }
        return node
    }

    // MARK: Virtual machines and containers

    public func guests() async throws -> [VirtualGuest] {
        try await read { PVEMapping.guests(try await self.connection.call(PVEEndpoints.Cluster.guests)) }
    }

    public func perform(_ action: GuestAction, guest: VirtualGuest, progress: @escaping ProgressHandler) async throws {
        try await write(.guestControl) {
            let upid = try await self.connection.call(PVEEndpoints.Guest.action(guest, action))
            try await self.connection.waitForTask(upid, progress: progress)
            progress(1)
        }
    }

    // MARK: Snapshots

    public func snapshots(of guest: VirtualGuest) async throws -> [GuestSnapshot] {
        try await read { PVEMapping.snapshots(try await self.connection.call(PVEEndpoints.Guest.snapshots(guest))) }
    }

    public func createSnapshot(of guest: VirtualGuest, name: String, description: String, includeMemory: Bool, progress: @escaping ProgressHandler) async throws {
        guard GuestSnapshotName.isValid(name) else { throw BackendError.operationFailed(String(localized: "Snapshot names start with a letter and use only letters, digits, “_” and “-” (2 to 40 characters).")) }
        try await snapshotTask(PVEEndpoints.Guest.createSnapshot(guest, name: name, description: description, includeMemory: includeMemory), progress: progress)
    }

    public func rollback(_ guest: VirtualGuest, to snapshot: String, progress: @escaping ProgressHandler) async throws {
        try await snapshotTask(PVEEndpoints.Guest.rollback(guest, snapshot: snapshot), progress: progress)
    }

    public func deleteSnapshot(_ snapshot: String, of guest: VirtualGuest, progress: @escaping ProgressHandler) async throws {
        try await snapshotTask(PVEEndpoints.Guest.deleteSnapshot(guest, snapshot: snapshot), progress: progress)
    }

    public func updateMethod(for guest: VirtualGuest) async throws -> GuestUpdateMethod? {
        guard guest.kind == .container else { return nil }
        return try await read {
            let config = try await self.connection.call(PVEEndpoints.Guest.containerConfig(guest))
            return GuestUpdateMethod(tags: guest.tags, notes: config.description, osType: config.ostype)
        }
    }

    public func openConsole(of guest: VirtualGuest, columns: Int, rows: Int) async throws -> any ConsoleSession {
        guard guest.kind == .container else { throw BackendError.notSupported }
        return try await read {
            let access: ConsoleAccessDTO
            do {
                access = try await self.connection.call(PVEEndpoints.Guest.openConsole(guest))
            } catch PVEError.permissionDenied {
                throw PVEError.taskFailed(String(localized: "Your account needs the privilege VM.Console on this container."))
            }
            let socket = try await self.connection.openSocket(
                PVEEndpoints.Guest.consoleSocketPath(guest), params: ["port": access.port.stringValue, "vncticket": access.ticket]
            )
            return try await PVEConsole.open(socket, user: access.user, ticket: access.ticket, columns: columns, rows: rows)
        }
    }

    private func snapshotTask(_ endpoint: PVEEndpoint<PVEUPID>, progress: @escaping ProgressHandler) async throws {
        try await write(.guestSnapshot) {
            let upid = try await self.connection.call(endpoint)
            try await self.connection.waitForTask(upid, progress: progress)
            progress(1)
        }
    }

    // MARK: Backups of one guest

    public func backups(of guest: VirtualGuest) async throws -> GuestBackupOverview {
        try await read {
            async let runs = try? self.connection.call(PVEEndpoints.Node.tasks(guest.node, type: "vzdump", guest: guest.vmid, limit: 1))
            let storages = try await self.connection.call(PVEEndpoints.Node.storage(guest.node)).filter(\.holdsBackups)
            let reachable = storages.filter { $0.active?.boolValue ?? true }
            let connection = self.connection
            let lists = await withTaskGroup(of: (String, [ContentDTO]?).self) { group in
                for storage in reachable {
                    group.addTask {
                        (storage.storage, try? await connection.call(PVEEndpoints.Node.backupContent(guest.node, storage: storage.storage, guest: guest.vmid)))
                    }
                }
                var answers: [String: [ContentDTO]] = [:]
                for await (storage, list) in group { answers[storage] = list }
                return answers
            }
            return GuestBackupOverview(
                backups: lists.flatMap { PVEMapping.guestBackups($1, storage: $0) }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) },
                storages: reachable.map(PVEMapping.backupStorage),
                unreadableStorages: storages.map(\.storage).filter { lists[$0] == nil }.sorted(),
                lastRun: (await runs)?.first.flatMap(PVEMapping.backupRun)
            )
        }
    }

    /// Rights depend on the storage (`Datastore.AllocateSpace`) and the guest (`VM.Backup`).
    public func backUp(_ guest: VirtualGuest, options: GuestBackupOptions) async throws {
        try await write(nil) {
            let task = try await self.connection.call(PVEEndpoints.Node.vzdump(guest.node, params: PVEMapping.vzdumpParameters(guest, options)))
            // Proxmox answers "OK" and does nothing when the guest is on another node by now.
            guard task.value.hasPrefix("UPID:") else {
                throw PVEError.taskFailed(String(localized: "“\(guest.name)” is no longer on “\(guest.node)”. Reload the list and try again."))
            }
        }
    }

    // MARK: Cluster

    public func clusterNodes() async throws -> [ClusterNode] {
        try await read {
            try await self.connection.call(PVEEndpoints.Cluster.nodes).map { ClusterNode(name: $0.node, isOnline: $0.status != "offline") }
        }
    }

    public func explainedStops(of guests: [VirtualGuest], since: Date) async throws -> Set<VirtualGuest.ID> {
        try await read {
            var explained: Set<VirtualGuest.ID> = []
            for guest in guests {
                let tasks = try await self.connection.call(PVEEndpoints.Node.tasks(guest.node, guest: guest.vmid, since: since, limit: 50))
                if tasks.contains(where: { PVEMapping.explainsStop($0.type ?? "") }) { explained.insert(guest.id) }
            }
            return explained
        }
    }

    public func hostNode() async -> String? {
        try? await connection.node()
    }

    public func guestAddresses(_ guest: VirtualGuest) async throws -> [String] {
        try await read {
            switch guest.kind {
            case .virtualMachine:
                // Without a running guest agent Proxmox answers 500 "No QEMU guest agent configured".
                let agent = try? await self.connection.call(PVEEndpoints.Guest.agentInterfaces(guest))
                return PVEMapping.addresses(agent: agent, container: nil)
            case .container:
                let interfaces = try? await self.connection.call(PVEEndpoints.Guest.containerInterfaces(guest))
                return PVEMapping.addresses(agent: nil, container: interfaces)
            }
        }
    }

    // MARK: Writes

    public func deniedActions() async -> Set<WriteAction> {
        denied
    }

    // MARK: Control Panel (only power)

    public func perform(_ action: PowerAction, progress: @escaping ProgressHandler) async throws {
        try await write(.power) {
            let node = try await self.connection.node()
            _ = try await self.connection.call(PVEEndpoints.Node.power(node, action))
            progress(nil)
            switch action {
            case .restart:
                try await self.connection.awaitReboot()
            case .shutDown:
                await self.connection.markShutDown()
            }
            progress(1)
        }
    }

    public func reachedAddress() async -> ServerAddress? { await connection.activeAddress }

    public func signedInUser() async -> String {
        await connection.username
    }

    // MARK: Backups (vzdump jobs)

    public func backupTasks() async throws -> [BackupTask] {
        try await read {
            let jobs = try await self.connection.call(PVEEndpoints.Cluster.backupJobs)
            guard !jobs.isEmpty else { return [] }
            let tasks = try await self.vzdumpTasks()
            let owners = await self.owners(of: tasks, jobs: jobs)
            var archives: [ContentDTO] = []
            let localNode = try await self.connection.node()
            for storage in Set(jobs.compactMap(\.storage)) {
                archives += (try? await self.connection.call(PVEEndpoints.Node.backupContent(localNode, storage: storage))) ?? []
            }
            return PVEMapping.backupTasks(jobs: jobs, tasks: tasks, owners: owners, archives: archives)
        }
    }

    /// The newest backup tasks of all nodes that answer, newest first.
    private func vzdumpTasks() async throws -> [TaskListEntryDTO] {
        let lists = await perNode(try await onlineNodes()) { PVEEndpoints.Node.tasks($0, type: "vzdump", limit: 50) }
        return lists.values.compactMap { try? $0.get() }.joined().sorted { ($0.starttime ?? 0) > ($1.starttime ?? 0) }
    }

    /// Task ID → ID of the job it belongs to. Tasks of no job, such as a backup of a single guest, are left out.
    private func owners(of tasks: [TaskListEntryDTO], jobs: [BackupJobDTO]) async -> [String: String] {
        let recent = tasks.prefix(32)
        let connection = connection
        await withTaskGroup(of: (String, VzdumpCommand?).self) { group in
            for task in recent {
                guard let upid = task.upid, let node = task.node ?? PVEUPID(upid).node, startedRuns[upid] == nil, commands[upid] == nil else { continue }
                group.addTask {
                    let lines = try? await connection.call(PVEEndpoints.Node.taskLog(node, upid: upid, start: 0, limit: 10))
                    return (upid, VzdumpCommand(log: (lines ?? []).compactMap(\.t)))
                }
            }
            for await (upid, command) in group { commands[upid] = command }
        }
        var owners: [String: String] = [:]
        for task in recent {
            guard let upid = task.upid else { continue }
            owners[upid] = startedRuns[upid] ?? commands[upid]?.job(in: jobs, node: task.node)?.id
        }
        return owners
    }

    /// Start: runs the job's settings through `vzdump` on its node (or this one). Cancel: stops the running
    /// tasks of this job, and only those. Both return once Proxmox accepted the request.
    public func perform(_ control: BackupControl, backup id: String) async throws {
        try await write(.backupControl) {
            switch control {
            case .start:
                let job = try await self.connection.call(PVEEndpoints.Cluster.backupJob(id))
                // Each node only backs up its own guests, so a job for all nodes has to start on every one of them.
                let nodes = if let node = job.node { [node] } else { try await self.onlineNodes() }
                var hasStarted = false
                for node in nodes {
                    let task = try await self.connection.call(PVEEndpoints.Node.vzdump(node, params: job.replayParameters))
                    // "OK" from a node that has none of the guests.
                    guard task.value.hasPrefix("UPID:") else { continue }
                    self.startedRuns[task.value] = id
                    hasStarted = true
                }
                if !hasStarted { throw PVEError.taskFailed(String(localized: "None of the guests of this job is on a node that is online.")) }
            case .cancel:
                let running = try await self.vzdumpTasks().filter(\.isRunning)
                let owners = await self.owners(of: running, jobs: try await self.connection.call(PVEEndpoints.Cluster.backupJobs))
                let own = running.compactMap(\.upid).filter { owners[$0] == id }
                if own.isEmpty { throw PVEError.taskFailed(String(localized: "This backup is no longer running.")) }
                for upid in own {
                    _ = try await self.connection.call(PVEEndpoints.Node.stopTask(try self.node(of: upid), upid: upid))
                }
            }
        }
    }

    private func onlineNodes() async throws -> [String] {
        let nodes = (try? await connection.call(PVEEndpoints.Cluster.nodes)) ?? []
        let online = nodes.filter { $0.status == "online" || $0.status == nil }.map(\.node)
        if online.isEmpty { return [try await connection.node()] }
        return online
    }

    // MARK: Helpers

    private func read<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            throw PVEError.backendError(from: error)
        }
    }

    /// Maps errors and remembers 403 so the UI can hide the action for this host. `nil`: the rights differ from guest
    /// to guest or task to task, so a 403 says nothing about the next one.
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
