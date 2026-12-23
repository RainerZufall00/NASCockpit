import Foundation
import Observation
import Domain

@MainActor
@Observable
public final class DashboardViewModel {
    public struct Sample: Identifiable, Hashable {
        public var id: Date { date }
        public let date: Date
        public let cpu: Double
        public let memory: Double
        public let rx: Double
        public let tx: Double
    }

    public let serverName: String
    public private(set) var snapshot: SystemSnapshot?
    public private(set) var history: [Sample] = []
    public private(set) var error: BackendError?
    public private(set) var ups: UPSInfo?
    public private(set) var pendingRestart: PendingRestart?

    /// Base polling interval while the dashboard is visible (doubled in Low Power Mode).
    public var baseInterval: Duration = .seconds(4)
    /// Keep the last minutes in memory only.
    private let historyWindow: TimeInterval = 300

    @ObservationIgnored let backend: any ServerBackend
    /// The UPS changes rarely, so it is not read with every poll.
    @ObservationIgnored private var nextUPSRead: Date = .distantPast
    private let upsInterval: TimeInterval = 30
    /// The host reads its whole package list for this, so not often.
    @ObservationIgnored private var nextRestartRead: Date = .distantPast
    private let restartInterval: TimeInterval = 300

    public init(backend: any ServerBackend, serverName: String) {
        self.backend = backend
        self.serverName = serverName
    }

    /// `readsEverything`: also what is otherwise only read now and then (pull to refresh, after an operation).
    public func refresh(readsEverything: Bool = false) async {
        if readsEverything { nextRestartRead = .distantPast }
        do {
            let snapshot = try await backend.systemSnapshot()
            // The host has restarted since the last poll.
            if let before = self.snapshot?.uptime, let uptime = snapshot.uptime, uptime < before { nextRestartRead = .distantPast }
            apply(snapshot)
            // Only with a working connection, otherwise the first answer would come minutes later.
            await refreshRestart()
        } catch {
            let mapped = BackendError(error)
            if mapped != .cancelled { self.error = mapped }
        }
        await refreshUPS()
    }

    /// The user ignored the kernel.
    public func hideRestart() { pendingRestart = nil }

    private func refreshRestart() async {
        guard Date.now >= nextRestartRead else { return }
        nextRestartRead = .now.addingTimeInterval(restartInterval)
        do {
            pendingRestart = try await backend.restartHint()
        } catch {
            // Not offered, no permission or a failed read: keep what is known.
        }
    }

    private func refreshUPS() async {
        guard Date.now >= nextUPSRead, await backend.capabilities().contains(.ups) else { return }
        nextUPSRead = .now.addingTimeInterval(upsInterval)
        if let answer = try? await backend.upsStatus() { ups = answer }
    }

    /// Polls until the task is cancelled (view disappears or app goes to the background).
    public func runPolling() async {
        while !Task.isCancelled {
            await refresh()
            let interval = ProcessInfo.processInfo.isLowPowerModeEnabled ? baseInterval * 2 : baseInterval
            try? await Task.sleep(for: interval)
        }
    }

    func apply(_ snapshot: SystemSnapshot) {
        self.snapshot = snapshot
        error = nil
        history.append(Sample(
            date: snapshot.capturedAt,
            cpu: snapshot.cpuLoad ?? 0,
            memory: snapshot.memoryUsage ?? 0,
            rx: snapshot.network?.rxBytesPerSecond ?? 0,
            tx: snapshot.network?.txBytesPerSecond ?? 0
        ))
        let cutoff = snapshot.capturedAt.addingTimeInterval(-historyWindow)
        history.removeAll { $0.date < cutoff }
    }
}
