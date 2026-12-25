import Foundation
import Testing
@testable import Domain

@Suite("Health events of guests and cluster nodes")
struct GuestHealthTests {
    private func guest(_ vmid: Int, _ status: GuestStatus, lock: String? = nil) -> VirtualGuest {
        VirtualGuest(id: "qemu/\(vmid)", vmid: vmid, name: "vm\(vmid)", node: "pve", kind: .virtualMachine, status: status, lock: lock)
    }

    private func evaluate(_ previous: HealthState?, _ guests: [VirtualGuest]? = nil, explained: Set<String> = [], nodes: [ClusterNode]? = nil) -> (state: HealthState, events: [HealthEvent]) {
        HealthEventDetector.evaluate(previous: previous, snapshot: nil, updates: nil, containers: nil, guests: guests, explainedStops: explained, nodes: nodes)
    }

    @Test func reportsAStopOnceUnlessATaskExplainsIt() {
        let first = evaluate(nil, [guest(1, .running), guest(2, .running), guest(3, .stopped)])
        #expect(first.events.isEmpty)
        #expect(first.state.guestsReadAt != nil)

        let now = [guest(1, .stopped), guest(2, .stopped), guest(3, .stopped)]
        #expect(first.state.newlyStopped(now).map(\.vmid) == [1, 2])
        let second = evaluate(first.state, now, explained: ["qemu/2"])
        #expect(second.events == [.guestStopped(name: "vm1", vmid: 1)])
        #expect(evaluate(second.state, now).events.isEmpty)

        let restarted = evaluate(second.state, [guest(1, .running)])
        #expect(evaluate(restarted.state, [guest(1, .stopped)]).events == [.guestStopped(name: "vm1", vmid: 1)])
    }

    /// Backup in stop mode, or a node that is offline: wait for a clear answer.
    @Test func waitsWhileTheStateIsUnclear() {
        let start = evaluate(nil, [guest(1, .running), guest(2, .running)])
        let unclear = evaluate(start.state, [guest(1, .stopped, lock: "backup"), guest(2, .unknown)])
        #expect(unclear.events.isEmpty)
        #expect(unclear.state.runningGuests == ["qemu/1", "qemu/2"])
        #expect(evaluate(unclear.state, [guest(1, .running), guest(2, .stopped)]).events == [.guestStopped(name: "vm2", vmid: 2)])
    }

    @Test func deletedAndPausedGuestsAreNoNews() {
        let start = evaluate(nil, [guest(1, .running), guest(2, .running)])
        let after = evaluate(start.state, [guest(2, .paused)])
        #expect(after.events.isEmpty)
        #expect(after.state.runningGuests.isEmpty)
    }

    @Test func nodesGoDownAndComeBack() {
        let up = [ClusterNode(name: "a", isOnline: true), ClusterNode(name: "b", isOnline: true)]
        let down = [ClusterNode(name: "a", isOnline: true), ClusterNode(name: "b", isOnline: false)]
        let first = evaluate(nil, nodes: up)
        #expect(first.events.isEmpty)
        let second = evaluate(first.state, nodes: down)
        #expect(second.events == [.nodeOffline("b")])
        #expect(evaluate(second.state, nodes: down).events.isEmpty)
        // Not read this time: nothing changes.
        #expect(evaluate(second.state).state.offlineNodes == ["b"])
        #expect(evaluate(second.state, nodes: up).events == [.nodeOnline("b")])
        // Removed from the cluster.
        #expect(evaluate(second.state, nodes: [ClusterNode(name: "a", isOnline: true)]).events.isEmpty)
    }

    @Test func stateOfAnOlderVersionStillLoads() throws {
        let state = try JSONDecoder().decode(HealthState.self, from: Data(#"{"runningContainers":["web"]}"#.utf8))
        #expect(state.runningGuests.isEmpty)
        #expect(state.guestsReadAt == nil)
        #expect(state.runningContainers == ["web"])
    }
}
