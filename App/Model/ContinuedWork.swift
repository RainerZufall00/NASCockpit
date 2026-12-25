import BackgroundTasks
import UIKit
import Domain

/// Keeps transfers and package updates going while another app is in front. iOS shows them as a Live Activity with
/// progress and a stop button (`BGContinuedProcessingTask`); the operations themselves run as always. When iOS
/// refuses or ends the task, the app is back to the seconds of `AppModel.keepRunningWhileOperationsActive`.
@MainActor
final class ContinuedWork {
    /// Registered in Info.plist, has to begin with the bundle ID.
    private static let identifier = "com.nascockpit.app.transfers"
    private static let units: Int64 = 1_000_000

    private weak var manager: ConnectionManager?
    /// From the request until the end of the task: one task covers everything that is running.
    private var isRequested = false
    private var isExpired = false

    /// Must run before the app has finished launching.
    func register() {
        _ = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { [weak self] task in
            nonisolated(unsafe) let launched = task
            MainActor.assumeIsolated {
                guard let self, let work = launched as? BGContinuedProcessingTask else { return launched.setTaskCompleted(success: false) }
                self.run(work)
            }
        }
    }

    /// Called when an operation starts and when the app comes on screen: iOS accepts a request only from there.
    func requestIfNeeded(for manager: ConnectionManager) {
        guard !isRequested, Self.isNeeded(manager) else { return }
        isRequested = true
        Task {
            // Most files are done before iOS has drawn anything.
            try? await Task.sleep(for: .seconds(2))
            guard Self.isNeeded(manager), UIApplication.shared.applicationState != .background else {
                isRequested = false
                return
            }
            self.manager = manager
            let progress = ContinuedWorkProgress(manager.operations.operations, since: .now)
            let request = BGContinuedProcessingTaskRequest(identifier: Self.identifier, title: title(progress), subtitle: subtitle(progress))
            // Now or never: a queued task might start long after the transfer.
            request.strategy = .fail
            do {
                try BGTaskScheduler.shared.submit(request)
            } catch {
                isRequested = false
            }
        }
    }

    private static func isNeeded(_ manager: ConnectionManager) -> Bool {
        manager.operations.active.contains(where: \.kind.continuesInBackground)
    }

    private func run(_ task: BGContinuedProcessingTask) {
        isExpired = false
        // Not on the main thread, so the closure must not inherit the main actor.
        task.expirationHandler = { @Sendable [weak self] in
            Task { @MainActor [weak self] in self?.isExpired = true }
        }
        task.progress.totalUnitCount = Self.units
        Task {
            let start = Date.now
            var lastContact = start
            var hasFailures = false
            while !isExpired, let manager {
                let progress = ContinuedWorkProgress(manager.operations.operations, since: start)
                hasFailures = progress.hasFailures
                task.progress.completedUnitCount = Int64(progress.fraction * Double(Self.units))
                if progress.isFinished { break }
                if task.title != title(progress) || task.subtitle != subtitle(progress) {
                    task.updateTitle(title(progress), subtitle: subtitle(progress))
                }
                if Date.now.timeIntervalSince(lastContact) > 5 * 60 {
                    lastContact = .now
                    keepSessionsAlive(manager)
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            if isExpired { stopTransfers() }
            task.setTaskCompleted(success: !isExpired && !hasFailures)
            isRequested = false
        }
    }

    /// The user tapped "Stop" in the Live Activity, or iOS needs the resources. Without the task the connections would
    /// break anyway, so end the transfers cleanly. With the app on screen they simply go on.
    private func stopTransfers() {
        guard UIApplication.shared.applicationState != .active, let operations = manager?.operations else { return }
        for operation in operations.active.reversed() where operation.kind.continuesInBackground {
            operations.cancel(operation.id)
        }
    }

    /// DSM ends an idle session (15 minutes by default), and one long upload counts as idle. Signing in again would
    /// need Face ID, which is not possible in the background: the next upload in the queue would fail.
    private func keepSessionsAlive(_ manager: ConnectionManager) {
        let servers = Set(manager.operations.active.filter(\.kind.continuesInBackground).map(\.serverID))
        for id in servers {
            guard let backend = manager.backend(for: id) else { continue }
            Task { _ = try? await backend.systemSnapshot() }
        }
    }

    private func title(_ progress: ContinuedWorkProgress) -> String {
        progress.current?.title ?? String(localized: "Finishing")
    }

    private func subtitle(_ progress: ContinuedWorkProgress) -> String {
        let server = progress.current?.serverName ?? ""
        guard progress.total > 1 else { return server }
        return String(localized: "\(progress.finished + 1) of \(progress.total) · \(server)")
    }
}
