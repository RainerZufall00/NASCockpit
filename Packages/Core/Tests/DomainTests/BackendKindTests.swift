import Testing
import Domain

@Suite("Server type")
struct BackendKindTests {
    @Test(arguments: BackendKind.allCases)
    func survivesSaving(_ kind: BackendKind) {
        #expect(BackendKind(stored: kind.rawValue, iconName: kind.iconName) == kind)
    }

    /// Version 1.0 saves an unknown type as Synology and keeps the icon.
    @Test func iconRestoresTheBackupServer() {
        #expect(BackendKind(stored: "synology", iconName: BackendKind.proxmoxBackup.iconName) == .proxmoxBackup)
        #expect(BackendKind(stored: "something-new", iconName: "questionmark") == .synology)
    }
}
