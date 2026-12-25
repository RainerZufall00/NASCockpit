import Foundation
import Testing
import Domain
@testable import ProxmoxBackend

/// Which backup job does a task belong to? Proxmox does not say, and several jobs can cover the same guests.
@Suite("Proxmox: tasks of a backup job")
struct BackupJobTests {
    private static let jobs = #"""
    {"data":[
     {"id":"backup-a","type":"vzdump","schedule":"01:00","enabled":0,"storage":"Nas-Backup","vmid":"100,103","mode":"snapshot"},
     {"id":"backup-b","type":"vzdump","schedule":"02:00","enabled":0,"storage":"Nas-Backup","vmid":"100,103","mode":"stop"},
     {"id":"backup-c","type":"vzdump","schedule":"03:00","enabled":0,"storage":"Nas-Backup","vmid":"100,103,114,115","mode":"snapshot"},
     {"id":"backup-d","type":"vzdump","schedule":"00:30","enabled":1,"storage":"PBS-Synology","vmid":"100,103,114,115","mode":"snapshot","next-run":1766705400}
    ]}
    """#

    private static func task(_ id: String, guest: String = "", start: Int, status: String? = nil) -> [String: Any] {
        var task: [String: Any] = ["upid": "UPID:pve:\(id):0001:0002:vzdump:\(guest):root@pam:", "type": "vzdump", "id": guest, "node": "pve", "starttime": start]
        if let status { task["status"] = status; task["endtime"] = start + 60 }
        return task
    }

    private static func configuration(tasks: [[String: Any]], logs: [String: String]) -> FakePVE.Configuration {
        var configuration = FakePVE.Configuration()
        configuration.responses["GET cluster/backup"] = Data(jobs.utf8)
        configuration.responses["GET nodes/pve/tasks"] = Fixture.json(["data": tasks])
        configuration.responses["GET nodes/pve/storage/Nas-Backup/content"] = Fixture.json(["data": [
            ["volid": "Nas-Backup:backup/vzdump-qemu-103.vma.zst", "ctime": 1_760_000_000, "vmid": 103],
        ]])
        configuration.responses["GET nodes/pve/storage/PBS-Synology/content"] = Fixture.json(["data": [
            ["volid": "PBS-Synology:backup/vm/103/2025-12-25T12:45:00Z", "ctime": 1_766_666_700, "vmid": 103],
        ]])
        configuration.taskLogs = logs.reduce(into: [:]) { $0["UPID:pve:\($1.key):"] = ["INFO: trying to get global lock - waiting...", "INFO: starting new backup job: vzdump \($1.value)"] }
        return configuration
    }

    @Test func oneRunBelongsToOneJob() async throws {
        let test = try await TestBackend.make(configuration: Self.configuration(
            tasks: [Self.task("D1", start: 1_766_666_700)],
            logs: ["D1": "100 103 114 115 --storage PBS-Synology --mode snapshot --node pve"]
        ))
        let running = try await test.backend.backupTasks()
        #expect(running.map(\.activity) == [.suspended, .suspended, .suspended, .running(progress: nil)])
        // The other jobs know the archives on their own storage, not those of this run.
        #expect(running[0].lastBackup == Date(timeIntervalSince1970: 1_760_000_000))
        #expect(running.prefix(3).allSatisfy { $0.lastResult == nil && $0.lastTaskID == nil })

        test.transport.configure {
            $0.responses["GET nodes/pve/tasks"] = Fixture.json(["data": [Self.task("D1", start: 1_766_666_700, status: "interrupted by signal")]])
        }
        let stopped = try await test.backend.backupTasks()
        #expect(stopped.map(\.lastResult) == [nil, nil, nil, .cancelled])
        #expect(stopped[3].activity == .idle)
        // The log of a task is read once.
        #expect(test.transport.requests.filter { $0.path.hasSuffix("/log") }.count == 1)
    }

    @Test func settingsDecideBetweenJobsWithTheSameGuests() async throws {
        let test = try await TestBackend.make(configuration: Self.configuration(
            tasks: [Self.task("B1", start: 1_766_600_000, status: "OK"), Self.task("C1", start: 1_766_500_000, status: "job errors")],
            logs: ["B1": "100 103 --quiet 1 --mode stop --storage Nas-Backup", "C1": "100 103 114 115 --mode snapshot --storage Nas-Backup"]
        ))
        #expect(try await test.backend.backupTasks().map(\.lastResult) == [nil, .success, .failed, nil])
    }

    @Test func startRunsOnlyThisJob() async throws {
        let test = try await TestBackend.make(configuration: Self.configuration(tasks: [], logs: [:]))
        let job = #"{"data":{"id":"backup-d","type":"vzdump","enabled":1,"storage":"PBS-Synology","vmid":"100,103,114,115","mode":"snapshot"}}"#
        test.transport.configure {
            $0.responses["GET cluster/backup/backup-d"] = Data(job.utf8)
            // None of the guests is there.
            $0.responses["POST nodes/pve2/vzdump"] = Data(#"{"data":"OK"}"#.utf8)
        }
        try await test.backend.perform(.start, backup: "backup-d")
        let started = test.transport.requests.filter { $0.method == "POST" && $0.path.hasSuffix("/vzdump") }
        #expect(started.map(\.path) == ["nodes/pve/vzdump", "nodes/pve2/vzdump"])
        #expect(started.allSatisfy { $0.params["vmid"] == "100,103,114,115" && $0.params["storage"] == "PBS-Synology" })

        test.transport.configure { $0.responses["POST nodes/pve/vzdump"] = Data(#"{"data":"OK"}"#.utf8) }
        await #expect(throws: BackendError.self) { try await test.backend.perform(.start, backup: "backup-d") }
    }

    @Test func cancelLeavesOtherBackupsAlone() async throws {
        let test = try await TestBackend.make(configuration: Self.configuration(
            tasks: [Self.task("D1", start: 1_766_666_700), Self.task("X1", guest: "100", start: 1_766_666_800)],
            logs: ["D1": "100 103 114 115 --storage PBS-Synology --mode snapshot", "X1": "100 --storage Nas-Backup --mode snapshot"]
        ))
        await #expect(throws: BackendError.self) { try await test.backend.perform(.cancel, backup: "backup-c") }
        #expect(!test.transport.requests.contains { $0.method == "DELETE" })
        try await test.backend.perform(.cancel, backup: "backup-d")
        #expect(test.transport.requests.filter { $0.method == "DELETE" }.map(\.path) == ["nodes/pve/tasks/UPID:pve:D1:0001:0002:vzdump::root@pam:"])
    }

    @Test func readsTheCommandLikeAShell() throws {
        let line = #"INFO: starting new backup job: vzdump 100 101 --notes-template '{{guestname}} it'\''s "x"' --prune-backups 'keep-weekly=4,keep-daily=7' --all 0 --storage nas"#
        let command = try #require(VzdumpCommand(log: [line]))
        #expect(command.vmids == [100, 101])
        #expect(command.options == ["notes-template": #"{{guestname}} it's "x""#, "prune-backups": "keep-weekly=4,keep-daily=7", "all": "0", "storage": "nas"])
        #expect(VzdumpCommand(log: ["INFO: trying to get global lock - waiting..."]) == nil)
        #expect(VzdumpCommand.words("a  \"b c\" '' d\\ e") == ["a", "b c", "", "d e"])
    }

    @Test func jobsForAllGuests() throws {
        let command = try #require(VzdumpCommand(log: ["INFO: starting new backup job: vzdump --exclude 900,901 --all 1 --storage pbs --mode snapshot"]))
        func job(_ id: String, _ raw: [String: Any]) throws -> BackupJobDTO {
            try JSONDecoder().decode(BackupJobDTO.self, from: Fixture.json(raw.merging(["id": id, "storage": "pbs"]) { $1 }))
        }
        let jobs = try [
            job("other", ["all": 1]), job("pool", ["pool": "prod"]), job("bound", ["all": 1, "exclude": "901,900", "node": "pve2"]),
            job("this", ["all": 1, "exclude": "901,900", "mode": "snapshot"]),
        ]
        #expect(command.job(in: jobs, node: "pve")?.id == "this")
        #expect(command.job(in: Array(jobs.prefix(3)), node: "pve") == nil)
    }
}
