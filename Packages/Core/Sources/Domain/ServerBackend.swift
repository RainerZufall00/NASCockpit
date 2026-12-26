import Foundation

public struct LoginInfo: Sendable, Hashable {
    public var usedOTP: Bool
    public var hasDeviceToken: Bool
    public var isReauthentication: Bool

    public init(usedOTP: Bool, hasDeviceToken: Bool, isReauthentication: Bool) {
        self.usedOTP = usedOTP
        self.hasDeviceToken = hasDeviceToken
        self.isReauthentication = isReauthentication
    }
}

/// Things a backend reports on its own, independent of a specific call.
public enum BackendEvent: Sendable, Hashable {
    case state(ConnectionState)
    /// The address that answered with a matching certificate. Persist as "last reached".
    case addressReached(UUID)
    /// The user confirmed a certificate. Persist into the profile.
    case pinned(spki: String, name: String?)
    case loggedIn(LoginInfo)
    /// DSM ended the session because of a duplicate login (error 107).
    case sessionInterrupted
}

/// The only thing views and view models talk to. Synology is the first adapter;
/// Proxmox and TrueNAS can be added later without touching the UI.
public protocol ServerBackend: Actor {
    nonisolated var serverID: ServerID { get }
    /// Single consumer stream (the ConnectionManager).
    nonisolated var events: AsyncStream<BackendEvent> { get }

    func capabilities() async -> Set<Capability>
    func connect(otp: String?) async throws
    func disconnect() async
    func trustCertificate(_ certificate: CertificateInfo) async

    func systemSnapshot() async throws -> SystemSnapshot
    func installedPackages() async throws -> [PackageItem]
    func updates() async throws -> [UpdateItem]
    /// Asks the server to refresh its list of available updates (DSM package catalog, Proxmox `apt update`).
    func refreshUpdateCatalog() async throws
    func logs(_ query: LogQuery) async throws -> LogPage

    /// The NAS's own notifications, newest first. Reading does not mark them as read on the NAS.
    func notifications() async throws -> [NASNotification]

    // MARK: Containers (read)

    func containers() async throws -> [ContainerItem]
    func composeProjects() async throws -> [ComposeProject]
    func containerLogs(_ name: String, limit: Int) async throws -> [ContainerLogLine]
    func containerDetails(_ name: String) async throws -> ContainerDetails
    func containerImages() async throws -> [ContainerImage]
    func containerNetworks() async throws -> [ContainerNetwork]

    // MARK: Virtual machines and containers (Proxmox)

    /// All guests of the cluster the server belongs to.
    func guests() async throws -> [VirtualGuest]
    /// Returns once the server reports the task as finished.
    func perform(_ action: GuestAction, guest: VirtualGuest, progress: @escaping ProgressHandler) async throws
    /// IP addresses of a running guest (VM: needs the QEMU guest agent; container: its interfaces), IPv4 first.
    func guestAddresses(_ guest: VirtualGuest) async throws -> [String]
    /// Name of the hypervisor node the app is connected to (Proxmox), for shell commands run there.
    func hostNode() async -> String?
    /// MAC address and broadcast of the network port the app talks to, for Wake-on-LAN. `nil` when unknown.
    func wakeOnLANInfo() async -> WakeOnLANConfig?
    /// Newest first. Proxmox' "current" pseudo-entry is left out.
    func snapshots(of guest: VirtualGuest) async throws -> [GuestSnapshot]
    func createSnapshot(of guest: VirtualGuest, name: String, description: String, includeMemory: Bool, progress: @escaping ProgressHandler) async throws
    func rollback(_ guest: VirtualGuest, to snapshot: String, progress: @escaping ProgressHandler) async throws
    func deleteSnapshot(_ snapshot: String, of guest: VirtualGuest, progress: @escaping ProgressHandler) async throws
    func backups(of guest: VirtualGuest) async throws -> GuestBackupOverview
    /// Returns once the host accepted the request; the backup keeps running there.
    func backUp(_ guest: VirtualGuest, options: GuestBackupOptions) async throws
    /// How to update a container through its console. `nil`: unknown.
    func updateMethod(for guest: VirtualGuest) async throws -> GuestUpdateMethod?
    /// A terminal in a running container. Returns once the host accepted the sign-in to it.
    func openConsole(of guest: VirtualGuest, columns: Int, rows: Int) async throws -> any ConsoleSession
    func clusterNodes() async throws -> [ClusterNode]
    /// Which of these guests a task on the host stopped, moved or removed since then. The others went down by themselves.
    func explainedStops(of guests: [VirtualGuest], since: Date) async throws -> Set<VirtualGuest.ID>

    // MARK: Writes
    //
    // Writes are never retried automatically. Long-running ones report progress and
    // return only when the NAS has finished (or, for DSM updates, is back after the reboot).

    /// Actions the NAS rejected with "no permission" during this session.
    func deniedActions() async -> Set<WriteAction>
    func setPackage(_ id: String, running: Bool) async throws
    func installPackageUpdate(_ id: String, progress: @escaping ProgressHandler) async throws
    /// Downloads and installs the DSM update, then waits for the reboot and signs in again.
    func installSystemUpdate(progress: @escaping ProgressHandler) async throws
    func perform(_ action: ContainerAction, container name: String) async throws
    func perform(_ action: ProjectAction, project id: String) async throws
    /// Downloads an image, or its newer version when the tag exists. Containers keep running with the old one.
    func pullImage(_ repository: String, tag: String, progress: @escaping ProgressHandler) async throws
    func deleteImage(_ repository: String, tag: String) async throws

    // MARK: Control Panel
    func updateSettings() async throws -> UpdateSettings
    func setUpdatePolicy(_ policy: UpdatePolicy) async throws
    func users() async throws -> [NASUser]
    func setUser(_ name: String, disabled: Bool) async throws
    func terminalSettings() async throws -> TerminalSettings
    func setSSH(enabled: Bool) async throws
    func activeConnections() async throws -> [ActiveConnection]
    /// Restart waits until the NAS is back and signed in again; shut down returns once DSM accepted it.
    func perform(_ action: PowerAction, progress: @escaping ProgressHandler) async throws
    /// `nil` when the running kernel is the newest installed one.
    func pendingRestart() async throws -> PendingRestart?
    /// The account this app is signed in with (never offered for disabling).
    func signedInUser() async -> String
    /// `nil` when no UPS is set up on the NAS.
    func upsStatus() async throws -> UPSInfo?
    func certificates() async throws -> [CertificateItem]
    func blockedAddresses() async throws -> [BlockedAddress]
    func unblock(_ address: String) async throws
    func scheduledTasks() async throws -> [ScheduledTask]
    /// Newest first.
    func runs(ofTask task: ScheduledTask) async throws -> [ScheduledTaskRun]
    /// Returns once the NAS accepted the request; the task itself keeps running on the NAS.
    func run(_ task: ScheduledTask) async throws

    // MARK: File Station
    func sharedFolders() async throws -> [FileItem]
    func folderContents(_ path: String) async throws -> [FileItem]
    func transfer(_ path: String, to destination: String, mode: TransferMode, progress: @escaping ProgressHandler) async throws
    func createFolder(named name: String, in folder: String) async throws
    /// Deletes files or folders (folders recursively). Returns when the NAS has finished.
    func delete(_ paths: [String], progress: @escaping ProgressHandler) async throws
    func rename(_ path: String, to name: String) async throws
    /// Searches the folders and everything below them for names containing the text.
    func searchFiles(_ text: String, in folders: [String]) async throws -> FileSearchResult
    func fileDetails(_ path: String) async throws -> FileDetails
    /// Counts everything below the folder on the NAS. Cancelling stops the count there too.
    func folderSize(_ path: String, progress: @escaping @Sendable (FolderSize) -> Void) async throws -> FolderSize
    /// MD5 as the NAS computes it, in hexadecimal digits.
    func checksum(ofFile path: String) async throws -> String
    /// Saves a file to `destination`, which must not exist yet. A folder arrives as a ZIP archive.
    func download(_ path: String, to destination: URL, progress: @escaping ProgressHandler) async throws
    /// Without `replacing`, an existing file with that name makes the upload fail.
    func upload(_ file: URL, named name: String, to folder: String, replacing: Bool, progress: @escaping ProgressHandler) async throws

    // MARK: Hyper Backup
    func backupTasks() async throws -> [BackupTask]
    /// Returns once the NAS accepted the request; the backup itself keeps running on the NAS.
    func perform(_ control: BackupControl, backup id: String) async throws

    // MARK: Datastores (Proxmox Backup Server)
    func datastores() async throws -> [Datastore]
    /// Paths of all namespaces the account may read; "" is the root.
    func namespaces(in store: String) async throws -> [String]
    func backupGroups(in store: String, namespace: String) async throws -> [BackupGroup]
    /// Newest first.
    func backupSnapshots(of group: BackupGroup) async throws -> [BackupSnapshot]
    /// Checks one backup, or all of the group. Returns once the server accepted the request; the check runs there.
    func verify(_ group: BackupGroup, snapshot: BackupSnapshot?) async throws
    /// Neither prune jobs nor `delete` remove a protected backup.
    func setProtection(_ isProtected: Bool, of snapshot: BackupSnapshot, in group: BackupGroup) async throws
    /// The whole comment; `BackupSnapshot.comment` is only its first line.
    func comment(of snapshot: BackupSnapshot, in group: BackupGroup) async throws -> String
    func setComment(_ comment: String, of snapshot: BackupSnapshot, in group: BackupGroup) async throws
    func delete(_ snapshot: BackupSnapshot, in group: BackupGroup) async throws
    /// Lines of a task's log from `line` on (the first one is 1). `nil`: the last `limit` lines.
    func taskLog(_ id: String, from line: Int?, limit: Int) async throws -> TaskLogPage
    /// Aborts a running task (Proxmox).
    func stopTask(_ id: String) async throws

    // MARK: Snapshot Replication
    /// Shared folders that support snapshots, with their snapshots.
    func shareSnapshots() async throws -> [ShareSnapshots]
    func takeSnapshot(of share: String, description: String) async throws
    func replicationPlans() async throws -> [ReplicationPlan]
    /// Returns once the NAS accepted the request; the sync runs on the NAS.
    func syncReplication(_ planID: String) async throws

    // MARK: Security Advisor
    /// Result of the last scan, or the progress of the one that is running.
    func securityReport() async throws -> SecurityScanReport
    /// Returns once the NAS accepted the request; the scan runs on the NAS.
    func startSecurityScan() async throws
}

public extension ServerBackend {
    func hostNode() async -> String? { nil }
    func wakeOnLANInfo() async -> WakeOnLANConfig? { nil }
    func snapshots(of guest: VirtualGuest) async throws -> [GuestSnapshot] { throw BackendError.notSupported }
    func createSnapshot(of guest: VirtualGuest, name: String, description: String, includeMemory: Bool, progress: @escaping ProgressHandler) async throws {
        throw BackendError.notSupported
    }
    func rollback(_ guest: VirtualGuest, to snapshot: String, progress: @escaping ProgressHandler) async throws { throw BackendError.notSupported }
    func deleteSnapshot(_ snapshot: String, of guest: VirtualGuest, progress: @escaping ProgressHandler) async throws { throw BackendError.notSupported }
    func updateMethod(for guest: VirtualGuest) async throws -> GuestUpdateMethod? { throw BackendError.notSupported }
    func openConsole(of guest: VirtualGuest, columns: Int, rows: Int) async throws -> any ConsoleSession { throw BackendError.notSupported }
    func securityReport() async throws -> SecurityScanReport { throw BackendError.notSupported }
    func startSecurityScan() async throws { throw BackendError.notSupported }
    func containerDetails(_ name: String) async throws -> ContainerDetails { throw BackendError.notSupported }
    func containerImages() async throws -> [ContainerImage] { throw BackendError.notSupported }
    func containerNetworks() async throws -> [ContainerNetwork] { throw BackendError.notSupported }
    func pullImage(_ repository: String, tag: String, progress: @escaping ProgressHandler) async throws { throw BackendError.notSupported }
    func deleteImage(_ repository: String, tag: String) async throws { throw BackendError.notSupported }
    func pendingRestart() async throws -> PendingRestart? { throw BackendError.notSupported }
    func upsStatus() async throws -> UPSInfo? { throw BackendError.notSupported }
    func certificates() async throws -> [CertificateItem] { throw BackendError.notSupported }
    func blockedAddresses() async throws -> [BlockedAddress] { throw BackendError.notSupported }
    func unblock(_ address: String) async throws { throw BackendError.notSupported }
    func scheduledTasks() async throws -> [ScheduledTask] { throw BackendError.notSupported }
    func runs(ofTask task: ScheduledTask) async throws -> [ScheduledTaskRun] { throw BackendError.notSupported }
    func run(_ task: ScheduledTask) async throws { throw BackendError.notSupported }
    func rename(_ path: String, to name: String) async throws { throw BackendError.notSupported }
    func searchFiles(_ text: String, in folders: [String]) async throws -> FileSearchResult { throw BackendError.notSupported }
    func fileDetails(_ path: String) async throws -> FileDetails { throw BackendError.notSupported }
    func folderSize(_ path: String, progress: @escaping @Sendable (FolderSize) -> Void) async throws -> FolderSize { throw BackendError.notSupported }
    func checksum(ofFile path: String) async throws -> String { throw BackendError.notSupported }
    func download(_ path: String, to destination: URL, progress: @escaping ProgressHandler) async throws { throw BackendError.notSupported }
    func upload(_ file: URL, named name: String, to folder: String, replacing: Bool, progress: @escaping ProgressHandler) async throws {
        throw BackendError.notSupported
    }
}
