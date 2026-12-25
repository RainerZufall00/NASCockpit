import Foundation
import Synchronization
import Testing
@testable import Domain

final class Timeline: Sendable {
    private let entries = Mutex<[String]>([])
    var all: [String] { entries.withLock { $0 } }
    func log(_ entry: String) { entries.withLock { $0.append(entry) } }
}

@MainActor
@Suite("Operation center")
struct OperationCenterTests {
    let serverA = UUID()
    let serverB = UUID()

    @Test func runsSequentiallyPerNASAndInParallelAcrossNAS() async {
        let center = OperationCenter()
        let timeline = Timeline()

        func work(_ name: String, _ duration: Duration) -> OperationCenter.Work {
            { _ in
                timeline.log("start \(name)")
                try await Task.sleep(for: duration)
                timeline.log("end \(name)")
            }
        }

        center.enqueue(serverID: serverA, serverName: "A", kind: .packageUpdate(packageID: "a1"), title: "a1", work: work("a1", .milliseconds(60)))
        center.enqueue(serverID: serverA, serverName: "A", kind: .packageUpdate(packageID: "a2"), title: "a2", work: work("a2", .milliseconds(10)))
        center.enqueue(serverID: serverB, serverName: "B", kind: .packageUpdate(packageID: "b1"), title: "b1", work: work("b1", .milliseconds(10)))

        await center.waitUntilIdle(serverA)
        await center.waitUntilIdle(serverB)

        let events = timeline.all
        let index = { (entry: String) in events.firstIndex(of: entry) ?? -1 }
        // Same NAS: a2 starts only after a1 ended.
        #expect(index("start a2") > index("end a1"))
        // Other NAS: b1 does not wait for a1.
        #expect(index("start b1") < index("end a1"))
        #expect(center.operations.allSatisfy { $0.status == .succeeded })
        #expect(center.completedCount == 3)
    }

    @Test func failureDoesNotStopTheQueue() async {
        let center = OperationCenter()
        center.enqueue(serverID: serverA, serverName: "A", kind: .systemUpdate, title: "fails") { _ in
            throw BackendError.actionNotPermitted
        }
        center.enqueue(serverID: serverA, serverName: "A", kind: .packageStart(packageID: "x"), title: "works") { _ in }
        await center.waitUntilIdle(serverA)

        #expect(center.latest(.systemUpdate, on: serverA)?.status == .failed(.actionNotPermitted))
        #expect(center.visible(.systemUpdate, on: serverA) != nil)
        #expect(center.latest(.packageStart(packageID: "x"), on: serverA)?.status == .succeeded)
        #expect(center.visible(.packageStart(packageID: "x"), on: serverA) == nil)
        #expect(!center.hasActiveOperations(on: serverA))
    }

    @Test func reportsProgressAndBusyState() async throws {
        let center = OperationCenter()
        let gate = AsyncStream.makeStream(of: Void.self)
        let kind = OperationCenter.Kind.packageUpdate(packageID: "p")

        center.enqueue(serverID: serverA, serverName: "A", kind: kind, title: "p") { progress in
            progress(0.5)
            for await _ in gate.stream { break }
        }
        #expect(center.isBusy(kind, on: serverA))

        // Progress arrives asynchronously on the main actor.
        for _ in 0..<50 {
            if case .running(let value?) = center.latest(kind, on: serverA)?.status, value == 0.5 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(center.latest(kind, on: serverA)?.status == .running(progress: 0.5))

        gate.continuation.yield()
        gate.continuation.finish()
        await center.waitUntilIdle(serverA)
        #expect(!center.isBusy(kind, on: serverA))
        center.clearFinished()
        #expect(center.operations.isEmpty)
    }

    @Test func cancelsUploadsOnly() async throws {
        let center = OperationCenter()
        let timeline = Timeline()
        let upload = center.enqueue(serverID: serverA, serverName: "A", kind: .fileUpload(folder: "/photo", name: "a.mov"), title: "a") { _ in
            timeline.log("running")
            try await Task.sleep(for: .seconds(30))
        }
        let waiting = center.enqueue(serverID: serverA, serverName: "A", kind: .fileUpload(folder: "/photo", name: "b.mov"), title: "b") { _ in timeline.log("never") }
        let delete = center.enqueue(serverID: serverA, serverName: "A", kind: .fileDelete(path: "/photo/c"), title: "c") { _ in timeline.log("deleted") }
        while timeline.all.isEmpty { try await Task.sleep(for: .milliseconds(1)) }

        center.cancel(waiting)
        center.cancel(delete)
        center.cancel(upload)
        await center.waitUntilIdle(serverA)

        #expect(timeline.all == ["running", "deleted"])
        #expect(center.operations.map(\.id) == [upload, delete])
        #expect(center.operations[0].status == .failed(.cancelled))
        #expect(center.operations[1].status == .succeeded)
    }

    @Test func downloadDoesNotWaitForTheQueue() async throws {
        let center = OperationCenter()
        var started: [String] = []
        center.onStart = { started.append($0.title) }
        let gate = AsyncStream.makeStream(of: Void.self)
        center.enqueue(serverID: serverA, serverName: "A", kind: .fileUpload(folder: "/photo", name: "a.mov"), title: "a") { _ in
            for await _ in gate.stream { break }
        }
        center.enqueue(serverID: serverA, serverName: "A", kind: .fileUpload(folder: "/photo", name: "b.mov"), title: "b") { _ in }
        let download = center.enqueue(serverID: serverA, serverName: "A", kind: .fileDownload(path: "/photo/c"), title: "c", waits: false) { _ in }
        while center.operations.first(where: { $0.id == download })?.status != .succeeded { try await Task.sleep(for: .milliseconds(1)) }
        #expect(started == ["a", "c"])

        gate.continuation.finish()
        await center.waitUntilIdle(serverA)
        #expect(started == ["a", "c", "b"])
    }

    @Test func progressOfContinuedWork() async throws {
        let center = OperationCenter()
        let start = Date.now
        #expect(ContinuedWorkProgress(center.operations, since: start).isFinished)
        let gate = AsyncStream.makeStream(of: Void.self)
        center.enqueue(serverID: serverA, serverName: "A", kind: .fileUpload(folder: "/photo", name: "a.mov"), title: "a") { progress in
            progress(0.5)
            for await _ in gate.stream { break }
        }
        center.enqueue(serverID: serverA, serverName: "A", kind: .fileUpload(folder: "/photo", name: "b.mov"), title: "b") { _ in throw BackendError.unreachable }
        center.enqueue(serverID: serverA, serverName: "A", kind: .fileDelete(path: "/photo/c"), title: "c") { _ in }
        while center.operations[0].status != .running(progress: 0.5) { try await Task.sleep(for: .milliseconds(1)) }

        let running = ContinuedWorkProgress(center.operations, since: start)
        #expect(running.fraction == 0.25)
        #expect(running.total == 2 && running.finished == 0 && running.current?.title == "a")

        gate.continuation.finish()
        await center.waitUntilIdle(serverA)
        let done = ContinuedWorkProgress(center.operations, since: start)
        #expect(done.isFinished && done.hasFailures && done.fraction == 1)
        // A later task starts from zero.
        #expect(ContinuedWorkProgress(center.operations, since: .now.addingTimeInterval(1)).total == 0)
    }

    @Test func unknownProgressStillMoves() async throws {
        let center = OperationCenter()
        let id = center.enqueue(serverID: serverA, serverName: "A", kind: .fileDownload(path: "/photo"), title: "zip", waits: false) { _ in
            try await Task.sleep(for: .seconds(30))
        }
        while center.operations[0].startedAt == nil { try await Task.sleep(for: .milliseconds(1)) }
        let start = try #require(center.operations[0].startedAt)
        let values = [0.0, 60, 600].map { ContinuedWorkProgress(center.operations, since: start, now: start.addingTimeInterval($0)).fraction }
        #expect(values[0] == 0 && values[1] == 0.5 && values[2] > 0.9 && values[2] < 1)
        center.cancel(id)
    }
}
