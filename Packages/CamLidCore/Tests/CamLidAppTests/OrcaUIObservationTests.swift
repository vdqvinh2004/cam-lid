import Foundation
import Testing
import CamLidCore
import CamLidCLI
@testable import CamLidApp

@Suite("Outside Orca UI observation", .serialized)
struct OrcaUIObservationTests {
    @Test(arguments: ["Working", "Monitoring background tasks", "Waiting for input", "Needs attention", "Done", "Idle",
                      "Blocked", "Interrupted", "Failed", "No recent update", "Couldn’t confirm", "PRIVATE", "working"])
    func exactAllowlistNeverTreatsArbitraryTextAsWork(_ label: String) {
        let result = OrcaUIState(statusLabel: label)
        let expected: OrcaUIState = ["Working", "Monitoring background tasks"].contains(label) ? .working
            : ["Waiting for input", "Needs attention"].contains(label) ? .waiting
            : ["Done", "Idle"].contains(label) ? .idle : .unknown
        #expect(result == expected)
        #expect(result.taskState != .completed && result.taskState != .failed)
    }

    @Test func missingTabsInvalidateIdleAndRetainUnknownWithoutClaimingCompletion() throws {
        var tracker = OrcaUITracker(); var store = RuntimeAgentStore()
        func ingest(_ snapshot: OrcaUISnapshot, now: Double) throws {
            for event in try tracker.consume(snapshot, now: now) { _ = try store.ingest(JSONEncoder().encode(event), now: now) }
        }
        try ingest(OrcaUISnapshot(statuses: [OrcaUIStatus(id: "a", state: .working), OrcaUIStatus(id: "b", state: .idle)], complete: true, observedAt: 1), now: 1)
        try ingest(OrcaUISnapshot(statuses: [], complete: false, observedAt: 2), now: 2)
        let unknown = store.tasks(now: 2)
        #expect(unknown.count == 2 && unknown.allSatisfy { $0.state == .unknown })
        let deadline = try #require(unknown.first { $0.runID == "a" }?.unknownUntilMonotonic)
        try ingest(OrcaUISnapshot(statuses: [], complete: false, observedAt: 3), now: 3)
        #expect(store.tasks(now: 3).first { $0.runID == "a" }?.unknownUntilMonotonic == deadline)
        #expect(store.tasks(now: 3).allSatisfy { $0.state != .completed })
    }

    /// A lost event leaves a gap. The store buffers the events after it, rejects them once its buffer is full, and never
    /// closes the gap, so the rejections repeat for as long as the tracker keeps its sequences: the loop seen in the app.
    @Test func aLostEventLeavesAGapTheStoreNeverCloses() throws {
        var tracker = OrcaUITracker(); var store = RuntimeAgentStore()
        func snapshot(_ tick: Int) -> OrcaUISnapshot {
            OrcaUISnapshot(statuses: [OrcaUIStatus(id: "meta-a", state: .working)], complete: true, observedAt: Double(tick))
        }
        var rejectedLate = 0
        for tick in 0..<200 {
            let events = try tracker.consume(snapshot(tick), now: Double(tick))
            if tick == 1 { continue }                              // the store rejected this event
            for event in events where (try? store.ingest(JSONEncoder().encode(event), now: Double(tick))) == nil {
                if tick >= 100 { rejectedLate += 1 }
            }
        }
        #expect(store.lastRejection == "reorderBufferFull")
        #expect(rejectedLate == 100)
    }

    /// The app restarts the tracker on a rejection. Its new epoch is taken as a fresh run, so the gap is closed for good.
    @Test func aNewEpochReadmitsARunAfterItsGap() throws {
        var tracker = OrcaUITracker(); var store = RuntimeAgentStore()
        func snapshot(_ tick: Int) -> OrcaUISnapshot {
            OrcaUISnapshot(statuses: [OrcaUIStatus(id: "meta-a", state: .working)], complete: true, observedAt: Double(tick))
        }
        for event in try tracker.consume(snapshot(0), now: 0) { _ = try store.ingest(JSONEncoder().encode(event), now: 0) }
        _ = try tracker.consume(snapshot(1), now: 1)              // lost
        for tick in 2..<100 {
            for event in try tracker.consume(snapshot(tick), now: Double(tick)) {
                _ = try? store.ingest(JSONEncoder().encode(event), now: Double(tick))
            }
        }
        #expect(store.lastRejection == "reorderBufferFull")
        tracker.restart()
        let fresh = try tracker.consume(snapshot(100), now: 100)
        #expect(fresh.allSatisfy { $0.epoch == 1 && $0.sequence == 0 })
        let outcomes = try fresh.map { try store.ingest(JSONEncoder().encode($0), now: 100) }
        #expect(outcomes == ["applied"])
        #expect(store.tasks(now: 100).first { $0.runID == "meta-a" }?.state == .working)
    }

    @Test func invalidSnapshotsAreTransactionalAndCapacityCannotDropKnownTabs() throws {
        var tracker = OrcaUITracker()
        let first = OrcaUISnapshot(statuses: [OrcaUIStatus(id: "a", state: .working)], complete: true, observedAt: 1)
        #expect(try tracker.consume(first, now: 1).first?.sequence == 0)
        #expect(throws: OrcaUIReadError.incomplete) { try tracker.consume(first, now: 3) }
        let duplicate = OrcaUISnapshot(statuses: [OrcaUIStatus(id: "a", state: .idle), OrcaUIStatus(id: "a", state: .idle)], complete: true, observedAt: 2)
        #expect(throws: OrcaUIReadError.incomplete) { try tracker.consume(duplicate, now: 2) }
        #expect(try tracker.consume(OrcaUISnapshot(statuses: [OrcaUIStatus(id: "a", state: .idle)], complete: true, observedAt: 2), now: 2).first?.sequence == 1)
        // A failed read keeps every known pane, so a full report plus the panes an incomplete one named fill the capacity.
        let known = [OrcaUIStatus(id: "a", state: .idle)] + (1..<OrcaPoller.maximumAgents).map { OrcaUIStatus(id: "b-\($0)", state: .idle) }
        _ = try tracker.consume(OrcaUISnapshot(statuses: known, complete: true, observedAt: 3), now: 3)
        let partial = (0..<OrcaPoller.maximumAgents).map { OrcaUIStatus(id: "c-\($0)", state: .idle) }
        _ = try tracker.consume(OrcaUISnapshot(statuses: partial, complete: false, observedAt: 3), now: 3)
        #expect(throws: OrcaUIReadError.capacity) {
            try tracker.consume(OrcaUISnapshot(statuses: [OrcaUIStatus(id: "overflow", state: .working)], complete: true, observedAt: 4), now: 4)
        }
        #expect(try tracker.consume(OrcaUISnapshot(statuses: [OrcaUIStatus(id: "a", state: .working)], complete: true, observedAt: 4), now: 4).first { $0.runID == "a" }?.state == .working)
    }

    /// Every Orca session opens a new pane. Closed panes are forgotten, so a day of agents never fills the capacity.
    @Test func closedPanesAreForgottenSoNewOnesKeepComing() throws {
        var tracker = OrcaUITracker()
        for batch in 0..<20 {
            let rows = (0..<20).map { OrcaUIStatus(id: "pane-\(batch)-\($0)", state: .working) }
            let events = try tracker.consume(OrcaUISnapshot(statuses: rows, complete: true, observedAt: Double(batch)), now: Double(batch))
            #expect(events.filter { $0.state == .working }.count == 20)
        }
        // An incomplete read forgets nothing: the panes come back on the next full report with their numbering.
        _ = try tracker.consume(OrcaUISnapshot(statuses: [], complete: false, observedAt: 20), now: 20)
        let back = (0..<20).map { OrcaUIStatus(id: "pane-19-\($0)", state: .working) }
        let events = try tracker.consume(OrcaUISnapshot(statuses: back, complete: true, observedAt: 21), now: 21)
        #expect(events.count == 20 && events.allSatisfy { $0.sequence == 2 })
    }

    @Test func parallelWorkAndFreshWorkCancelGraceWithoutResettingCap() throws {
        var tracker = OrcaUITracker(); var store = RuntimeAgentStore()
        var session = try ProtectionSession(id: "policy", requestedMode: .auto, armedClosedLid: true, startedAtMonotonic: 0, capDeadlineMonotonic: 7200)
        func health(_ lid: LidState) throws -> HealthSnapshot {
            try HealthSnapshot(batteryPercent: 80, powerSource: .ac, thermalPressure: .nominal, cpuPercent: 0,
                lidState: lid, internalDisplayState: lid == .closed ? .asleep : .awake, capabilityVerified: true)
        }
        let config = try Configuration()
        // The hold starts with the lid open; the rest runs with it closed.
        func update(_ rows: [OrcaUIStatus], now: Double, complete: Bool = true, lid: LidState = .closed) throws -> PolicyDecision {
            for event in try tracker.consume(OrcaUISnapshot(statuses: rows, complete: complete, observedAt: now), now: now) {
                _ = try store.ingest(JSONEncoder().encode(event), now: now)
            }
            let result = PolicyEngine.evaluate(session: session, tasks: store.tasks(now: now), health: try health(lid),
                config: config, armed: true, safety: .clear, recoveryConflict: false, completionUncertain: !complete, nowMonotonic: now)
            session = result.session; return result
        }
        #expect(try update([OrcaUIStatus(id: "a", state: .working), OrcaUIStatus(id: "b", state: .working)], now: 1, lid: .open).state == .protected)
        #expect(try update([OrcaUIStatus(id: "a", state: .idle), OrcaUIStatus(id: "b", state: .working)], now: 2).state == .protected)
        #expect(try update([OrcaUIStatus(id: "a", state: .idle), OrcaUIStatus(id: "b", state: .idle)], now: 3).state == .completionGrace)
        #expect(try update([OrcaUIStatus(id: "a", state: .working), OrcaUIStatus(id: "b", state: .idle)], now: 4).state == .protected)
        #expect(session.graceDeadlineMonotonic == nil && session.capDeadlineMonotonic == 7200)
        let lost = try update([], now: 5, complete: false)
        #expect(!lost.reasons.contains("sleepRequested"))
        // The bounded unknown hold has ended: unclear work still counts down, then sleeps with the lid closed.
        func uncertain(at now: Double) throws -> PolicyDecision {
            let result = PolicyEngine.evaluate(session: session, tasks: store.tasks(now: now), health: try health(.closed),
                config: config, armed: true, safety: .clear, recoveryConflict: false, completionUncertain: true, nowMonotonic: now)
            session = result.session; return result
        }
        #expect(try uncertain(at: 200).state == .completionGrace)
        let expired = try uncertain(at: 200 + Double(config.completionDelayMinutes) * 60)
        #expect(expired.state == .ready && expired.reasons.contains("sleepRequested"))
        #expect(expired.session.graceDeadlineMonotonic == nil)
    }
}
