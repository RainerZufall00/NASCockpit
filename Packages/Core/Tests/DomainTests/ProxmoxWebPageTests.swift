import Foundation
import Testing
import Domain

@Suite("Links to the Proxmox web interfaces")
struct ProxmoxWebPageTests {
    @Test func backupServer() {
        let address = ServerAddress(host: "pbs.lan", port: 8007)
        #expect(ProxmoxWebPage.users.url(for: .proxmoxBackup, at: address)?.absoluteString == "https://pbs.lan:8007/#pbsAccessControlPanel:users")
        #expect(ProxmoxWebPage.apiTokens.url(for: .proxmoxBackup, at: address)?.absoluteString == "https://pbs.lan:8007/#pbsAccessControlPanel:apitokens")
    }

    @Test func virtualEnvironment() throws {
        let url = try #require(ProxmoxWebPage.permissions.url(for: .proxmox, at: ServerAddress(host: "fd00::1", port: 8006)))
        #expect(url.absoluteString == "https://[fd00::1]:8006/?mobile=0#v1:0:18:4:::::::=permissions")
        // The datacenter's tab is the tenth value after the version.
        #expect(url.fragment()?.split(separator: ":", omittingEmptySubsequences: false).count == 11)
    }

    @Test func synologyHasNone() {
        #expect(ProxmoxWebPage.users.url(for: .synology, at: ServerAddress(host: "nas.lan")) == nil)
    }
}
