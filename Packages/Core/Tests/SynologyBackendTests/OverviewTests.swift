import Foundation
import Testing
import Domain
@testable import SynologyBackend

@Suite("UPS, certificates, Auto Block, Task Scheduler, storage pools")
struct OverviewTests {
    @Test func detectsTheAreas() async throws {
        let test = try await TestBackend.connected()
        #expect(await test.backend.capabilities().isSuperset(of: [.ups, .certificates, .autoBlock, .taskScheduler]))
    }

    @Test func readsTheUPS() async throws {
        let test = try await TestBackend.connected()
        let ups = try #require(try await test.backend.upsStatus())
        #expect(ups.name == "American Power Conversion Back-UPS ES 700G")
        #expect(ups.power == .onBattery)
        #expect(ups.charge == 0.87)
        #expect(ups.runtime == 2520)
    }

    @Test func noUPSWhenSupportIsOff() throws {
        let dto = try JSONDecoder().decode(UPSDTO.self, from: Data(#"{"enable":false,"charge":0,"status":"usb_ups_status_unknown"}"#.utf8))
        #expect(DSMMapping.ups(dto) == nil)
    }

    @Test(arguments: [("usb_ups_status_online", UPSInfo.Power.online), ("usb_ups_status_onbatt", .onBattery), ("usb_ups_status_lowbatt", .lowBattery), ("usb_ups_status_unknown", .unknown)])
    func mapsUPSStatus(_ text: String, _ power: UPSInfo.Power) {
        #expect(DSMMapping.upsPower(text) == power)
    }

    @Test func readsCertificatesSoonestFirst() async throws {
        let test = try await TestBackend.connected()
        let certificates = try await test.backend.certificates()
        #expect(certificates.map(\.name) == ["nas.example.com", "synology"])
        #expect(certificates[0].issuer == "Let's Encrypt")
        #expect(certificates[0].services == ["DSM Desktop Service", "FTPS"])
        #expect(certificates[0].validUntil == Date(timeIntervalSince1970: 1_797_379_199))
        #expect(certificates[0].isInUse)
        #expect(!certificates[1].isInUse)
        // Single-digit days are padded with a second space.
        #expect(certificates[1].validUntil == Date(timeIntervalSince1970: 1_799_139_600))
    }

    @Test func readsBlockedAddresses() async throws {
        let test = try await TestBackend.connected()
        let blocked = try await test.backend.blockedAddresses()
        #expect(Set(blocked.map(\.address)) == ["198.51.100.7", "2001:db8::1"])
        #expect(blocked.first { $0.address == "198.51.100.7" }?.expires == nil)
        #expect(blocked.first { $0.address == "2001:db8::1" }?.expires == Date(timeIntervalSince1970: 1_797_163_200))
        #expect(test.transport.calls("SYNO.Core.Security.AutoBlock.Rules", "list").first?.params["type"] == #""deny""#)
    }

    @Test func unblocksOneAddress() async throws {
        let test = try await TestBackend.connected()
        try await test.backend.unblock("198.51.100.7")
        let call = try #require(test.transport.calls("SYNO.Core.Security.AutoBlock.Rules", "delete").first)
        #expect(call.method == "POST")
        #expect(call.params["type"] == #""deny""#)
        #expect(call.params["ip"] == #"["198.51.100.7"]"#)
        // Already gone counts as done.
        test.transport.configure { $0.errors["SYNO.Core.Security.AutoBlock.Rules/delete"] = 5106 }
        try await test.backend.unblock("198.51.100.7")
    }

    @Test func readsAndRunsTasks() async throws {
        let test = try await TestBackend.connected()
        let tasks = try await test.backend.scheduledTasks()
        #expect(tasks.map(\.name) == ["Greeting", "Sync folders"])
        #expect(tasks[0].nextRun != nil)
        #expect(tasks[1].nextRun == nil, "a disabled task does not run")
        #expect(test.transport.calls("SYNO.Core.TaskScheduler", "list").first?.params["version"] == "3")

        try await test.backend.run(tasks[0])
        let call = try #require(test.transport.calls("SYNO.Core.TaskScheduler", "run").first)
        #expect(call.params["version"] == "2")
        #expect(call.params["tasks"] == #"[{"id":11,"real_owner":"anna"}]"#)

        let runs = try await test.backend.runs(ofTask: tasks[0])
        #expect(runs.map(\.exitCode) == [127, 0])
        #expect(runs[0].hasFailed)
    }

    @Test func readsPoolProgress() throws {
        let json = #"""
        {"volumes":[],"disks":[],"storagePools":[
         {"id":"pool_1","num_id":1,"status":"normal","device_type":"shr_with_1_disk_protect","progress":{"percent":"-1","step":"none"}},
         {"id":"pool_2","status":"repairing","device_type":"raid_5","progress":{"percent":"42.5","step":"repairing","remaining_time":3600}},
         {"id":"pool_3","status":"degrade","device_type":"raid_1"},
         {"id":"pool_4","status":"normal","progress":{"percent":10,"step":"something_new"}}]}
        """#
        let pools = DSMMapping.pools(try JSONDecoder().decode(StorageDTO.self, from: Data(json.utf8)).pools)
        #expect(pools.map(\.raidType) == ["SHR", "RAID 5", "RAID 1", nil])
        #expect(pools[0].activity == nil)
        #expect(pools[0].progress == nil)
        #expect(pools[1].activity == .repairing)
        #expect(pools[1].progress == 0.425)
        #expect(pools[1].remainingTime == 3600)
        #expect(pools[2].status == .degraded)
        #expect(pools[3].activity == .other)
    }
}

@Suite("Container details, images, networks")
struct ContainerExtrasTests {
    @Test func readsDetails() async throws {
        let test = try await TestBackend.connected()
        let details = try await test.backend.containerDetails("vault")
        #expect(details.ports.map(\.host) == ["8205", "127.0.0.1:8206", nil])
        #expect(details.mounts.first { $0.destination == "/etc/localtime" }?.isReadOnly == true)
        #expect(details.mounts.first { $0.destination == "/cache" }?.source == "vault_cache")
        #expect(details.environment.first { $0.name == "VAULT_TOKEN" }?.value == "abc=def")
        #expect(details.environment.first { $0.name == "EMPTY" }?.value == "")
        #expect(details.networks == [.init(name: "vault_default", address: "172.22.0.2")])
        #expect(details.health == "unhealthy")
        #expect(details.restartPolicy == "on-failure")
        #expect(details.created != nil)
    }

    @Test func listsOneImagePerTagWithItsContainers() async throws {
        let test = try await TestBackend.connected()
        let images = try await test.backend.containerImages()
        #expect(images.map(\.reference) == ["eclipse-mosquitto:2", "koenkk/zigbee2mqtt:2.1", "koenkk/zigbee2mqtt:latest"])
        #expect(images[2].hasUpdate)
        #expect(images[2].usedBy == ["zigbee2mqtt"])
        #expect(images[1].usedBy.isEmpty)
        #expect(images[0].sizeBytes == 12_000_000)
    }

    @Test func pullsAndDeletesImages() async throws {
        let test = try await TestBackend.connected()
        try await test.backend.pullImage("nginx", tag: "latest") { _ in }
        #expect(test.transport.calls("SYNO.Docker.Image", "pull_start").first?.params["repository"] == #""nginx""#)
        #expect(test.transport.calls("SYNO.Docker.Image", "pull_status").count == 3)
        try await test.backend.deleteImage("nginx", tag: "latest")
        #expect(test.transport.calls("SYNO.Docker.Image", "delete").first?.params["images"] == #"[{"repository":"nginx","tags":["latest"]}]"#)
    }

    @Test func readsNetworks() async throws {
        let test = try await TestBackend.connected()
        let networks = try await test.backend.containerNetworks()
        #expect(networks.map(\.name) == ["host", "vault_default"])
        #expect(networks[0].subnet == nil)
        #expect(networks[1].containerNames == ["vault"])
    }

    @Test func readsTheComposeProjectLabel() throws {
        let json = #"{"containers":[{"name":"a","Labels":{"com.docker.compose.project":"web"}},{"name":"b","labels":{"com.docker.compose.project":"old"}}]}"#
        let dto = try JSONDecoder().decode(ContainerListDTO.self, from: Data(json.utf8))
        #expect(dto.containers.map(\.project) == ["web", "old"])
    }

    @Test func recognisesImagesInUseUnderOtherSpellings() throws {
        let json = #"{"images":[{"repository":"nginx","tags":["latest","1.27"]},{"repository":"redis","tags":["7"]},{"repository":"caddy","tags":["2"]}]}"#
        let images = DSMMapping.images(try JSONDecoder().decode(ImageListDTO.self, from: Data(json.utf8)), containers: [
            ContainerItem(name: "web", image: "docker.io/library/nginx", status: .stopped),
            ContainerItem(name: "cache", image: "redis:7@sha256:abc", status: .running),
        ])
        #expect(images.filter { !$0.usedBy.isEmpty }.map(\.reference) == ["nginx:latest", "redis:7"])
    }
}
