import Foundation

/// A terminal session in a container. What is sent goes out in the order of the calls.
public protocol ConsoleSession: AnyObject, Sendable {
    /// What the terminal has to show. Ends when the connection does. For one reader.
    var output: AsyncStream<Data> { get }
    func send(_ data: Data)
    func resize(columns: Int, rows: Int)
    /// Disconnects. Programs in the container keep running, and the next session shows them again.
    func close()
}

/// How to update what runs in a container, as a command for its console.
public enum GuestUpdateMethod: Hashable, Sendable {
    /// The container comes from the Proxmox VE Helper-Scripts (community-scripts.org), which put a command into it that
    /// updates the application.
    case helperScript
    /// The package manager of its system.
    case packages(command: String)

    /// `notes` and `osType` as in the configuration of the container. `nil`: a system without a known package manager.
    public init?(tags: [String], notes: String?, osType: String?) {
        let notes = notes?.lowercased() ?? ""
        // The tag can be removed by hand, and older scripts set none; the link in the notes usually stays.
        if tags.contains(where: { ["community-script", "proxmox-helper-scripts"].contains($0.lowercased()) })
            || notes.contains("community-scripts.org") || notes.contains("helper-scripts.com") {
            self = .helperScript
            return
        }
        switch osType {
        case "debian", "ubuntu", "devuan": self = .packages(command: "apt update && apt upgrade")
        case "alpine": self = .packages(command: "apk update && apk upgrade")
        case "fedora", "centos": self = .packages(command: "dnf upgrade")
        case "archlinux": self = .packages(command: "pacman -Syu")
        case "opensuse": self = .packages(command: "zypper update")
        default: return nil
        }
    }

    public var command: String {
        switch self {
        case .helperScript: "update"
        case .packages(let command): command
        }
    }
}
