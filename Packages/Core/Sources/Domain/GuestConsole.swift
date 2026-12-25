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

public extension VirtualGuest {
    /// Containers of the Proxmox VE Helper-Scripts (community-scripts.org) carry this tag and have a command that
    /// updates the application in them.
    var isHelperScript: Bool {
        kind == .container && tags.contains { ["community-script", "proxmox-helper-scripts"].contains($0.lowercased()) }
    }

    static let helperScriptUpdateCommand = "update"
}
