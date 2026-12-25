import Foundation
import Testing
import Domain
@testable import ProxmoxBackend

private let guest = VirtualGuest(id: "qemu/100", vmid: 100, name: "homeassistant", node: "pve", kind: .virtualMachine, status: .running)

private func upid(_ type: String, _ id: String = "", node: String = "pve") -> String { "UPID:\(node):0001:0002:67300000:\(type):\(id):root@pam:" }

private func task(_ type: String, _ id: String = "", node: String = "pve", start: Int, end: Int? = nil, status: String? = nil) -> [String: Any] {
    var task: [String: Any] = ["upid": upid(type, id, node: node), "type": type, "id": id, "node": node, "user": "root@pam", "starttime": start]
    task["endtime"] = end
    task["status"] = status
    return task
}

@Suite("Proxmox: backups of one guest")
struct GuestBackupTests {
    @Test func listsBackupsOfAllReachableStorages() async throws {
        var configuration = FakePVE.Configuration()
        configuration.responses = [
            "GET nodes/pve/storage": Fixture.json(["data": [
                ["storage": "local", "type": "dir", "content": "iso,backup", "active": 1, "enabled": 1, "total": 100, "avail": 40],
                ["storage": "local-zfs", "type": "zfspool", "content": "images,rootdir", "active": 1, "enabled": 1],
                ["storage": "pbs", "type": "pbs", "content": "backup", "active": 1, "enabled": 1],
                ["storage": "broken", "type": "nfs", "content": "backup", "active": 1, "enabled": 1],
                ["storage": "offline", "type": "nfs", "content": "backup", "active": 0, "enabled": 1],
                ["storage": "unused", "type": "nfs", "content": "backup", "active": 0, "enabled": 0],
            ]]),
            "GET nodes/pve/storage/local/content": Fixture.json(["data": [
                ["volid": "local:backup/vzdump-qemu-100-a.vma.zst", "ctime": 1_729_800_100, "size": 123, "vmid": 100, "notes": "homeassistant\n", "protected": 1],
            ]]),
            "GET nodes/pve/storage/pbs/content": Fixture.json(["data": [
                ["volid": "pbs:backup/vm/100/b", "ctime": 1_729_900_000, "size": 456, "vmid": 100, "encrypted": "ab:cd:ef", "verification": ["state": "ok", "upid": "UPID:x"]],
            ]]),
            "GET nodes/pve/tasks": Fixture.json(["data": [task("vzdump", "100", start: 1_729_900_000, end: 1_729_900_050, status: "WARNINGS: 2")]]),
        ]
        configuration.errors = ["GET nodes/pve/storage/broken/content": (500, "mount error")]
        let test = try await TestBackend.make(configuration: configuration)
        let overview = try await test.backend.backups(of: guest)

        #expect(overview.backups.map(\.storage) == ["pbs", "local"])
        #expect(overview.backups[0].isEncrypted)
        #expect(overview.backups[0].verification == .ok)
        #expect(!overview.backups[0].isProtected)
        #expect(overview.backups[1].notes == "homeassistant")
        #expect(overview.backups[1].isProtected)
        #expect(!overview.backups[1].isEncrypted)
        #expect(overview.storages.map(\.name) == ["local", "pbs", "broken"])
        #expect(overview.unreadableStorages == ["broken", "offline"])
        #expect(overview.suggestedStorage == "pbs")
        #expect(overview.lastRun?.result == .partial)
        #expect(overview.lastRun?.message == "WARNINGS: 2")

        #expect(test.transport.calls("GET", "nodes/pve/storage/pbs/content").first?.params == ["content": "backup", "vmid": "100"])
        let tasks = try #require(test.transport.calls("GET", "nodes/pve/tasks").first)
        #expect(tasks.params["vmid"] == "100")
        #expect(tasks.params["typefilter"] == "vzdump")
        #expect(tasks.params["source"] == "all")
    }

    @Test func backupKeepsOlderOnesUnlessAsked() async throws {
        let test = try await TestBackend.make()
        try await test.backend.backUp(guest, options: GuestBackupOptions(storage: "nas-backup"))
        try await test.backend.backUp(guest, options: GuestBackupOptions(storage: "nas-backup", mode: .stop, notes: " C:\\x\nline 2 ", isProtected: true, prunes: true))
        let runs = test.transport.calls("POST", "nodes/pve/vzdump")
        #expect(runs.count == 2)
        // `remove` is on by default on the server.
        #expect(runs[0].params == [
            "vmid": "100", "storage": "nas-backup", "mode": "snapshot", "compress": "zstd", "notes-template": "{{guestname}}", "protected": "0", "remove": "0",
        ])
        #expect(runs[1].params["mode"] == "stop")
        #expect(runs[1].params["remove"] == "1")
        #expect(runs[1].params["protected"] == "1")
        #expect(runs[1].params["notes-template"] == #"C:\\x\nline 2"#)
    }

    @Test func guestThatMovedIsNotReportedAsBackedUp() async throws {
        var configuration = FakePVE.Configuration()
        configuration.responses = ["POST nodes/pve/vzdump": Fixture.json(["data": "OK"])]
        let test = try await TestBackend.make(configuration: configuration)
        await #expect(throws: BackendError.self) { try await test.backend.backUp(guest, options: GuestBackupOptions(storage: "local")) }
    }

    @Test func missingRightForOneStorageHidesNothing() async throws {
        var configuration = FakePVE.Configuration()
        configuration.errors = ["POST nodes/pve/vzdump": (403, "Permission check failed (/storage/local, Datastore.AllocateSpace)")]
        let test = try await TestBackend.make(configuration: configuration)
        let before = await test.backend.deniedActions()
        await #expect(throws: BackendError.actionNotPermitted) { try await test.backend.backUp(guest, options: GuestBackupOptions(storage: "local")) }
        #expect(await test.backend.deniedActions() == before)
    }

    @Test func jobForAllNodesStartsOnEveryNode() async throws {
        var configuration = FakePVE.Configuration()
        configuration.responses = ["POST nodes/pve2/vzdump": Fixture.json(["data": "OK"])]
        let test = try await TestBackend.make(configuration: configuration)
        try await test.backend.perform(.start, backup: "backup-5f3a1c2d-1e2f")
        #expect(test.transport.calls("POST", "nodes/pve/vzdump").count == 1)
        #expect(test.transport.calls("POST", "nodes/pve2/vzdump").count == 1)
    }

    @Test func suggestsABackupServerWithoutEarlierBackups() {
        let storages = [BackupStorage(name: "local"), BackupStorage(name: "pbs", isBackupServer: true)]
        #expect(GuestBackupOverview(storages: storages).suggestedStorage == "pbs")
        #expect(GuestBackupOverview(backups: [GuestBackup(id: "a", storage: "gone"), GuestBackup(id: "b", storage: "local")], storages: storages).suggestedStorage == "local")
        #expect(GuestBackupOverview().suggestedStorage == nil)
    }
}

@Suite("Proxmox: tasks")
struct ProxmoxTaskTests {
    private func configuration() -> FakePVE.Configuration {
        var configuration = FakePVE.Configuration()
        configuration.responses = [
            "GET nodes/pve/tasks": Fixture.json(["data": [
                task("vzdump", start: 500),
                task("qmstart", "100", start: 300, end: 303, status: "OK"),
                task("qmstop", "999", start: 100, end: 101, status: "VM quit/powerdown failed"),
            ]]),
            "GET nodes/pve2/tasks": Fixture.json(["data": [task("vzdump", "200", node: "pve2", start: 400, end: 460, status: "WARNINGS: 1")]]),
        ]
        return configuration
    }

    @Test func mergesTheListsOfAllNodes() async throws {
        let test = try await TestBackend.make(configuration: configuration())
        let page = try await test.backend.logs(LogQuery(source: .tasks, limit: 3))
        #expect(page.entries.map { $0.date?.timeIntervalSince1970 } == [500, 400, 300])
        #expect(page.entries.map(\.level) == [.info, .warning, .info])
        #expect(page.entries[0].message == "Backup · pve · running")
        #expect(page.entries[1].message.hasPrefix("Backup · pihole (200) · pve2 · WARNINGS: 1"))
        #expect(page.entries[2].message.hasPrefix("Start · homeassistant (100) · pve"))
        #expect(page.entries[1].taskID == upid("vzdump", "200", node: "pve2"))
        #expect(page.nextOffset == 3)

        let rest = try await test.backend.logs(LogQuery(source: .tasks, offset: 3, limit: 3))
        // A guest that no longer exists has no name.
        #expect(rest.entries.map(\.message).first?.hasPrefix("Stop · 999 · pve · VM quit/powerdown failed") == true)
        #expect(rest.entries.first?.level == .error)
        #expect(rest.nextOffset == nil)
    }

    @Test func filtersOnTheServer() async throws {
        let test = try await TestBackend.make(configuration: configuration())
        _ = try await test.backend.logs(LogQuery(source: .tasks, levels: [.error], from: Date(timeIntervalSince1970: 50), guest: 100))
        let params = try #require(test.transport.calls("GET", "nodes/pve/tasks").first).params
        #expect(params["errors"] == "1")
        #expect(params["since"] == "50")
        #expect(params["vmid"] == "100")
        #expect(params["typefilter"] == nil)
    }

    @Test func oneSilentNodeDoesNotHideTheOthers() async throws {
        var configuration = configuration()
        configuration.errors = ["GET nodes/pve2/tasks": (595, "No route to host")]
        let test = try await TestBackend.make(configuration: configuration)
        #expect(try await test.backend.logs(LogQuery(source: .tasks)).entries.count == 3)

        configuration.errors["GET nodes/pve/tasks"] = (500, "boom")
        let broken = try await TestBackend.make(configuration: configuration)
        await #expect(throws: BackendError.self) { try await broken.backend.logs(LogQuery(source: .tasks)) }
    }

    @Test func taskLogCountsLinesFromOne() async throws {
        var configuration = FakePVE.Configuration()
        configuration.taskLog = (1...7).map { "INFO: line \($0)" }
        configuration.unfinishedPolls = 1
        let test = try await TestBackend.make(configuration: configuration)
        let id = upid("vzdump", "100")
        let end = try await test.backend.taskLog(id, from: nil, limit: 3)
        #expect(end.lines.map(\.id) == [5, 6, 7])
        #expect(end.lines.last?.text == "INFO: line 7")
        #expect(end.total == 7)
        #expect(end.isRunning)
        let start = try await test.backend.taskLog(id, from: 1, limit: 2)
        #expect(start.lines.map(\.text) == ["INFO: line 1", "INFO: line 2"])
        #expect(!start.isRunning)
    }

    @Test func emptyLogHasNoLines() async throws {
        let test = try await TestBackend.make()
        let page = try await test.backend.taskLog(upid("vzdump"), from: nil, limit: 10)
        #expect(page.lines.isEmpty)
        #expect(page.total == 0)
    }

    @Test func stopsATaskOnItsNode() async throws {
        let test = try await TestBackend.make()
        try await test.backend.stopTask(upid("vzdump", "100"))
        #expect(test.transport.calls("DELETE", "nodes/pve/tasks/\(upid("vzdump", "100"))").count == 1)
        await #expect(throws: BackendError.notSupported) { try await test.backend.stopTask("something else") }
    }

    @Test(arguments: [("OK", BackupResult.success), ("WARNINGS: 3", .partial), ("interrupted by signal", .cancelled), ("job errors", .failed), ("", .failed)])
    func exitStatus(status: String, result: BackupResult) {
        #expect(PVEMapping.result(status) == result)
    }

    /// A snapshot or backup with warnings is done; it used to be shown as failed.
    @Test func warningsAreNotAFailure() async throws {
        var configuration = FakePVE.Configuration()
        configuration.taskExitStatus = "WARNINGS: 1"
        let test = try await TestBackend.make(configuration: configuration)
        try await test.backend.perform(.start, guest: guest) { _ in }
    }

    @Test func tellsPlannedStopsFromOthers() async throws {
        var configuration = FakePVE.Configuration()
        configuration.responses = [
            "GET nodes/pve/tasks": Fixture.json(["data": [task("qmstart", "100", start: 1, end: 2, status: "OK"), task("qmshutdown", "100", start: 3, end: 4, status: "OK")]]),
            "GET nodes/pve2/tasks": Fixture.json(["data": [task("vzdump", "200", node: "pve2", start: 1, end: 2, status: "OK")]]),
        ]
        let test = try await TestBackend.make(configuration: configuration)
        let pihole = VirtualGuest(id: "lxc/200", vmid: 200, name: "pihole", node: "pve2", kind: .container, status: .stopped)
        #expect(try await test.backend.explainedStops(of: [guest, pihole], since: .distantPast) == ["qemu/100"])
    }

    @Test func nodesThatAreDown() async throws {
        var configuration = FakePVE.Configuration()
        configuration.responses = ["GET nodes": Fixture.json(["data": [["node": "pve", "status": "online"], ["node": "pve2", "status": "offline"], ["node": "pve3", "status": "unknown"]]])]
        let test = try await TestBackend.make(configuration: configuration)
        #expect(try await test.backend.clusterNodes() == [ClusterNode(name: "pve", isOnline: true), ClusterNode(name: "pve2", isOnline: false), ClusterNode(name: "pve3", isOnline: true)])
    }
}
