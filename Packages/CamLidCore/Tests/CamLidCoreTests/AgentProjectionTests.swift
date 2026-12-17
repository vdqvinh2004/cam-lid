import Foundation
import Testing
@testable import CamLidCore

/// The grouped projections must equal the per-provider ones they replace in the badge path.
@Suite("Agent projection grouping")
struct AgentProjectionTests {
    private static let providers = ["orca", "claude", "codex", "opencode", "wrapper", "cursor", ""]

    private func event(_ provider: String, _ sessionID: String, _ runID: String, _ state: TaskState,
                       sequence: Int = 0, confidence: Confidence = .exact) throws -> Data {
        try JSONEncoder().encode(NormalizedEvent(provider: provider, sessionID: sessionID, runID: runID, state: state,
            evidenceKind: .lifecycle, confidence: confidence, sequence: sequence, epoch: 0, receivedMonotonic: 99_999))
    }

    private func expectGroupedMatchesPerProvider(_ store: RuntimeAgentStore, now: Double) {
        let grouped = store.tasksByProvider(now: now)
        let receipts = store.lastReceiptsByProvider()
        for provider in Self.providers {
            #expect((grouped[provider] ?? []) == store.tasks(provider: provider, now: now), "tasks \(provider) at \(now)")
            #expect(receipts[provider] == store.lastReceipt(provider: provider), "receipt \(provider)")
        }
        #expect(Set(grouped.keys).isSubset(of: Self.providers) && !grouped.values.contains(where: \.isEmpty))
        #expect(grouped.values.reduce(0) { $0 + $1.count } == store.tasks(now: now).count)
    }

    @Test func emptyStoreGroupsNothing() {
        let store = RuntimeAgentStore()
        #expect(store.tasksByProvider(now: 0).isEmpty && store.lastReceiptsByProvider().isEmpty)
        expectGroupedMatchesPerProvider(store, now: 0)
    }

    @Test func mixedProvidersKeepOrderHashedIDsAndFreshnessBoundaries() throws {
        var store = RuntimeAgentStore()
        store.configure(waitRetentionSeconds: 60)
        _ = try store.ingest(event("codex", "s", "b-working", .working), now: 10)
        _ = try store.ingest(event("codex", "s", "a-idle", .idle), now: 11)
        _ = try store.ingest(event("codex", "s/slash", "hashed", .working), now: 12)
        _ = try store.ingest(event("claude", "s", "wait", .working), now: 13)
        _ = try store.ingest(event("claude", "s", "wait", .waiting, sequence: 1), now: 14)
        _ = try store.ingest(event("orca", "pane", "main", .working, confidence: .inferred), now: 15)
        _ = try store.ingest(event("opencode", "s", "unknown", .working), now: 16)
        _ = try store.ingest(event("opencode", "s", "unknown", .unknown, sequence: 1), now: 17)
        let hashed = try #require(store.tasks(provider: "codex", now: 12).first { $0.runID == "hashed" })
        #expect(hashed.id.hasPrefix("evt-"))
        #expect(store.tasksByProvider(now: 12)["codex"]?.map(\.id) == store.tasks(provider: "codex", now: 12).map(\.id).sorted())
        // Just inside and past the 15 s working window (codex at 10 s) and Orca's stale window, plus wait expiry.
        for now in [17, 25, 25.0001, 30, 15 + OrcaHostResolver.staleSeconds, 15.0001 + OrcaHostResolver.staleSeconds, 200] {
            expectGroupedMatchesPerProvider(store, now: now)
        }
        #expect(store.tasksByProvider(now: 26)["codex"]?.first { $0.runID == "b-working" }?.state == .unknown)
        #expect(store.lastReceiptsByProvider()["codex"] == 12 && store.lastReceiptsByProvider()["claude"] == 14)
    }

    @Test func largeIdleSetMatchesPerProvider() throws {
        var store = RuntimeAgentStore()
        let providers = ["orca", "claude", "codex", "opencode", "wrapper"]
        for index in 0..<60 {
            _ = try store.ingest(event(providers[index % providers.count], "s\(index)", "r\(index)", index % 7 == 0 ? .working : .idle),
                                 now: Double(index))
        }
        expectGroupedMatchesPerProvider(store, now: 59)
        expectGroupedMatchesPerProvider(store, now: 500)
        store.remove(provider: "codex")
        expectGroupedMatchesPerProvider(store, now: 500)
        #expect(store.tasksByProvider(now: 500)["codex"] == nil)
    }
}
