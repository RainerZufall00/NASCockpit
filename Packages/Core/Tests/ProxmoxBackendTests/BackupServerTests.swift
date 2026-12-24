import Foundation
import Testing
import Domain
import Networking
@testable import ProxmoxBackend

private func makeServer(
    authMethod: AuthMethod = .password, username: String = "nas-admin@pbs", secret: String = "s3cret",
    configuration: FakePBS.Configuration = FakePBS.Configuration(), connect: Bool = true
) async throws -> (backend: ProxmoxBackupBackend, server: FakePBS) {
    let profile = ServerProfile(
        name: "PBS", addresses: [ServerAddress(host: "pbs.lan", port: 8007)], backend: .proxmoxBackup, authMethod: authMethod, username: username
    )
    let server = FakePBS(configuration)
    let credentials = InMemoryCredentialProvider()
    await credentials.set(ServerCredentials(password: secret), for: profile.id)
    var policy = PVEConnection.Policy()
    policy.sleep = { _ in await Task.yield() }
    let backend = ProxmoxBackupBackend(profile: profile, credentials: credentials, deviceName: "Tests", openID: FakeAuthorizer(), transport: server, policy: policy)
    if authMethod.isOpenID { await backend.setInteractiveSignIn(true) }
    if connect { try await backend.connect(otp: nil) }
    return (backend, server)
}

@Suite("Backup Server sign-in")
struct BackupServerSignInTests {
    @Test func passwordSignInEscapesTheTicketInTheCookie() async throws {
        let (backend, server) = try await makeServer()
        _ = try await backend.datastores()
        let read = try #require(server.calls("GET", "status/datastore-usage").first)
        #expect(read.headers["Cookie"] == "PBSAuthCookie=PBS%3Anas-admin%40pbs%3A67000001%3A%3Aa%2Bb%2Fc%3D%3D")
        #expect(await backend.capabilities() == ProxmoxBackupBackend.capabilitySet)
        // No cluster to ask: the node is always "localhost".
        #expect(server.calls("GET", "cluster/status").isEmpty)
    }

    @Test func tokenIsJoinedWithAColon() async throws {
        let (backend, server) = try await makeServer(authMethod: .apiToken, username: "nas-admin@pbs!nascockpit", secret: "11111111-2222-3333-4444-555555555555")
        #expect(server.calls("GET", "version").first?.headers["Authorization"] == "PBSAPIToken=nas-admin@pbs!nascockpit:11111111-2222-3333-4444-555555555555")
        #expect(await backend.signedInUser() == "nas-admin@pbs")
        await #expect(throws: BackendError.invalidCredentials) {
            _ = try await makeServer(authMethod: .apiToken, username: "nas-admin@pbs!nascockpit", secret: "wrong")
        }
    }

    @Test func challengeTicketAsksForTheCode() async throws {
        var config = FakePBS.Configuration()
        config.requiresTFA = true
        let (backend, server) = try await makeServer(configuration: config, connect: false)
        await #expect(throws: BackendError.otpRequired) { try await backend.connect(otp: nil) }
        await #expect(throws: BackendError.otpInvalid) { try await backend.connect(otp: "000000") }
        try await backend.connect(otp: "123456")
        #expect(server.calls("POST", "access/ticket").last?.params["tfa-challenge"] == "PBS:!tfa!challenge")
        _ = try await backend.datastores()
    }

    @Test(arguments: [false, true])
    func openIDTicketComesInTheBodyOrAsCookie(inCookie: Bool) async throws {
        var config = FakePBS.Configuration()
        config.ticketInCookie = inCookie
        let (backend, server) = try await makeServer(authMethod: .openID(realm: "keycloak"), username: "", configuration: config)
        #expect(await backend.signedInUser() == "anna@keycloak")
        _ = try await backend.datastores()
        let cookie = server.calls("GET", "status/datastore-usage").first?.headers["Cookie"]
        #expect(cookie?.hasPrefix(inCookie ? "__Host-PBSAuthCookie=PBS%3A" : "PBSAuthCookie=PBS%3A") == true)
    }

    @Test func newTokenGetsARole() async throws {
        let (backend, server) = try await makeServer(authMethod: .openID(realm: "keycloak"), username: "")
        let token = try await backend.createAPIToken(name: "nascockpit-ipad")
        #expect(token.tokenID == "anna@keycloak!nascockpit-ipad")
        let grant = try #require(server.calls("PUT", "access/acl").first)
        #expect(grant.params == ["path": "/", "role": "Admin", "auth-id": "anna@keycloak!nascockpit-ipad", "propagate": "1"])
        #expect(server.calls("DELETE", "access/users/anna@keycloak/token/nascockpit-ipad").isEmpty)
    }

    @Test func tokenWithoutARoleIsRemovedAgain() async throws {
        let (backend, server) = try await makeServer(authMethod: .openID(realm: "keycloak"), username: "")
        server.configure { $0.errors["PUT access/acl"] = (403, "permission check failed") }
        await #expect(throws: BackendError.actionNotPermitted) { _ = try await backend.createAPIToken(name: "nascockpit-ipad") }
        #expect(server.calls("DELETE", "access/users/anna@keycloak/token/nascockpit-ipad").count == 1)
    }
}

@Suite("Backup Server data")
struct BackupServerDataTests {
    @Test func dashboardShowsHostAndDatastores() async throws {
        let (backend, server) = try await makeServer()
        let snapshot = try await backend.systemSnapshot()
        #expect(snapshot.model == "Intel N100 (4 threads)")
        #expect(snapshot.osVersion == "Proxmox Backup Server 3.2.7")
        #expect(snapshot.uptime == 864_000)
        #expect(snapshot.memoryUsage == 0.25)
        #expect(snapshot.network?.rxBytesPerSecond == 1000.5)
        #expect(snapshot.diskWriteBytesPerSecond == 20)
        #expect(snapshot.volumes.map(\.name) == ["archive", "broken", "main", "paused", "usb-offsite", "Root file system"])
        // Maintenance and an unplugged drive are intended; only "broken" is a problem.
        #expect(snapshot.volumes.filter(\.status.isProblem).map(\.name) == ["broken"])
        #expect(snapshot.disks.map(\.status) == [.normal, .crashed, .unknown])
        #expect(snapshot.disks.map(\.name) == ["sda (HDD)", "sdb (HDD)", "mmcblk0"])

        // SMART queries can wake sleeping drives.
        _ = try await backend.systemSnapshot()
        #expect(server.calls("GET", "nodes/localhost/disks/list").count == 1)
        #expect(server.calls("GET", "nodes/localhost/status").count == 2)
    }

    @Test func datastoreAccountStillGetsItsDatastores() async throws {
        let (backend, server) = try await makeServer()
        server.configure { $0.errors["GET nodes/localhost/status"] = (403, "permission check failed") }
        let snapshot = try await backend.systemSnapshot()
        #expect(snapshot.cpuLoad == nil)
        #expect(snapshot.volumes.count == 5)
        server.configure { $0.errors["GET status/datastore-usage"] = (403, "permission check failed") }
        await #expect(throws: BackendError.actionNotPermitted) { _ = try await backend.systemSnapshot() }
    }

    @Test func datastoresKnowUsageAndMaintenance() async throws {
        let (backend, _) = try await makeServer()
        let stores = Dictionary(uniqueKeysWithValues: try await backend.datastores().map { ($0.name, $0) })
        let main = try #require(stores["main"])
        #expect(main.comment == "ZFS mirror")
        #expect(main.usage == 0.25)
        #expect(main.deduplication == 12.5)
        #expect(main.estimatedFull == Date(timeIntervalSince1970: 4_102_444_800))
        // An estimate in the past means: not growing.
        #expect(stores["archive"]?.estimatedFull == nil)
        #expect(stores["archive"]?.maintenance == "read-only")
        #expect(stores["archive"]?.status == .normal)
        #expect(stores["paused"]?.maintenance == "offline")
        #expect(stores["usb-offsite"]?.isUnplugged == true)
        #expect(stores["usb-offsite"]?.comment == nil)
        #expect(stores["broken"]?.status == .crashed)
    }

    @Test func backupsInsideANamespace() async throws {
        let (backend, server) = try await makeServer()
        #expect(try await backend.namespaces(in: "main") == ["", "site", "site/lab"])
        let groups = try await backend.backupGroups(in: "main", namespace: "site/lab")
        #expect(groups.map(\.backupID) == ["200", "laptop", "20", "101"])
        #expect(server.calls("GET", "admin/datastore/main/groups").first?.params == ["ns": "site/lab"])

        let group = try #require(groups.last)
        #expect(group.comment == "homeassistant")
        let snapshots = try await backend.backupSnapshots(of: group)
        #expect(server.calls("GET", "admin/datastore/main/snapshots").first?.params == ["ns": "site/lab", "backup-type": "vm", "backup-id": "101"])
        #expect(snapshots.map(\.verification) == [nil, .ok, .failed])
        #expect(snapshots.map(\.isEncrypted) == [false, true, false])
        #expect(snapshots.map(\.isProtected) == [false, true, false])

        try await backend.verify(group, snapshot: snapshots[2])
        try await backend.verify(group, snapshot: nil)
        let calls = server.calls("POST", "admin/datastore/main/verify")
        #expect(calls[0].params == ["ns": "site/lab", "backup-type": "vm", "backup-id": "101", "backup-time": "1766358000", "ignore-verified": "0"])
        #expect(calls[1].params == ["ns": "site/lab", "backup-type": "vm", "backup-id": "101", "ignore-verified": "1", "outdated-after": "30"])

        // The root namespace is sent as no namespace.
        _ = try await backend.backupGroups(in: "main", namespace: "")
        #expect(server.calls("GET", "admin/datastore/main/groups").last?.params == [:])
    }

    @Test func changingASingleBackup() async throws {
        let (backend, server) = try await makeServer()
        let group = try #require(try await backend.backupGroups(in: "main", namespace: "site/lab").last)
        let snapshot = try await backend.backupSnapshots(of: group)[2]
        let key = ["ns": "site/lab", "backup-type": "vm", "backup-id": "101", "backup-time": "1766358000"]

        try await backend.setProtection(true, of: snapshot, in: group)
        try await backend.setProtection(false, of: snapshot, in: group)
        #expect(server.calls("PUT", "admin/datastore/main/protected").map(\.params) == ["1", "0"].map { value in key.merging(["protected": value]) { $1 } })

        // The list only has the first line, so the whole comment is read before it is edited.
        #expect(try await backend.comment(of: snapshot, in: group) == "before upgrade\nsecond line")
        try await backend.setComment("a=b & c\nü", of: snapshot, in: group)
        try await backend.setComment("", of: snapshot, in: group)
        #expect(server.calls("PUT", "admin/datastore/main/notes").map(\.params["notes"]) == ["a=b & c\nü", ""])

        try await backend.delete(snapshot, in: group)
        #expect(server.calls("DELETE", "admin/datastore/main/snapshots").map(\.params) == [key])
    }

    /// Rights can differ per datastore and owner: one refusal must not hide the action everywhere.
    @Test func refusalForOneBackupIsNotRemembered() async throws {
        let (backend, server) = try await makeServer()
        let group = try #require(try await backend.backupGroups(in: "main", namespace: "").last)
        let snapshot = try await backend.backupSnapshots(of: group)[1]
        server.configure {
            $0.errors["PUT admin/datastore/main/protected"] = (403, "no permissions on /datastore/main")
            $0.errors["DELETE admin/datastore/main/snapshots"] = (400, "cannot remove protected snapshot")
        }
        let before = await backend.deniedActions()
        await #expect(throws: BackendError.actionNotPermitted) { try await backend.setProtection(false, of: snapshot, in: group) }
        await #expect(throws: BackendError.operationFailed("cannot remove protected snapshot")) { try await backend.delete(snapshot, in: group) }
        #expect(await backend.deniedActions() == before)
    }

    @Test func updatesAndKernel() async throws {
        let (backend, _) = try await makeServer()
        #expect(try await backend.updates().map(\.name) == ["proxmox-backup-server"])
        #expect(try await backend.pendingRestart() == PendingRestart(running: "6.8.12-5-pve", installed: "6.8.12-10-pve"))
        // The task runs on "pbs", but only "localhost" is a valid node.
        try await backend.refreshUpdateCatalog()
    }
}

@Suite("Backup Server jobs and logs")
struct BackupServerJobTests {
    @Test func jobsOfAllKinds() async throws {
        let (backend, server) = try await makeServer()
        let tasks = try await backend.backupTasks()
        #expect(tasks.map(\.id) == ["verify:v-1a2b", "verify:v-run", "prune:p-1", "prune:p-2", "gc:main", "gc:archive", "sync:s-in", "sync:s-out"])
        #expect(tasks.map(\.name) == [
            "Verification · main", "Verification · Lab", "Prune · main", "Prune · archive", "Garbage collection · main", "Garbage collection · archive",
            "Sync · offsite:tank → main", "Sync · main → cloud:copy",
        ])
        #expect(tasks.map(\.lastResult) == [.failed, nil, .success, nil, .success, nil, .partial, .cancelled])
        #expect(tasks.map(\.activity) == [.idle, .running(progress: nil), .idle, .suspended, .idle, .idle, .idle, .idle])
        #expect(tasks[1].destination == .other("main/site/lab"))
        #expect(tasks[3].nextBackup == nil)
        #expect(tasks[0].needsAttention)
        #expect(tasks.map(\.lastTaskID) == ["UPID:pbs:v1", "UPID:pbs:v2", "UPID:pbs:p1", nil, "UPID:pbs:g1", nil, "UPID:pbs:s1", "UPID:pbs:s2"])

        server.configure { $0.runningCollection = true }
        let collection = try await backend.backupTasks()[4]
        #expect(collection.activity == .running(progress: nil))
        #expect(collection.lastTaskID == "UPID:pbs:gc:main")
    }

    @Test func olderServersLackSomeJobLists() async throws {
        var config = FakePBS.Configuration()
        config.isOld = true
        let (backend, _) = try await makeServer(configuration: config)
        #expect(try await backend.backupTasks().map(\.id) == ["verify:v-1a2b", "verify:v-run", "prune:p-1", "prune:p-2", "sync:s-in"])
    }

    @Test func startAndCancel() async throws {
        let (backend, server) = try await makeServer()
        try await backend.perform(.start, backup: "prune:p-1")
        #expect(server.calls("POST", "admin/prune/p-1/run").count == 1)
        try await backend.perform(.start, backup: "gc:main")
        #expect(server.calls("POST", "admin/datastore/main/gc").first?.headers["CSRFPreventionToken"] == "csrf-1")

        try await backend.perform(.cancel, backup: "verify:v-run")
        #expect(server.calls("DELETE", "nodes/localhost/tasks/UPID:pbs:v2").count == 1)
        // Finished in the meantime: nothing is stopped.
        try await backend.perform(.cancel, backup: "verify:v-1a2b")
        try await backend.perform(.cancel, backup: "gc:main")
        #expect(server.calls("DELETE", "nodes/localhost/tasks/UPID:pbs:v1").isEmpty)
        server.configure { $0.runningCollection = true }
        try await backend.perform(.cancel, backup: "gc:main")
        #expect(server.calls("DELETE", "nodes/localhost/tasks/UPID:pbs:gc:main").count == 1)
    }

    @Test func missingRightIsRemembered() async throws {
        let (backend, server) = try await makeServer()
        server.configure { $0.errors["POST admin/prune/p-1/run"] = (403, "permission check failed") }
        await #expect(throws: BackendError.actionNotPermitted) { try await backend.perform(.start, backup: "prune:p-1") }
        #expect(await backend.deniedActions().contains(.backupControl))
    }

    @Test func taskHistoryIsALog() async throws {
        let (backend, _) = try await makeServer()
        let page = try await backend.logs(LogQuery(source: .backup, limit: 50))
        #expect(page.entries.map(\.level) == [.info, .error, .warning, .info])
        #expect(page.entries[0].message == "Backup · main:vm/101 · running")
        #expect(page.entries[1].message.hasPrefix("Verification · main:v-1a2b · verification failed"))
        #expect(page.entries[3].message.hasPrefix("zfscreate"))
        #expect(page.nextOffset == nil)
        #expect(page.entries.map(\.taskID) == ["UPID:pbs:1", "UPID:pbs:2", "UPID:pbs:3", "UPID:pbs:4"])
    }

    @Test func taskLogOpensAtTheEnd() async throws {
        let (backend, server) = try await makeServer()
        let end = try await backend.taskLog("UPID:pbs:v1", from: nil, limit: 500)
        #expect(end.lines.map(\.id) == Array(701...1200))
        #expect(end.total == 1200)
        #expect(!end.isRunning)
        #expect(end.lines.last?.text == "TASK ERROR: verification failed")
        #expect(end.lines.last?.level == .error)
        #expect(end.lines.last?.date == Date(timeIntervalSince1970: 1_798_074_000))
        #expect(try await backend.taskLog("UPID:pbs:v1", from: 201, limit: 500).lines.map(\.id) == Array(201...700))

        // A running task: only what is new.
        server.configure { $0.taskIsRunning = true; $0.taskLines = 1210 }
        let new = try await backend.taskLog("UPID:pbs:v1", from: 1201, limit: 500)
        #expect(new.lines.map(\.id) == Array(1201...1210))
        #expect(new.isRunning)
        // Shorter than one page.
        server.configure { $0.taskLines = 3 }
        #expect(try await backend.taskLog("UPID:pbs:v1", from: nil, limit: 500).lines.map(\.id) == [1, 2, 3])
    }

    @Test func journalStartsWithTheNewestLine() async throws {
        let (backend, server) = try await makeServer()
        var numbers: [Int] = []
        var offset: Int? = 0
        while let current = offset {
            let page = try await backend.logs(LogQuery(source: .system, offset: current, limit: 100))
            numbers += page.entries.map(\.id)
            offset = page.nextOffset
            // Lines that arrive while scrolling must not repeat or skip any.
            server.configure { $0.journalLines += 7 }
        }
        #expect(numbers == Array((1...250).reversed()))

        let signIns = try await backend.logs(LogQuery(source: .connection, limit: 10))
        #expect(server.calls("GET", "nodes/localhost/syslog").last?.params["service"] == "proxmox-backup*")
        #expect(signIns.entries.count == 5)
        #expect(signIns.entries.allSatisfy { $0.message.contains("authentication failure") })

        server.configure { $0.journalLines = 0 }
        #expect(try await backend.logs(LogQuery(source: .system)).entries.isEmpty)
    }
}
