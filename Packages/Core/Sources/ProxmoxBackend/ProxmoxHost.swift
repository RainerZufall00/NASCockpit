import Foundation
import Domain

/// What the app needs from both Proxmox products beyond `ServerBackend`: the sign-in choices.
/// The extension answers for everything that neither product offers in this app.
public protocol ProxmoxHost: ServerBackend {
    /// Lets the next `connect` open the browser for an OpenID sign-in (only for user-driven connects).
    func setInteractiveSignIn(_ allowed: Bool) async
    /// The address in use, for links to the web interface.
    func reachedAddress() async -> ServerAddress?
    /// Realms the host offers, without signing in (add-server flow: pick the OpenID realm).
    func availableRealms() async throws -> [(realm: String, type: String, comment: String?)]
    /// Creates an API token for the signed-in user so later sign-ins need no browser, and switches this
    /// connection to it. Returns the full token ID and the secret (shown by Proxmox only once); the
    /// caller stores the secret as the profile's credential.
    func createAPIToken(name: String) async throws -> (tokenID: String, secret: String)
}

extension ProxmoxHost {
    // Installing updates is not offered by the API.
    public func installedPackages() async throws -> [PackageItem] { throw BackendError.notSupported }
    public func setPackage(_ id: String, running: Bool) async throws { throw BackendError.notSupported }
    public func installPackageUpdate(_ id: String, progress: @escaping ProgressHandler) async throws { throw BackendError.notSupported }
    public func installSystemUpdate(progress: @escaping ProgressHandler) async throws { throw BackendError.notSupported }
    public func notifications() async throws -> [NASNotification] { throw BackendError.notSupported }

    // Docker
    public func containers() async throws -> [ContainerItem] { throw BackendError.notSupported }
    public func composeProjects() async throws -> [ComposeProject] { throw BackendError.notSupported }
    public func containerLogs(_ name: String, limit: Int) async throws -> [ContainerLogLine] { throw BackendError.notSupported }
    public func perform(_ action: ContainerAction, container name: String) async throws { throw BackendError.notSupported }
    public func perform(_ action: ProjectAction, project id: String) async throws { throw BackendError.notSupported }

    // Control Panel (only power)
    public func updateSettings() async throws -> UpdateSettings { throw BackendError.notSupported }
    public func setUpdatePolicy(_ policy: UpdatePolicy) async throws { throw BackendError.notSupported }
    public func users() async throws -> [NASUser] { throw BackendError.notSupported }
    public func setUser(_ name: String, disabled: Bool) async throws { throw BackendError.notSupported }
    public func terminalSettings() async throws -> TerminalSettings { throw BackendError.notSupported }
    public func setSSH(enabled: Bool) async throws { throw BackendError.notSupported }
    public func activeConnections() async throws -> [ActiveConnection] { throw BackendError.notSupported }

    // File Station
    public func sharedFolders() async throws -> [FileItem] { throw BackendError.notSupported }
    public func folderContents(_ path: String) async throws -> [FileItem] { throw BackendError.notSupported }
    public func transfer(_ path: String, to destination: String, mode: TransferMode, progress: @escaping ProgressHandler) async throws { throw BackendError.notSupported }
    public func createFolder(named name: String, in folder: String) async throws { throw BackendError.notSupported }
    public func delete(_ paths: [String], progress: @escaping ProgressHandler) async throws { throw BackendError.notSupported }

    // Snapshot Replication
    public func shareSnapshots() async throws -> [ShareSnapshots] { throw BackendError.notSupported }
    public func takeSnapshot(of share: String, description: String) async throws { throw BackendError.notSupported }
    public func replicationPlans() async throws -> [ReplicationPlan] { throw BackendError.notSupported }
    public func syncReplication(_ planID: String) async throws { throw BackendError.notSupported }
}
