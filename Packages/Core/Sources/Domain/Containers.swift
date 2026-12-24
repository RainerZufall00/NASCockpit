import Foundation

public enum ContainerStatus: String, Sendable, Hashable, Codable {
    case running, stopped, exited, paused, restarting, created, unknown

    public var isRunning: Bool { self == .running || self == .restarting }
}

public struct ContainerItem: Identifiable, Sendable, Hashable, Codable {
    /// DSM addresses containers by name.
    public var id: String { name }
    public var name: String
    public var image: String?
    public var status: ContainerStatus
    public var exitCode: Int?
    public var startedAt: Date?
    public var cpuPercent: Double?
    public var memoryBytes: Int64?
    public var projectName: String?

    public init(name: String, image: String? = nil, status: ContainerStatus, exitCode: Int? = nil, startedAt: Date? = nil, cpuPercent: Double? = nil, memoryBytes: Int64? = nil, projectName: String? = nil) {
        self.name = name
        self.image = image
        self.status = status
        self.exitCode = exitCode
        self.startedAt = startedAt
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.projectName = projectName
    }

    /// Stopped with an exit code other than 0. A clean stop (exit code 0) is not a failure.
    public var hasFailed: Bool {
        !status.isRunning && (exitCode ?? 0) != 0
    }
}

public enum ProjectStatus: String, Sendable, Hashable, Codable {
    case running, stopped, partial, unknown
}

public struct ComposeProject: Identifiable, Sendable, Hashable, Codable {
    public var id: String
    public var name: String
    public var status: ProjectStatus
    public var containerNames: [String]
    public var path: String?

    public init(id: String, name: String, status: ProjectStatus, containerNames: [String], path: String? = nil) {
        self.id = id
        self.name = name
        self.status = status
        self.containerNames = containerNames
        self.path = path
    }
}

public enum ContainerAction: String, Sendable, Hashable, CaseIterable {
    case start, stop, restart
}

/// Compose projects in the MVP: start, stop and rebuild. A compose.yaml editor comes later.
public enum ProjectAction: String, Sendable, Hashable, CaseIterable {
    case start, stop, rebuild
}

/// Configuration of one container (`docker inspect`). Environment values often hold passwords:
/// never log, cache or export them.
public struct ContainerDetails: Sendable, Hashable {
    public struct Port: Sendable, Hashable, Identifiable {
        /// "8200/tcp"
        public var container: String
        /// `nil` when the port is not published on the NAS.
        public var host: String?
        public var id: String { "\(host ?? "-")>\(container)" }

        public init(container: String, host: String?) {
            self.container = container
            self.host = host
        }
    }

    public struct Mount: Sendable, Hashable, Identifiable {
        public var source: String
        public var destination: String
        public var isReadOnly: Bool
        public var id: String { destination }

        public init(source: String, destination: String, isReadOnly: Bool) {
            self.source = source
            self.destination = destination
            self.isReadOnly = isReadOnly
        }
    }

    public struct Variable: Sendable, Hashable, Identifiable {
        public var name: String
        public var value: String
        public var id: String { name }

        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    public struct Network: Sendable, Hashable, Identifiable {
        public var name: String
        public var address: String?
        public var id: String { name }

        public init(name: String, address: String?) {
            self.name = name
            self.address = address
        }
    }

    public var ports: [Port]
    public var mounts: [Mount]
    public var environment: [Variable]
    public var networks: [Network]
    /// "always", "unless-stopped", "on-failure", "no"
    public var restartPolicy: String?
    /// Health check result: "healthy", "unhealthy", "starting". `nil` without a health check.
    public var health: String?
    public var restartCount: Int?
    public var created: Date?

    public init(ports: [Port] = [], mounts: [Mount] = [], environment: [Variable] = [], networks: [Network] = [], restartPolicy: String? = nil, health: String? = nil, restartCount: Int? = nil, created: Date? = nil) {
        self.ports = ports
        self.mounts = mounts
        self.environment = environment
        self.networks = networks
        self.restartPolicy = restartPolicy
        self.health = health
        self.restartCount = restartCount
        self.created = created
    }
}

/// One tag of a local image.
public struct ContainerImage: Identifiable, Sendable, Hashable {
    public var repository: String
    public var tag: String
    public var sizeBytes: Int64?
    public var created: Date?
    /// The registry has a newer image for this tag.
    public var hasUpdate: Bool
    /// Containers created from this tag, running or not.
    public var usedBy: [String]

    public var id: String { reference }
    /// "caddy:alpine"
    public var reference: String { "\(repository):\(tag)" }

    public init(repository: String, tag: String, sizeBytes: Int64? = nil, created: Date? = nil, hasUpdate: Bool = false, usedBy: [String] = []) {
        self.repository = repository
        self.tag = tag
        self.sizeBytes = sizeBytes
        self.created = created
        self.hasUpdate = hasUpdate
        self.usedBy = usedBy
    }

    /// Splits what the user typed: "grafana/grafana", "nginx:1.27", "ghcr.io:443/a/b:tag". `nil` when it is not a name.
    public static func parse(_ text: String) -> (repository: String, tag: String)? {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains(where: \.isWhitespace), !name.contains("@") else { return nil }
        // A colon before the last slash belongs to a registry port.
        let start = name.lastIndex(of: "/") ?? name.startIndex
        guard let colon = name[start...].firstIndex(of: ":") else { return (name, "latest") }
        let repository = String(name[..<colon])
        let tag = String(name[name.index(after: colon)...])
        guard !repository.isEmpty, !repository.hasSuffix("/"), !tag.isEmpty else { return nil }
        return (repository, tag)
    }
}

public struct ContainerNetwork: Identifiable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var driver: String?
    public var subnet: String?
    public var gateway: String?
    public var containerNames: [String]

    public init(id: String, name: String, driver: String? = nil, subnet: String? = nil, gateway: String? = nil, containerNames: [String] = []) {
        self.id = id
        self.name = name
        self.driver = driver
        self.subnet = subnet
        self.gateway = gateway
        self.containerNames = containerNames
    }
}

public struct ContainerLogLine: Identifiable, Sendable, Hashable {
    public var id: Int
    public var date: Date?
    public var stream: String?
    public var text: String

    public init(id: Int, date: Date?, stream: String?, text: String) {
        self.id = id
        self.date = date
        self.stream = stream
        self.text = text
    }
}

/// Groups of write actions. If DSM rejects one with 105 (no permission), the UI hides it for that NAS.
public enum WriteAction: String, Sendable, Hashable, CaseIterable {
    case packageControl, packageUpdate, systemUpdate, containerControl, projectControl
    case updateSettings, userControl, terminal, power, fileTransfer, createFolder, deleteFiles, backupControl
    case snapshot, replicationSync
    /// Start, stop, shut down, reboot virtual machines and containers (Proxmox).
    case guestControl
    /// Create, roll back and delete snapshots of VMs and containers (Proxmox).
    case guestSnapshot
    /// Refresh the server's list of available updates (Proxmox `apt update`, DSM package catalog).
    case refreshCatalog
    /// Start a Security Advisor scan (DSM).
    case securityScan
    case uploadFiles, renameFiles
    /// Remove an address from DSM's block list.
    case unblockAddress
    case runTask
    /// Download and delete container images.
    case imageControl
    /// Check stored backups (Proxmox Backup Server).
    case verifyBackups
}

/// Progress 0…1, or `nil` when the step has no measurable progress.
public typealias ProgressHandler = @Sendable (Double?) -> Void
