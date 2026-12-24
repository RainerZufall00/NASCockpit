import Foundation

/// Pages for accounts in the web interfaces of Proxmox VE and Proxmox Backup Server. The raw value is the page's ID there.
public enum ProxmoxWebPage: String, Sendable, CaseIterable {
    case users
    case apiTokens = "apitokens"
    case permissions
    case twoFactor = "tfa"

    /// Opens the page right after the sign-in. A release that does not know the ID shows its start page instead.
    public func url(for kind: BackendKind, at address: ServerAddress) -> URL? {
        guard kind.isProxmox, !address.urlHost.isEmpty else { return nil }
        let base = "https://\(address.urlHost):\(address.port)/"
        if kind == .proxmoxBackup { return URL(string: "\(base)#pbsAccessControlPanel:\(rawValue)") }
        // view "server", object "root" (the datacenter), log "tasks", six tabs of other objects, then the datacenter's tab.
        // Without `mobile=0` a phone gets the mobile interface, which has none of these pages.
        return URL(string: "\(base)?mobile=0#v1:0:18:4:::::::=\(rawValue)")
    }
}
