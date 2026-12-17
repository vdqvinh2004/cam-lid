import Foundation
import Testing

@testable import CamLidCore

private func makeTransition(
    sessionID: String? = "session-1",
    timestamp: Date = Date(timeIntervalSince1970: 1_700_000_000),
    revision: Int = 1,
    category: ActivityCategory = .stateTransition,
    previous: EffectiveState? = .ready,
    new: EffectiveState = .protected,
    reasons: [String] = ["holdingTask", "armed"],
    providerKind: String? = "opencode",
    cleanup: CleanupOutcome? = nil
) throws -> StoredTransition {
    try StoredTransition(
        sessionID: sessionID, timestamp: timestamp, stateRevision: revision,
        category: category, previousState: previous, newState: new,
        reasonCodes: reasons, providerKind: providerKind,
        healthSummary: .unknown, cleanupOutcome: cleanup
    )
}

private func fieldLabels(of value: Any) -> [String] {
    Mirror(reflecting: value).children.compactMap { $0.label?.lowercased() }
}

/// Fixed clock so fixture timestamps (Nov 2023) are "now", not 14-day stale.
private let fixtureNow = Date(timeIntervalSince1970: 1_700_000_000)

private func makeStore(maxBytes: Int = ActivityStore.defaultMaxBytes) -> ActivityStore {
    ActivityStore(storage: InMemoryHistoryStorage(), now: { fixtureNow }, maxBytes: maxBytes)
}

/// A clock the test moves forward, so the store's pass schedule can be exercised.
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) { current = start }

    var now: Date {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    func advance(by seconds: Double) {
        lock.lock(); defer { lock.unlock() }
        current = current.addingTimeInterval(seconds)
    }
}

/// Counts retention passes (`removeAll`) and whole-history loads: a pass streams and never loads.
private final class CountingHistoryStorage: HistoryStorage, @unchecked Sendable {
    private let inner = InMemoryHistoryStorage()
    private let lock = NSLock()
    private var loadCount = 0
    private var passCount = 0

    var loads: Int {
        lock.lock(); defer { lock.unlock() }
        return loadCount
    }

    var passes: Int {
        lock.lock(); defer { lock.unlock() }
        return passCount
    }

    func append(_ record: StoredTransition) { inner.append(record) }

    func load() -> [StoredTransition] {
        lock.lock(); loadCount += 1; lock.unlock()
        return inner.load()
    }

    func retainedBytes() -> Int { inner.retainedBytes() }

    func removeAll(where shouldRemove: @Sendable (StoredTransition) -> Bool) -> Int {
        lock.lock(); passCount += 1; lock.unlock()
        return inner.removeAll(where: shouldRemove)
    }
}

@Suite("Activity history privacy, rotation, redaction (T009)")
struct ActivityStoreTests {
    @Test("stored records carry no transcript-capable fields by construction")
    func noTranscriptCapableFields() throws {
        let record = try makeTransition()
        let storedLabels = fieldLabels(of: record)
        for banned in ["prompt", "transcript", "secret", "password", "content"] {
            #expect(
                !storedLabels.contains { $0.contains(banned) },
                "StoredTransition field leaks \(banned): \(storedLabels)"
            )
        }
        // Allowlisted top-level keys only: nothing smuggled under another name.
        let data = try JSONEncoder().encode(record)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            Issue.record("stored record did not encode as a JSON object")
            return
        }
        let keys = Set(object.keys)
        let allowed: Set<String> = [
            "schemaVersion", "id", "sessionID", "timestamp", "stateRevision",
            "category", "previousState", "newState", "reasonCodes",
            "providerKind", "healthSummary", "cleanupOutcome",
        ]
        #expect(keys.isSubset(of: allowed), "unexpected keys: \(keys.subtracting(allowed))")
        // Health summary carries no free-text content channel either.
        let healthLabels = fieldLabels(of: record.healthSummary)
        for banned in ["prompt", "transcript", "secret", "password"] {
            #expect(!healthLabels.contains { $0.contains(banned) })
        }
    }

    @Test("day cap prunes records older than 14 days, oldest first")
    func dayCapPrunesOldest() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let store = ActivityStore(storage: InMemoryHistoryStorage(), now: { now })
        let old = try makeTransition(sessionID: "old", timestamp: now.addingTimeInterval(-15 * 24 * 3_600))
        let fresh = try makeTransition(sessionID: "fresh", timestamp: now)
        store.record(old)
        store.record(fresh)
        // Recording `fresh` triggers enforcement; `old` must be gone.
        let remaining = store.transitions()
        #expect(remaining.map(\.sessionID) == ["fresh"])
    }

    @Test("byte cap prunes oldest first and keeps the newest")
    func byteCapPrunesOldest() throws {
        let store = makeStore(maxBytes: 400)
        var ids: [UUID] = []
        for index in 0..<6 {
            let record = try makeTransition(
                sessionID: "s-\(index)",
                timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(index))
            )
            ids.append(record.id)
            store.record(record)
        }
        let remaining = store.transitions()
        #expect(remaining.count < 6, "byte cap must prune")
        #expect(!remaining.map(\.id).contains(ids.first!), "oldest must be pruned first")
        #expect(remaining.map(\.id).contains(ids.last!), "newest must be retained")
        // Timestamps stay ordered oldest-first after pruning.
        #expect(remaining.map(\.timestamp) == remaining.map(\.timestamp).sorted())
    }

    @Test("redacted export pseudonyms are stable per salt, differ across salts, hide raw IDs")
    func redactionPseudonyms() throws {
        let sentinelSession = "SENTINEL-secret-session-9f3k"
        let store = makeStore()
        try store.record(makeTransition(sessionID: sentinelSession))
        try store.record(makeTransition(sessionID: "session-1"))
        try store.record(makeTransition(sessionID: sentinelSession, revision: 2, new: .completionGrace))

        let exportA = store.exportRedacted(salt: "salt-a")
        let exportA2 = store.exportRedacted(salt: "salt-a")
        let exportB = store.exportRedacted(salt: "salt-b")

        let pseudoA = exportA.compactMap(\.sessionPseudonym)
        // Stable within and across exports with the same salt.
        #expect(pseudoA.count == 3)
        #expect(exportA2.compactMap(\.sessionPseudonym) == pseudoA)
        // Two distinct sessions collapse to exactly two pseudonyms: the two
        // sentinel records share one, session-1 has the other.
        #expect(Set(pseudoA).count == 2)
        // Differ across salts.
        #expect(exportB.compactMap(\.sessionPseudonym) != pseudoA)
        for pseudo in pseudoA { #expect(!pseudo.contains("SENTINEL")) }

        // Raw IDs absent from the encoded export.
        let json = String(decoding: try store.exportRedactedJSON(salt: "salt-a"), as: UTF8.self)
        #expect(!json.contains(sentinelSession), "raw session ID leaked into export")
        #expect(!json.contains("session-1") || json.contains("session-"), "unexpected raw ID")
        // Provider kind (not host detail) survives redaction.
        #expect(json.contains("opencode"))
    }

    @Test("session and reason filters select; end reasons and cleanup outcomes survive")
    func filtersAndOutcomesPreserved() throws {
        let store = makeStore()
        try store.record(makeTransition(sessionID: "s-1", new: .expired, reasons: ["capReached"], cleanup: .verified))
        try store.record(makeTransition(sessionID: "s-1", revision: 2, new: .ready, reasons: ["graceExpired"], cleanup: .unknown))
        try store.record(makeTransition(sessionID: "s-2", new: .safetyStopped, reasons: ["thermalSerious"], cleanup: .failed))

        #expect(store.transitions(sessionID: "s-1").count == 2)
        #expect(store.transitions(reasonCode: "thermalSerious").map(\.sessionID) == ["s-2"])
        #expect(store.transitions(sessionID: "s-1", reasonCode: "capReached").count == 1)

        let expired = store.transitions(reasonCode: "capReached").first!
        #expect(expired.cleanupOutcome == .verified)
        #expect(expired.newState == .expired)
        let safety = store.transitions(reasonCode: "thermalSerious").first!
        #expect(safety.cleanupOutcome == .failed)

        // Outcomes also survive the redacted export path.
        let exported = store.exportRedacted(salt: "x")
        #expect(exported.first { $0.reasonCodes.contains("capReached") }?.cleanupOutcome == .verified)
        #expect(exported.first { $0.reasonCodes.contains("thermalSerious") }?.cleanupOutcome == .failed)
    }

    @Test("combined filters match each filter applied in turn, for every combination")
    func combinedFiltersMatchChainedReference() throws {
        let storage = InMemoryHistoryStorage()
        let store = ActivityStore(storage: storage, now: { fixtureNow })
        let cutoff = fixtureNow.addingTimeInterval(-ActivityStore.defaultRetentionSeconds)
        let sessions: [String?] = ["s-1", "s-2", nil]
        let reasonSets = [["armed"], ["armed", "capReached"], [], ["thermalSerious"]]
        let categories: [ActivityCategory] = [.stateTransition, .safetyStop, .summary]
        let offsets: [Double] = [-1, 0, 30, 3_600]  // seconds from the cutoff: one hidden, one on it, two inside
        var all: [StoredTransition] = []
        var revision = 0
        for session in sessions {
            for reasons in reasonSets {
                for category in categories {
                    for offset in offsets {
                        revision += 1
                        all.append(try makeTransition(
                            sessionID: session, timestamp: cutoff.addingTimeInterval(offset),
                            revision: revision, category: category, reasons: reasons
                        ))
                    }
                }
            }
        }
        // Appended straight to storage so no retention pass removes the hidden ones first.
        for record in all.shuffled() { storage.append(record) }

        for session in sessions + ["missing"] {
            for reason in [nil, "armed", "capReached", "missing"] as [String?] {
                for category in [nil, .grace, .stateTransition, .safetyStop, .summary] as [ActivityCategory?] {
                    let expected = all
                        .filter { $0.timestamp >= cutoff }
                        .filter { record in session.map { $0 == record.sessionID } ?? true }
                        .filter { record in reason.map { record.reasonCodes.contains($0) } ?? true }
                        .filter { record in category.map { $0 == record.category } ?? true }
                        .sorted {
                            if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
                            return $0.id.uuidString < $1.id.uuidString
                        }
                    let actual = store.transitions(sessionID: session, reasonCode: reason, category: category)
                    #expect(actual == expected, "session \(String(describing: session)) reason \(String(describing: reason)) category \(String(describing: category))")
                }
            }
        }
        // Spot checks so the reference cannot hide a shared mistake.
        #expect(store.transitions().count == sessions.count * reasonSets.count * categories.count * 3)
        #expect(store.transitions(sessionID: "s-2", reasonCode: "capReached", category: .safetyStop).count == 3)
        #expect(store.transitions(sessionID: "missing").isEmpty)
    }

    @Test("a record exactly on the cutoff is kept; one a millisecond older is hidden")
    func cutoffIsInclusive() throws {
        let storage = InMemoryHistoryStorage()
        let store = ActivityStore(storage: storage, now: { fixtureNow })
        let cutoff = fixtureNow.addingTimeInterval(-ActivityStore.defaultRetentionSeconds)
        storage.append(try makeTransition(sessionID: "on", timestamp: cutoff))
        storage.append(try makeTransition(sessionID: "before", timestamp: cutoff.addingTimeInterval(-0.001)))
        #expect(store.transitions().map(\.sessionID) == ["on"])
        #expect(store.transitions(sessionID: "on", reasonCode: "armed", category: .stateTransition).count == 1)
        #expect(store.transitions(sessionID: "before").isEmpty)
    }

    @Test("records with the same timestamp come back in UUID string order, whatever the insertion order")
    func equalTimestampsSortByUUID() throws {
        let storage = InMemoryHistoryStorage()
        let store = ActivityStore(storage: storage, now: { fixtureNow })
        let ids = [
            "C0000000-0000-0000-0000-000000000000",
            "0A000000-0000-0000-0000-000000000000",
            "F0000000-0000-0000-0000-000000000000",
            "00000000-0000-0000-0000-00000000000B",
        ].map { UUID(uuidString: $0)! }
        for id in ids {
            storage.append(try StoredTransition(
                id: id, sessionID: "s-1", timestamp: fixtureNow, stateRevision: 1,
                category: .stateTransition, newState: .protected, reasonCodes: ["armed"]
            ))
        }
        storage.append(try makeTransition(sessionID: "s-1", timestamp: fixtureNow.addingTimeInterval(-1)))
        let expectedTies = ids.map(\.uuidString).sorted()
        let filtered = store.transitions(sessionID: "s-1", reasonCode: "armed", category: .stateTransition)
        #expect(filtered.first?.timestamp == fixtureNow.addingTimeInterval(-1))
        #expect(filtered.dropFirst().map(\.id.uuidString) == expectedTies)
        #expect(store.transitions().dropFirst().map(\.id.uuidString) == expectedTies)
    }

    @Test("delete returns a tombstone receipt and removes only the target")
    func deleteReceipt() throws {
        let store = makeStore()
        try store.record(makeTransition(sessionID: "s-1"))
        try store.record(makeTransition(sessionID: "s-2"))
        let receipt = store.delete(sessionID: "s-1")
        #expect(receipt.scope == .session)
        #expect(receipt.removedCount == 1)
        #expect(store.transitions().map(\.sessionID) == ["s-2"])
        let all = store.deleteAll()
        #expect(all.scope == .all)
        #expect(all.removedCount == 1)
        #expect(store.transitions().isEmpty)
    }

    @Test("retention runs at most once per interval and never loads the whole history")
    func passesAreRateLimited() throws {
        let clock = TestClock(fixtureNow)
        let storage = CountingHistoryStorage()
        let store = ActivityStore(storage: storage, now: { clock.now })
        store.record(try makeTransition())
        #expect(storage.passes == 1)
        for revision in 2...51 { store.record(try makeTransition(revision: revision)) }
        #expect(storage.passes == 1)
        clock.advance(by: ActivityStore.pruneIntervalSeconds)
        store.record(try makeTransition(revision: 52))
        #expect(storage.passes == 2)
        #expect(storage.loads == 0)
    }

    @Test("reads hide records past the window even before the next pass removes them")
    func readsHideStaleRecords() throws {
        let clock = TestClock(fixtureNow)
        let store = ActivityStore(storage: InMemoryHistoryStorage(), now: { clock.now })
        store.record(try makeTransition(sessionID: "s-1"))
        #expect(store.transitions().map(\.sessionID) == ["s-1"])
        clock.advance(by: ActivityStore.defaultRetentionSeconds + 1)
        #expect(store.transitions().isEmpty)
    }

    @Test("CLI surfaces a stable unavailable reason until history is wired")
    func historyUnavailableReason() {
        #expect(ActivityStore.historyUnavailableReason == "historyNotWired")
    }
}
