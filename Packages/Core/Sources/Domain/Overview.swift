import Foundation

// Read-only facts next to the dashboard values: storage pools, UPS and certificates.

/// A storage pool (RAID) and what the NAS is doing with it right now.
public struct StoragePoolInfo: Identifiable, Sendable, Hashable, Codable {
    public enum Activity: String, Sendable, Hashable, Codable {
        /// Repair or rebuild after a drive was replaced.
        case repairing
        case expanding
        case migrating
        /// Data scrubbing or a parity consistency check.
        case checking
        /// The NAS is busy with the pool, but not with something the app knows.
        case other
    }

    public var id: String
    public var name: String
    /// Readable RAID type, e.g. "SHR", "RAID 5".
    public var raidType: String?
    public var status: HealthStatus
    /// `nil` when nothing is running.
    public var activity: Activity?
    /// 0…1, `nil` when the NAS reports none.
    public var progress: Double?
    /// Seconds, `nil` when the NAS does not estimate it.
    public var remainingTime: TimeInterval?

    public init(id: String, name: String, raidType: String? = nil, status: HealthStatus, activity: Activity? = nil, progress: Double? = nil, remainingTime: TimeInterval? = nil) {
        self.id = id
        self.name = name
        self.raidType = raidType
        self.status = status
        self.activity = activity
        self.progress = progress
        self.remainingTime = remainingTime
    }
}

/// An uninterruptible power supply connected to the NAS (USB, SNMP or another NAS).
public struct UPSInfo: Sendable, Hashable, Codable {
    public enum Power: String, Sendable, Hashable, Codable {
        case online, onBattery, lowBattery, unknown

        public var isOnBattery: Bool { self == .onBattery || self == .lowBattery }
    }

    public var name: String
    public var power: Power
    /// 0…1
    public var charge: Double?
    /// Seconds the battery would last.
    public var runtime: TimeInterval?

    public init(name: String, power: Power, charge: Double? = nil, runtime: TimeInterval? = nil) {
        self.name = name
        self.power = power
        self.charge = charge
        self.runtime = runtime
    }
}

/// A TLS certificate installed on the NAS.
public struct CertificateItem: Identifiable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var issuer: String?
    public var alternativeNames: [String]
    public var validUntil: Date?
    public var isDefault: Bool
    /// Services that use it, as DSM names them.
    public var services: [String]

    public init(id: String, name: String, issuer: String? = nil, alternativeNames: [String] = [], validUntil: Date? = nil, isDefault: Bool = false, services: [String] = []) {
        self.id = id
        self.name = name
        self.issuer = issuer
        self.alternativeNames = alternativeNames
        self.validUntil = validUntil
        self.isDefault = isDefault
        self.services = services
    }

    /// Let's Encrypt certificates are renewed 30 days before they expire, so less than this means the renewal failed.
    public static let warningPeriod: TimeInterval = 14 * 86_400

    public func isExpired(at date: Date = .now) -> Bool {
        validUntil.map { $0 <= date } ?? false
    }

    public func expiresSoon(at date: Date = .now) -> Bool {
        validUntil.map { $0.timeIntervalSince(date) < Self.warningPeriod } ?? false
    }

    /// An unused certificate that expires harms nobody.
    public var isInUse: Bool { isDefault || !services.isEmpty }
}
