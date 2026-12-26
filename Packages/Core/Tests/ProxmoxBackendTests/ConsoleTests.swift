import Foundation
import Testing
import Domain
import Networking
@testable import ProxmoxBackend

@Suite("Proxmox: console of a container")
struct ConsoleTests {
    private static let container = VirtualGuest(id: "lxc/200", vmid: 200, name: "pihole", node: "pve", kind: .container, status: .running)

    private static func configuration(node: String = "pve", user: String = "nas-admin@pve") -> FakePVE.Configuration {
        var configuration = FakePVE.Configuration()
        configuration.responses["POST nodes/\(node)/lxc/200/termproxy"] = Fixture.json(["data": [
            "user": user, "ticket": "PVEVNC:67+a/b==", "port": "5900", "upid": "UPID:pve:1:2:3:vncproxy:200:nas-admin@pve:",
        ]])
        return configuration
    }

    /// Sending happens in the background.
    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<2000 where !condition() { try? await Task.sleep(for: .milliseconds(1)) }
    }

    @Test func signsInAndPassesDataBothWays() async throws {
        let test = try await TestBackend.make(configuration: Self.configuration())
        let socket = test.transport.socket
        socket.answer("OK")
        let session = try await test.backend.openConsole(of: Self.container, columns: 80, rows: 24)

        let request = try #require(test.transport.calls("SOCKET", "nodes/pve/lxc/200/vncwebsocket").first)
        #expect(request.params == ["port": "5900", "vncticket": "PVEVNC:67+a/b=="])
        #expect(request.headers["Cookie"]?.hasPrefix("PVEAuthCookie=") == true)
        #expect(request.headers.first { $0.key.lowercased() == "sec-websocket-protocol" }?.value == "binary")
        #expect(socket.sent.first == "nas-admin@pve:PVEVNC:67+a/b==\n")

        // One row less and back again makes a program that is already running draw its screen.
        await eventually { socket.sent.count >= 3 }
        #expect(socket.sent.dropFirst() == ["1:80:23:", "1:80:24:"])

        // The length counts bytes, not characters.
        session.send(Data("ü\r".utf8))
        session.resize(columns: 100, rows: 30)
        session.resize(columns: 0, rows: 30)
        session.send(Data())
        await eventually { socket.sent.count >= 5 }
        #expect(socket.sent.suffix(2) == ["0:3:ü\r", "1:100:30:"])

        socket.answer("root@pihole:~# ")
        var output = session.output.makeAsyncIterator()
        #expect(await output.next() == Data("root@pihole:~# ".utf8))
        session.close()
        #expect(await output.next() == nil)
        #expect(socket.isClosed)
    }

    @Test func outputRightAfterTheGreetingIsKept() async throws {
        let test = try await TestBackend.make(configuration: Self.configuration())
        test.transport.socket.answer("O")
        test.transport.socket.answer("Kwelcome")
        let session = try await test.backend.openConsole(of: Self.container, columns: 80, rows: 24)
        var output = session.output.makeAsyncIterator()
        #expect(await output.next() == Data("welcome".utf8))
        // The host ends the session, for example because the container stopped.
        test.transport.socket.close()
        #expect(await output.next() == nil)
    }

    @Test func longTextGoesOutInParts() async throws {
        let test = try await TestBackend.make(configuration: Self.configuration())
        test.transport.socket.answer("OK")
        let session = try await test.backend.openConsole(of: Self.container, columns: 80, rows: 24)
        session.send(Data(repeating: 97, count: 20_000))
        let socket = test.transport.socket
        await eventually { socket.sent.filter { $0.hasPrefix("0:") }.count >= 2 }
        #expect(socket.sent.filter { $0.hasPrefix("0:") }.map { $0.prefix(8) } == ["0:16384:", "0:3616:a"])
    }

    @Test func tokensSignInWithTheirOwnName() async throws {
        let id = "nas-admin@pve!nascockpit"
        let test = try await TestBackend.make(
            authMethod: .apiToken, username: id, secret: "11111111-2222-3333-4444-555555555555", configuration: Self.configuration(user: id)
        )
        test.transport.socket.answer("OK")
        _ = try await test.backend.openConsole(of: Self.container, columns: 80, rows: 24)
        #expect(test.transport.calls("SOCKET", "nodes/pve/lxc/200/vncwebsocket").first?.headers["Authorization"]?.hasPrefix("PVEAPIToken=\(id)=") == true)
        #expect(test.transport.socket.sent.first == "\(id):PVEVNC:67+a/b==\n")
    }

    @Test func containersOnOtherNodesGoThroughTheSameHost() async throws {
        let test = try await TestBackend.make(configuration: Self.configuration(node: "pve2"))
        test.transport.socket.answer("OK")
        var guest = Self.container
        guest.node = "pve2"
        _ = try await test.backend.openConsole(of: guest, columns: 80, rows: 24)
        #expect(test.transport.calls("SOCKET", "nodes/pve2/lxc/200/vncwebsocket").first?.host == "pve.lan")
    }

    @Test func saysWhyItDoesNotOpen() async throws {
        let test = try await TestBackend.make(configuration: Self.configuration())
        // The host hangs up when it does not accept the ticket, as older versions do with tokens.
        test.transport.socket.close()
        await #expect { try await test.backend.openConsole(of: Self.container, columns: 80, rows: 24) } throws: {
            guard case .operationFailed(let message)? = $0 as? BackendError else { return false }
            return message.contains("API token")
        }
        test.transport.configure { $0.errors["POST nodes/pve/lxc/200/termproxy"] = (403, "Permission check failed") }
        await #expect { try await test.backend.openConsole(of: Self.container, columns: 80, rows: 24) } throws: {
            guard case .operationFailed(let message)? = $0 as? BackendError else { return false }
            return message.contains("VM.Console")
        }
        // Only this container may be off limits.
        #expect(await test.backend.deniedActions().isDisjoint(with: [.guestControl, .guestSnapshot]))

        var machine = Self.container
        machine.kind = .virtualMachine
        await #expect(throws: BackendError.notSupported) { try await test.backend.openConsole(of: machine, columns: 80, rows: 24) }
    }

    @Test func givesUpWhenTheHostStaysSilent() async throws {
        let socket = FakeSocket()
        await #expect(throws: PVEError.transport(.timeout)) {
            try await PVEConsole.open(socket, user: "a", ticket: "b", columns: 80, rows: 24, timeout: .milliseconds(20))
        }
        #expect(socket.isClosed)
    }

    @Test(arguments: [
        ("debian", nil, .packages(command: "apt update && apt upgrade")),
        ("alpine", "Notes of my own", .packages(command: "apk update && apk upgrade")),
        ("debian", "<a href='https://community-scripts.org' target='_blank'>", .helperScript),
        ("debian", "<a href='https://Helper-Scripts.com'>", .helperScript),
        ("nixos", nil, nil),
        ("unmanaged", nil, nil),
    ] as [(String, String?, GuestUpdateMethod?)])
    func updatesWithTheRightCommand(osType: String, notes: String?, expected: GuestUpdateMethod?) async throws {
        var configuration = Self.configuration()
        var config = ["ostype": osType, "hostname": "pihole"]
        config["description"] = notes
        configuration.responses["GET nodes/pve/lxc/200/config"] = Fixture.json(["data": config])
        let test = try await TestBackend.make(configuration: configuration)
        #expect(try await test.backend.updateMethod(for: Self.container) == expected)
    }

    @Test func recognizesHelperScriptsByTag() {
        #expect(GuestUpdateMethod(tags: ["dns", "community-script"], notes: nil, osType: "debian") == .helperScript)
        #expect(GuestUpdateMethod(tags: ["Proxmox-Helper-Scripts"], notes: nil, osType: nil) == .helperScript)
        #expect(GuestUpdateMethod(tags: ["dns"], notes: nil, osType: nil) == nil)
        #expect(GuestUpdateMethod.helperScript.command == "update")
    }

    @Test func machinesHaveNoUpdateCommand() async throws {
        let test = try await TestBackend.make(configuration: Self.configuration())
        var machine = Self.container
        machine.kind = .virtualMachine
        #expect(try await test.backend.updateMethod(for: machine) == nil)
    }
}
