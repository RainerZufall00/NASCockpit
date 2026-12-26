import Foundation
import Testing
import Domain
@testable import DemoBackend

@Suite("Demo backend")
struct MockBackendTests {
    @Test func offlineDemoServerFails() async {
        let spec = DemoData.spec(for: DemoData.backupID)!
        let backend = MockBackend(spec: spec, latency: .zero)
        await #expect(throws: BackendError.unreachable) { try await backend.connect(otp: nil) }
    }

    @Test func requiresConnection() async {
        let backend = MockBackend(spec: DemoData.servers[0], latency: .zero)
        await #expect(throws: BackendError.notConnected) { try await backend.systemSnapshot() }
    }

    @Test func updatesIncludeDSMWhenAvailable() async throws {
        let backend = MockBackend(spec: DemoData.spec(for: DemoData.officeID)!, latency: .zero, startConnected: true)
        let updates = try await backend.updates()
        #expect(updates.first?.isSystemUpdate == true)
        #expect(updates.count == 4)
    }

    @Test func logsPaginateAndFilter() async throws {
        let backend = MockBackend.preview()
        let first = try await backend.logs(LogQuery(offset: 0, limit: 50))
        #expect(first.entries.count == 50)
        #expect(first.nextOffset == 50)

        let errors = try await backend.logs(LogQuery(offset: 0, limit: 500, levels: [.error]))
        #expect(errors.entries.allSatisfy { $0.level == .error })
        #expect(!errors.entries.isEmpty)

        let search = try await backend.logs(LogQuery(keyword: "hyper backup"))
        #expect(search.entries.allSatisfy { $0.message.localizedCaseInsensitiveContains("hyper backup") })
    }

    @Test func snapshotValuesStayInRange() async throws {
        let snapshot = try await MockBackend.preview().systemSnapshot()
        let cpu = try #require(snapshot.cpuLoad)
        let memory = try #require(snapshot.memoryUsage)
        #expect((0...1).contains(cpu))
        #expect((0...1).contains(memory))
    }

    // MARK: Phase 2 writes

    private func office() -> MockBackend {
        MockBackend(spec: DemoData.spec(for: DemoData.officeID)!, latency: .zero, startConnected: true, actionDuration: 0)
    }

    @Test func packageUpdateClearsTheUpdate() async throws {
        let backend = office()
        try await backend.installPackageUpdate("SynologyDrive") { _ in }
        let drive = try #require(try await backend.installedPackages().first { $0.id == "SynologyDrive" })
        #expect(drive.version == "3.5.1-26102")
        #expect(!drive.hasUpdate)
        #expect(try await backend.updates().count == 3)
    }

    @Test func systemUpdateRestartsAndReconnects() async throws {
        let backend = office()
        let events = backend.events
        let collector = Task {
            var states: [ConnectionState] = []
            for await event in events {
                if case .state(let state) = event { states.append(state) }
                if states.last == .connected { break }
            }
            return states
        }
        try await backend.installSystemUpdate { _ in }
        #expect(await collector.value == [.rebooting, .connected])
        #expect(try await backend.updates().contains { $0.isSystemUpdate } == false)
        #expect(try await backend.systemSnapshot().osVersion == "DSM 7.2.2-72806 Update 3")
    }

    @Test func containerAndProjectActionsChangeState() async throws {
        let backend = MockBackend(spec: DemoData.servers[0], latency: .zero, startConnected: true, actionDuration: 0)
        #expect(try await backend.composeProjects().first?.status == .partial)

        try await backend.perform(.start, project: "smarthome")
        #expect(try await backend.composeProjects().first?.status == .running)

        try await backend.perform(.stop, container: "jellyfin")
        let jellyfin = try #require(try await backend.containers().first { $0.name == "jellyfin" })
        #expect(!jellyfin.status.isRunning)
        #expect(!jellyfin.hasFailed)
    }

    @Test func failedContainerLogShowsError() async throws {
        let backend = MockBackend(spec: DemoData.servers[0], latency: .zero, startConnected: true)
        let lines = try await backend.containerLogs("zigbee2mqtt", limit: 50)
        #expect(lines.first?.stream == "stderr")
    }

    @Test func moveCarriesSubfoldersAndCopyKeepsSource() async throws {
        let backend = MockBackend(spec: DemoData.servers[0], latency: .zero, startConnected: true, actionDuration: 0)
        try await backend.transfer("/photo/2025", to: "/home/Archive", mode: .move) { _ in }
        #expect(try await backend.folderContents("/photo").contains { $0.name == "2025" } == false)
        #expect(try await backend.folderContents("/home/Archive/2025").map(\.name).contains("Summer"))

        try await backend.transfer("/home/Notes.txt", to: "/docker", mode: .copy) { _ in }
        #expect(try await backend.folderContents("/home").contains { $0.name == "Notes.txt" })
        #expect(try await backend.folderContents("/docker").contains { $0.name == "Notes.txt" })
    }

    @Test func demoNeverDisablesTheAppAccount() async throws {
        let backend = MockBackend(spec: DemoData.servers[0], latency: .zero, startConnected: true, actionDuration: 0)
        await #expect(throws: BackendError.self) { try await backend.setUser("nas-admin", disabled: true) }
        try await backend.setUser("anna", disabled: true)
        #expect(try await backend.users().first { $0.name == "anna" }?.isDisabled == true)
    }

    @Test func demoBackupRunsAndCancels() async throws {
        // Real step timing so the simulated run is still busy when we look.
        let backend = MockBackend(spec: DemoData.servers[0], latency: .zero, startConnected: true, actionDuration: 1)
        try await backend.perform(.start, backup: "1")
        var task = try #require(try await backend.backupTasks().first { $0.id == "1" })
        #expect(task.activity.isBusy)
        try await backend.perform(.cancel, backup: "1")
        task = try #require(try await backend.backupTasks().first { $0.id == "1" })
        #expect(task.activity == .idle)
        #expect(task.lastResult == .cancelled)
    }

    @Test func demoLogsBySource() async throws {
        let backend = MockBackend(spec: DemoData.servers[0], latency: .zero, startConnected: true, actionDuration: 0)
        let connections = try await backend.logs(LogQuery(source: .connection, limit: 500))
        #expect(!connections.entries.isEmpty && connections.entries.allSatisfy { $0.category == "Connection" })
        let system = try await backend.logs(LogQuery(source: .system, limit: 500))
        #expect(system.entries.allSatisfy { $0.category != "Connection" })
        let backup = try await backend.logs(LogQuery(source: .backup, limit: 500, backupTask: "Docker configs"))
        #expect(!backup.entries.isEmpty && backup.entries.allSatisfy { $0.category == "Docker configs" })
        #expect(backup.entries.contains { $0.level == .error })
    }

    @Test func demoSnapshotAndReplication() async throws {
        let backend = MockBackend(spec: DemoData.servers[0], latency: .zero, startConnected: true, actionDuration: 1)
        let before = try #require(try await backend.shareSnapshots().first { $0.share == "media" })
        #expect(before.snapshots.isEmpty)
        try await backend.takeSnapshot(of: "media", description: "Test")
        let after = try #require(try await backend.shareSnapshots().first { $0.share == "media" })
        #expect(after.latest?.description == "Test")

        try await backend.syncReplication("plan-photo")
        #expect(try await backend.replicationPlans().first { $0.id == "plan-photo" }?.isSyncing == true)
    }

    @Test func demoSecurityScan() async throws {
        let backend = MockBackend(spec: DemoData.servers[0], latency: .zero, startConnected: true, actionDuration: 1)
        let before = try await backend.securityReport()
        #expect(before.hasBeenScanned && !before.isScanning)
        #expect(before.issueCount == 2)
        #expect(before.findings.first?.severity == .warning)

        try await backend.startSecurityScan()
        let running = try await backend.securityReport()
        #expect(running.isScanning)
        #expect(running.progress == 0)
    }

    @Test func proxmoxHasNoSecurityAdvisor() async throws {
        let backend = MockBackend(spec: DemoData.spec(for: DemoData.proxmoxID)!, latency: .zero, startConnected: true)
        await #expect(throws: BackendError.notSupported) { try await backend.securityReport() }
    }

    // MARK: Files, tasks, images

    private func demo() -> MockBackend {
        MockBackend(spec: DemoData.servers[0], latency: .zero, startConnected: true, actionDuration: 0)
    }

    @Test func renamesAFolderWithItsContents() async throws {
        let backend = demo()
        try await backend.rename("/home/Documents", to: "Papers")
        #expect(try await backend.folderContents("/home").map(\.name).contains("Papers"))
        #expect(try await backend.folderContents("/home").map(\.name).contains("Documents") == false)
        #expect(try await backend.folderContents("/home/Papers").contains { $0.path == "/home/Papers/Lease.pdf" })
        await #expect(throws: BackendError.self) { try await backend.rename("/home/Papers", to: "archive") }
    }

    @Test func countsAFolder() async throws {
        let size = try await demo().folderSize("/home/Documents") { _ in }
        #expect(size == FolderSize(bytes: 2_400_000, files: 1, folders: 2))
        #expect(try await demo().fileDetails("/home/Documents/Lease.pdf").size == 2_400_000)
    }

    @Test func searchesSubfolders() async throws {
        let result = try await demo().searchFiles("lease", in: ["/home"])
        #expect(result.items.map(\.path) == ["/home/Documents/Lease.pdf"])
        #expect(try await demo().searchFiles("lease", in: ["/photo"]).items.isEmpty)
    }

    @Test func uploadsAndDownloads() async throws {
        let backend = demo()
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let copy = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { for url in [file, copy] { try? FileManager.default.removeItem(at: url) } }
        try Data("hello".utf8).write(to: file)
        try await backend.upload(file, named: "hello.txt", to: "/home", replacing: false) { _ in }
        #expect(try await backend.folderContents("/home").first { $0.name == "hello.txt" }?.size == 5)
        await #expect(throws: BackendError.self) { try await backend.upload(file, named: "Hello.txt", to: "/home", replacing: false) { _ in } }
        try await backend.upload(file, named: "hello.txt", to: "/home", replacing: true) { _ in }
        #expect(try await backend.folderContents("/home").count { $0.name == "hello.txt" } == 1)
        try await backend.download("/home/hello.txt", to: copy) { _ in }
        #expect(FileManager.default.fileExists(atPath: copy.path()))
    }

    @Test func unblocksRunsAndPulls() async throws {
        let backend = demo()
        try await backend.unblock("203.0.113.45")
        #expect(try await backend.blockedAddresses().map(\.address).contains("203.0.113.45") == false)

        let task = try #require(try await backend.scheduledTasks().last)
        #expect(try await backend.runs(ofTask: task).isEmpty)
        try await backend.run(task)
        #expect(try await backend.runs(ofTask: task).count == 1)

        let unused = try #require(try await backend.containerImages().first { $0.usedBy.isEmpty })
        try await backend.deleteImage(unused.repository, tag: unused.tag)
        #expect(try await backend.containerImages().contains { $0.id == unused.id } == false)
        try await backend.pullImage("nginx", tag: "latest") { _ in }
        #expect(try await backend.containerImages().contains { $0.reference == "nginx:latest" })
    }

    @Test func restartClearsTheKernelHint() async throws {
        let backend = MockBackend(spec: DemoData.spec(for: DemoData.proxmoxID)!, latency: .zero, startConnected: true, actionDuration: 0)
        #expect(try await backend.pendingRestart() != nil)
        try await backend.perform(.restart) { _ in }
        #expect(try await backend.pendingRestart() == nil)
        #expect(try await demo().pendingRestart() == nil)
    }
}

@Suite("Demo Backup Server")
struct DemoBackupServerTests {
    private let backend = MockBackend(spec: DemoData.spec(for: DemoData.backupServerID)!, latency: .zero, startConnected: true, actionDuration: 0)

    @Test func verifyingMarksTheBackup() async throws {
        let stores = try await backend.datastores()
        #expect(stores.map(\.name) == ["main", "usb-offsite"])
        #expect(try await backend.backupGroups(in: "main", namespace: "lab").count == 1)
        let group = try #require(try await backend.backupGroups(in: "main", namespace: "").first)
        let newest = try #require(try await backend.backupSnapshots(of: group).first)
        #expect(newest.verification == nil)
        try await backend.verify(group, snapshot: newest)
        #expect(try await backend.backupSnapshots(of: group).first?.verification == .ok)
    }

    @Test func protectedBackupsStay() async throws {
        let group = try #require(try await backend.backupGroups(in: "main", namespace: "").first)
        let newest = try #require(try await backend.backupSnapshots(of: group).first)
        try await backend.setProtection(true, of: newest, in: group)
        try await backend.setComment("keep", of: newest, in: group)
        await #expect(throws: BackendError.operationFailed("cannot remove protected snapshot")) { try await backend.delete(newest, in: group) }
        let changed = try #require(try await backend.backupSnapshots(of: group).first)
        #expect(changed.isProtected && changed.comment == "keep")

        try await backend.setProtection(false, of: newest, in: group)
        try await backend.delete(newest, in: group)
        #expect(try await backend.backupSnapshots(of: group).contains { $0.date == newest.date } == false)
        #expect(try await backend.backupGroups(in: "main", namespace: "").first?.count == group.count - 1)
    }

    @Test func jobsAndTaskList() async throws {
        let jobs = try await backend.backupTasks()
        #expect(jobs.filter(\.deletesBackups).map(\.id) == ["prune:p-1"])
        let log = try await backend.logs(LogQuery(source: .backup, limit: 10))
        #expect(log.entries.first?.message.contains("WARNINGS") == true)
        let task = try await backend.taskLog(try #require(log.entries.first?.taskID), from: nil, limit: 500)
        #expect(task.lines.last?.level == .warning)
        #expect(await backend.deniedActions().contains(.packageUpdate))
        #expect(try await backend.pendingRestart() == nil)
    }
}

@Suite("Demo Proxmox host")
struct DemoProxmoxGuestTests {
    private let backend = MockBackend(spec: DemoData.spec(for: DemoData.proxmoxID)!, latency: .zero, startConnected: true, actionDuration: 0.02)

    @Test func backupRunsOnTheHostAndCanBeStopped() async throws {
        let guest = try #require(try await backend.guests().first { $0.vmid == 100 })
        let before = try await backend.backups(of: guest)
        #expect(before.suggestedStorage == "nas-backup")
        #expect(before.lastRun == nil)

        try await backend.backUp(guest, options: GuestBackupOptions(storage: "pbs-offsite", notes: "before upgrade", isProtected: true))
        let run = try #require(try await backend.backups(of: guest).lastRun)
        #expect(run.isRunning)
        #expect(try await backend.taskLog(run.taskID, from: nil, limit: 100).isRunning)
        try await backend.stopTask(run.taskID)
        let stopped = try await backend.backups(of: guest)
        #expect(stopped.lastRun?.result == .cancelled)
        #expect(stopped.backups.count == before.backups.count)
    }

    @Test func tasksCanBeLimitedToOneGuest() async throws {
        let all = try await backend.logs(LogQuery(source: .tasks))
        #expect(all.entries.allSatisfy { $0.taskID != nil })
        let one = try await backend.logs(LogQuery(source: .tasks, guest: 100))
        #expect(one.entries.count == 2)
        #expect(one.entries.allSatisfy { $0.message.contains("homeassistant (100)") })
        let log = try await backend.taskLog(try #require(one.entries.first?.taskID), from: nil, limit: 100)
        #expect(log.lines.last?.text == "TASK OK")
        #expect(!log.isRunning)
    }

    @Test func demoConsoleAnswers() async throws {
        let backend = MockBackend.preview(DemoData.proxmoxID)
        let guest = try #require(try await backend.guests().first { $0.name == "pihole" })
        #expect(try await backend.updateMethod(for: guest) == .helperScript)
        let session = try await backend.openConsole(of: guest, columns: 80, rows: 24)
        session.send(Data("hostnamx\u{7f}e\r".utf8))
        session.close()
        var text = ""
        for await data in session.output { text += String(decoding: data, as: UTF8.self) }
        #expect(text.contains("\r\n\(guest.name)\r\n"))
    }
}
