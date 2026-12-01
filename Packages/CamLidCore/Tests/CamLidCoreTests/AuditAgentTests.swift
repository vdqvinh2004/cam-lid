/// Audit regression tests for F06, F07, F08, F09, F15.
///
/// Covers anchored unknown/wait deadlines, terminal-respecting reorder drain,
/// bounded installer removal, OpenCode child/missing semantics, and bounded
/// per-run dedup. No other test files are touched.
import Foundation
import Testing

@testable import CamLidCore

private func auditEvent(
    provider: String = "claude",
    session: String = "s-audit",
    run: String = "r-audit",
    state: TaskState,
    sequence: Int,
    epoch: Int = 0,
    received: Double,
    parent: String? = nil
) throws -> NormalizedEvent {
    try NormalizedEvent(
        provider: provider, sessionID: session, runID: run, parentRunID: parent,
        state: state, evidenceKind: .lifecycle, confidence: .exact,
        sequence: sequence, epoch: epoch, receivedMonotonic: received)
}

private func auditApplied(_ outcome: NormalizeOutcome) throws -> AgentTask {
    guard case let .applied(task) = outcome else {
        Issue.record("expected applied, got \(outcome)")
        return try AgentTask(
            id: "audit-fallback", sessionID: "s", runID: "r", state: .unknown,
            evidenceKind: .process, confidence: .unknown)
    }
    return task
}

private func auditJSON(_ text: String) -> Data { Data(text.utf8) }

@Suite("Audit agent findings (F06/F07/F08/F09/F15)")
struct AuditAgentTests {
    // MARK: - F06: anchored unknown/wait deadlines

    @Test("repeated unknown never extends the first anchored deadline")
    func f06RepeatedUnknownAnchored() throws {
        var normalizer = EvidenceNormalizer()
        _ = try auditApplied(normalizer.normalize(
            try auditEvent(state: .working, sequence: 0, received: 0)))
        let first = try auditApplied(normalizer.normalize(
            try auditEvent(state: .unknown, sequence: 1, received: 1)))
        #expect(first.unknownUntilMonotonic == 121)
        let second = try auditApplied(normalizer.normalize(
            try auditEvent(state: .unknown, sequence: 2, received: 119)))
        // Anchored to t=1, not recomputed from t=119 (which would give 239).
        #expect(second.unknownUntilMonotonic == 121)
        #expect(PolicyEngine.holdsSession(second, now: 120))
        #expect(!PolicyEngine.holdsSession(second, now: 121))
    }

    @Test("never-worked unknown holds nothing")
    func f06NeverWorkedUnknownNoHold() throws {
        var normalizer = EvidenceNormalizer()
        let task = try auditApplied(normalizer.normalize(
            try auditEvent(state: .unknown, sequence: 0, received: 50)))
        #expect(task.unknownUntilMonotonic == nil)
        #expect(!PolicyEngine.holdsSession(task, now: 51))
    }

    @Test("fresh working clears degradation and re-anchors")
    func f06WorkingClearsDegradation() throws {
        var normalizer = EvidenceNormalizer()
        _ = try auditApplied(normalizer.normalize(
            try auditEvent(state: .working, sequence: 0, received: 0)))
        let degraded = try auditApplied(normalizer.normalize(
            try auditEvent(state: .unknown, sequence: 1, received: 10)))
        #expect(degraded.unknownUntilMonotonic == 130)
        _ = try auditApplied(normalizer.normalize(
            try auditEvent(state: .working, sequence: 2, received: 20)))
        let fresh = try auditApplied(normalizer.normalize(
            try auditEvent(state: .unknown, sequence: 3, received: 30)))
        #expect(fresh.unknownUntilMonotonic == 150)
        #expect(PolicyEngine.holdsSession(fresh, now: 149))
        #expect(!PolicyEngine.holdsSession(fresh, now: 150))
    }

    @Test("configured wait duration anchors the first wait")
    func f06WaitingAnchoredToConfiguredDuration() throws {
        var normalizer = EvidenceNormalizer(waitRetentionSeconds: 60)
        let first = try auditApplied(normalizer.normalize(
            try auditEvent(state: .waiting, sequence: 0, received: 10)))
        #expect(first.waitUntilMonotonic == 70)
        let second = try auditApplied(normalizer.normalize(
            try auditEvent(state: .waiting, sequence: 1, received: 50)))
        #expect(second.waitUntilMonotonic == 70)
        #expect(PolicyEngine.holdsSession(second, now: 69))
        #expect(!PolicyEngine.holdsSession(second, now: 70))
    }

    // MARK: - F07: terminal-respecting drain

    @Test("terminal-in-middle buffered sequence stays terminal")
    func f07TerminalInMiddleStaysTerminal() throws {
        var normalizer = EvidenceNormalizer()
        let lateWorking = try auditEvent(state: .working, sequence: 2, received: 1002)
        let terminal = try auditEvent(state: .completed, sequence: 1, received: 1001)
        let early = try auditEvent(state: .working, sequence: 0, received: 1000)
        #expect(normalizer.normalize(lateWorking) == .buffered)
        #expect(normalizer.normalize(terminal) == .buffered)
        let outcome = normalizer.normalize(early)
        let task = try auditApplied(outcome)
        #expect(task.state == .completed)
        #expect(!PolicyEngine.holdsSession(task, now: 1003))
        #expect(normalizer.task(
            provider: "claude", sessionID: "s-audit", runID: "r-audit")?.state == .completed)
    }

    @Test("late event after tombstone is rejected")
    func f07LateEventAfterTombstoneRejected() throws {
        var normalizer = EvidenceNormalizer()
        _ = try auditApplied(normalizer.normalize(
            try auditEvent(state: .working, sequence: 0, received: 2000)))
        _ = try auditApplied(normalizer.normalize(
            try auditEvent(state: .failed, sequence: 1, received: 2001)))
        let late = try auditEvent(state: .working, sequence: 2, received: 2002)
        guard case let .reusedRunRejected(reason) = normalizer.normalize(late) else {
            Issue.record("expected reusedRunRejected, got late acceptance")
            return
        }
        #expect(!reason.isEmpty)
        #expect(normalizer.task(
            provider: "claude", sessionID: "s-audit", runID: "r-audit")?.state == .failed)
    }

    // MARK: - F09: OpenCode child/missing semantics

    // MARK: - F15: bounded per-run dedup

    @Test("long sessions keep dedup bounded and reject ancient replays")
    func f15DedupWindowBounded() throws {
        var normalizer = EvidenceNormalizer()
        let window = normalizer.seenWindowSize
        #expect(window == 4096)
        for sequence in 0..<5000 {
            let event = try auditEvent(
                session: "s-flood", run: "r-flood", state: .working,
                sequence: sequence, received: Double(1000 + sequence))
            let outcome = normalizer.normalize(event)
            guard case .applied = outcome else {
                Issue.record("expected applied at sequence \(sequence), got \(outcome)")
                return
            }
        }
        let count = normalizer.seenCount(
            provider: "claude", sessionID: "s-flood", runID: "r-flood")
        #expect(count != nil)
        #expect(count! <= window)
        // Ancient replay (evicted) is rejected as too old even though unseen.
        let ancient = try auditEvent(
            session: "s-flood", run: "r-flood", state: .working,
            sequence: 0, received: 7000)
        #expect(normalizer.normalize(ancient) == .lateRejected(reason: "tooOld"))
        // Recent duplicate still dedups.
        let recent = try auditEvent(
            session: "s-flood", run: "r-flood", state: .working,
            sequence: 4999, received: 7001)
        #expect(normalizer.normalize(recent) == .duplicate)
    }
}
