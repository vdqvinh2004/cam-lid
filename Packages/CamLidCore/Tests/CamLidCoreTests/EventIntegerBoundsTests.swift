import Foundation
import Testing
@testable import CamLidCore

struct EventIntegerBoundsTests {
    @Test func slashSeparatedIdentitiesHaveDistinctTaskIDs() throws {
        var normalizer = EvidenceNormalizer()
        for (session, run) in [("a/b", "c"), ("a", "b/c")] {
            _ = normalizer.normalize(try NormalizedEvent(provider: "codex", sessionID: session, runID: run,
                state: .working, evidenceKind: .lifecycle, confidence: .exact, sequence: 0, receivedMonotonic: 1))
        }
        #expect(normalizer.allTasks.count == 2)
        #expect(Set(normalizer.allTasks.map(\.id)).count == 2)
        #expect(normalizer.allTasks.allSatisfy { $0.id.hasPrefix("evt-") })
    }

    @Test func unknownAfterConfirmedIdleCannotHoldEarlierCompletedWork() throws {
        var normalizer = EvidenceNormalizer()
        for (sequence, state) in [TaskState.working, .idle, .unknown].enumerated() {
            _ = normalizer.normalize(try NormalizedEvent(provider: "codex", sessionID: "s", runID: "r",
                state: state, evidenceKind: .lifecycle, confidence: .exact, sequence: sequence, receivedMonotonic: Double(sequence)))
        }
        let task = try #require(normalizer.allTasks.first)
        #expect(task.state == .unknown && task.unknownUntilMonotonic == nil)
        #expect(!PolicyEngine.holdsSession(task, now: 3))
    }
    @Test func controlCharactersCannotCollideNormalizedIdentityTuples() throws {
        for identity in ["a\0b", "a\nb", "a\tb"] {
            #expect(throws: ValidationError.invalidIDCharacters) { try validateID(identity) }
            let object: [String: Any] = ["provider": "codex", "sessionID": identity, "runID": "r",
                "state": "working", "evidenceKind": "lifecycle", "confidence": "exact",
                "sequence": 0, "receivedMonotonic": 1]
            #expect(throws: (any Error).self) {
                try JSONDecoder().decode(NormalizedEvent.self, from: JSONSerialization.data(withJSONObject: object))
            }
        }
        try validateID("phiên-作業")
    }
    @Test func maximumCountersRejectBeforeIncrementing() throws {
        for counter in ["sequence", "epoch"] {
            let object: [String: Any] = ["provider": "codex", "sessionID": "s", "runID": "r",
                "state": "working", "evidenceKind": "lifecycle", "confidence": "exact",
                "sequence": counter == "sequence" ? Int.max : 0,
                "epoch": counter == "epoch" ? Int.max : 0, "receivedMonotonic": 1]
            #expect(throws: (any Error).self) {
                try JSONDecoder().decode(NormalizedEvent.self, from: JSONSerialization.data(withJSONObject: object))
            }
        }
    }

}
