import Foundation
import Observation

/// Runs write operations (updates, start/stop, DSM update) independently of the visible screen.
///
/// Operations on the same NAS run one after another; different NAS run in parallel.
@MainActor
@Observable
public final class OperationCenter {
    public enum Kind: Hashable, Sendable {
        case packageUpdate(packageID: String)
        case packageStart(packageID: String)
        case packageStop(packageID: String)
        case systemUpdate
        case container(ContainerAction, name: String)
        case project(ProjectAction, id: String)
        case power(PowerAction)
        case fileTransfer(TransferMode, path: String)
        case fileDelete(path: String)
        case fileUpload(folder: String, name: String)
        case fileDownload(path: String)
        case guest(GuestAction, id: String)
        case guestSnapshot(GuestSnapshotAction, guestID: String, name: String)
        case guestBackup(guestID: String)
        case refreshCatalog
        case backup(BackupControl, taskID: String)
        case snapshot(share: String)
        case replicationSync(planID: String)
        case securityScan
        case taskRun(taskID: Int)
        case imagePull(String)
        case imageDelete(String)
        /// `target`: ID of the backup group, plus the time for a single backup.
        case verifyBackup(target: String)
        case deleteBackup(target: String)

        /// Stopping a transfer leaves nothing half done on the NAS; everything else runs to its end.
        public var isCancellable: Bool {
            switch self {
            case .fileUpload, .fileDownload: true
            default: false
            }
        }

        /// Goes on while another app is in front (see `ContinuedWorkProgress`): transfers take long, and a selection
        /// of updates only moves on to the next package while the app runs.
        public var continuesInBackground: Bool {
            switch self {
            case .fileUpload, .fileDownload, .packageUpdate: true
            default: false
            }
        }
    }

    public enum Status: Hashable, Sendable {
        case queued
        case running(progress: Double?)
        case succeeded
        case failed(BackendError)

        public var isFinished: Bool {
            switch self {
            case .succeeded, .failed: true
            case .queued, .running: false
            }
        }
    }

    public struct Operation: Identifiable, Hashable, Sendable {
        public let id: UUID
        public let serverID: ServerID
        public let serverName: String
        public let kind: Kind
        public let title: String
        public internal(set) var status: Status
        public let createdAt: Date
        public internal(set) var startedAt: Date?
        public internal(set) var finishedAt: Date?
    }

    public typealias Work = @Sendable (_ progress: @escaping ProgressHandler) async throws -> Void

    public private(set) var operations: [Operation] = []
    /// Increments whenever an operation finishes. Views use it with `onChange` to reload.
    public private(set) var completedCount = 0

    /// Face ID / passcode confirmation, injected by the app (features don't depend on SecurityKit).
    @ObservationIgnored public var authorize: @MainActor (_ reason: String) async -> Bool = { _ in true }
    /// Called when an operation leaves the queue and begins.
    @ObservationIgnored public var onStart: @MainActor (Operation) -> Void = { _ in }
    /// Called after every operation, e.g. to refresh update counts.
    @ObservationIgnored public var onFinish: @MainActor (Operation) -> Void = { _ in }

    @ObservationIgnored private var tails: [ServerID: Task<Void, Never>] = [:]
    /// The running work of operations that can be cancelled.
    @ObservationIgnored private var running: [UUID: Task<Void, any Error>] = [:]

    public init() {}

    public var active: [Operation] { operations.filter { !$0.status.isFinished } }

    /// Latest operation of this kind on this NAS.
    public func latest(_ kind: Kind, on serverID: ServerID) -> Operation? {
        operations.last { $0.serverID == serverID && $0.kind == kind }
    }

    public func isBusy(_ kind: Kind, on serverID: ServerID) -> Bool {
        latest(kind, on: serverID).map { !$0.status.isFinished } ?? false
    }

    /// Running or queued operation of this kind, or one that failed (shown until cleared or retried).
    public func visible(_ kind: Kind, on serverID: ServerID) -> Operation? {
        guard let operation = latest(kind, on: serverID) else { return nil }
        if case .succeeded = operation.status { return nil }
        return operation
    }

    public func hasActiveOperations(on serverID: ServerID) -> Bool {
        operations.contains { $0.serverID == serverID && !$0.status.isFinished }
    }

    /// `waits: false` starts at once instead of after the other operations of this NAS. Only for reads.
    @discardableResult
    public func enqueue(
        serverID: ServerID, serverName: String, kind: Kind, title: String, waits: Bool = true, work: @escaping Work
    ) -> UUID {
        let operation = Operation(id: UUID(), serverID: serverID, serverName: serverName, kind: kind, title: title, status: .queued, createdAt: .now)
        operations.append(operation)
        let id = operation.id
        let previous = waits ? tails[serverID] : nil
        let task = Task { [weak self] in
            await previous?.value
            guard let self, self.operations.contains(where: { $0.id == id }) else { return }
            self.update(id) {
                $0.status = .running(progress: nil)
                $0.startedAt = .now
            }
            if let started = self.operations.first(where: { $0.id == id }) { self.onStart(started) }
            let progress: ProgressHandler = { [weak self] value in
                Task { @MainActor in self?.reportProgress(value, for: id) }
            }
            let job = Task { try await work(progress) }
            if kind.isCancellable { self.running[id] = job }
            defer { self.running[id] = nil }
            do {
                try await job.value
                self.update(id) {
                    $0.status = .succeeded
                    $0.finishedAt = .now
                }
            } catch {
                self.update(id) {
                    $0.status = .failed(BackendError(error))
                    $0.finishedAt = .now
                }
            }
            self.completedCount += 1
            if let finished = self.operations.first(where: { $0.id == id }) {
                self.onFinish(finished)
            }
        }
        if waits { tails[serverID] = task }
        return id
    }

    /// Stops a cancellable operation. One that has not started yet is dropped from the queue.
    public func cancel(_ id: UUID) {
        guard let operation = operations.first(where: { $0.id == id }), operation.kind.isCancellable else { return }
        if operation.status == .queued {
            operations.removeAll { $0.id == id }
        } else {
            running[id]?.cancel()
        }
    }

    /// Waits until all queued operations of a NAS are done (used by tests and the bulk flow).
    public func waitUntilIdle(_ serverID: ServerID) async {
        await tails[serverID]?.value
    }

    public func clearFinished() {
        operations.removeAll { $0.status.isFinished }
    }

    private func reportProgress(_ value: Double?, for id: UUID) {
        update(id) { operation in
            guard case .running = operation.status else { return }
            operation.status = .running(progress: value.map { min(1, max(0, $0)) })
        }
    }

    private func update(_ id: UUID, _ change: (inout Operation) -> Void) {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        change(&operations[index])
    }
}
