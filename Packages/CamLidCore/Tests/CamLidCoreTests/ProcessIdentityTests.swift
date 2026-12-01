import Foundation
import Testing
@testable import CamLidCore

struct ProcessIdentityTests {
    @Test func reusedPIDProducesDistinctUnknownRuns() throws {
        let first = try ProcessRecord(identity: ProcessIdentity(pid: 123, startTime: 10), executableName: "codex", lastSeenMonotonic: 100)
        let second = try ProcessRecord(identity: ProcessIdentity(pid: 123, startTime: 20), executableName: "codex", lastSeenMonotonic: 100)
        let pattern = CandidatePattern(executableContains: "codex", provider: "codex")
        let one = ProcessDiscovery(provider: InMemoryProcessList(records: [first]), patterns: [pattern]).normalizedEvents(sessionID: "test", receivedMonotonic: 100)
        let two = ProcessDiscovery(provider: InMemoryProcessList(records: [second]), patterns: [pattern]).normalizedEvents(sessionID: "test", receivedMonotonic: 100)
        #expect(one.first?.runID != two.first?.runID)
        #expect(one.first?.state == .unknown && two.first?.state == .unknown)
        #expect(!ProcessDiscovery.canArmAuto(kind: .process))
    }
}
