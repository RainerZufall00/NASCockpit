import Foundation

/// Combined progress of the operations that go on in the background, for the one system task that covers them all.
public struct ContinuedWorkProgress: Sendable, Equatable {
    /// 0…1 over all operations since the task began, also those already finished.
    public let fraction: Double
    public let finished: Int
    public let total: Int
    /// The operation to name: the first one running, else the next in the queue.
    public let current: OperationCenter.Operation?
    /// Cancelled ones do not count: the user knows about them.
    public let hasFailures: Bool

    public var isFinished: Bool { finished == total }

    public init(_ operations: [OperationCenter.Operation], since start: Date, now: Date = .now) {
        let relevant = operations.filter { operation in
            guard operation.kind.continuesInBackground else { return false }
            return operation.finishedAt.map { $0 >= start } ?? true
        }
        total = relevant.count
        finished = relevant.count { $0.status.isFinished }
        fraction = relevant.isEmpty ? 1 : relevant.reduce(0) { $0 + Self.fraction(of: $1, now: now) } / Double(relevant.count)
        current = relevant.first { if case .running = $0.status { true } else { false } } ?? relevant.first { $0.status == .queued }
        hasFailures = relevant.contains { operation in
            if case .failed(let error) = operation.status { error != .cancelled } else { false }
        }
    }

    /// iOS ends a task that reports no progress. Where the NAS tells none (a folder is zipped while it is sent),
    /// the time stands in for it: half after a minute, never complete.
    private static func fraction(of operation: OperationCenter.Operation, now: Date) -> Double {
        switch operation.status {
        case .queued: return 0
        case .running(let progress?): return progress
        case .running(nil):
            let seconds = max(0, now.timeIntervalSince(operation.startedAt ?? now))
            return seconds / (seconds + 60)
        case .succeeded, .failed: return 1
        }
    }
}
