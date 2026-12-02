import Foundation
import Testing

@testable import CamLidCore

private func makeTask(
    state: TaskState = .working,
    kind: EvidenceKind = .lifecycle,
    waitUntil: Double? = nil,
    unknownUntil: Double? = nil
) throws -> AgentTask {
    try AgentTask(
        id: "task-1", sessionID: "session-1", runID: "run-1",
        state: state, evidenceKind: kind, confidence: .exact,
        waitUntilMonotonic: waitUntil, unknownUntilMonotonic: unknownUntil
    )
}

private func makeSession(mode: RequestedMode = .auto, capAt: Double = 7_200) throws
    -> ProtectionSession
{
    try ProtectionSession(
        id: "session-1", requestedMode: mode, armedClosedLid: true,
        startedAtMonotonic: 0, capDeadlineMonotonic: capAt
    )
}

private func healthy() throws -> HealthSnapshot {
    try HealthSnapshot(
        batteryPercent: 80, powerSource: .ac, thermalPressure: .nominal,
        cpuPercent: 10, lidState: .open, internalDisplayState: .awake,
        capabilityVerified: true
    )
}

private func config() throws -> Configuration { try Configuration() }

@Suite("Policy hazards (T007)")
struct PolicyTests {
    @Test("auto arms on working lifecycle evidence")
    func autoArms() throws {
        var session = try makeSession()
        let decision = PolicyEngine.evaluate(
            session: session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 10
        )
        #expect(decision.state == .protected)
        #expect(decision.session.stateRevision == 1)
        session = decision.session
        #expect(session.taskIDs == ["task-1"])
    }

    @Test("process-only discovery never arms auto")
    func processOnlyNoArm() throws {
        let decision = PolicyEngine.evaluate(
            session: try makeSession(), tasks: [try makeTask(kind: .process)],
            health: try healthy(), config: try config(), armed: true,
            safety: .clear, recoveryConflict: false, nowMonotonic: 10
        )
        #expect(decision.state == .ready)
        #expect(decision.reasons.contains("processOnlyNoArm"))
    }

    @Test("grace race: stop and fresh work in the same tick stays protected")
    func graceRace() throws {
        var session = try makeSession()
        var decision = PolicyEngine.evaluate(
            session: session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 10
        )
        #expect(decision.state == .protected)
        session = decision.session
        // All work stops, then fresh work arrives before grace expiry.
        decision = PolicyEngine.evaluate(
            session: session, tasks: [], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 20
        )
        #expect(decision.state == .completionGrace)
        session = decision.session
        decision = PolicyEngine.evaluate(
            session: session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 21
        )
        #expect(decision.state == .protected)
        #expect(decision.session.graceDeadlineMonotonic == nil)
    }

    @Test("lid-open completion releases grace to ready")
    func lidOpenCompletion() throws {
        var session = try makeSession()
        var decision = PolicyEngine.evaluate(
            session: session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 10
        )
        session = decision.session
        decision = PolicyEngine.evaluate(
            session: session, tasks: [], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 20
        )
        #expect(decision.state == .completionGrace)
        session = decision.session
        // completionDelay default 2min -> grace ends at 140.
        decision = PolicyEngine.evaluate(
            session: session, tasks: [], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 200
        )
        #expect(decision.state == .ready)
        #expect(decision.reasons.contains("releaseComplete"))
    }

    @Test("lid-closed grace expiry requests sleep instead of release")
    func lidClosedSleepRequest() throws {
        var health = try healthy()
        var session = try makeSession()
        var decision = PolicyEngine.evaluate(
            session: session, tasks: [try makeTask()], health: health,
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 10
        )
        session = decision.session
        decision = PolicyEngine.evaluate(
            session: session, tasks: [], health: health,
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 20
        )
        session = decision.session
        health = try HealthSnapshot(
            batteryPercent: 80, powerSource: .ac, thermalPressure: .nominal,
            cpuPercent: 10, lidState: .closed, internalDisplayState: .asleep,
            capabilityVerified: true
        )
        decision = PolicyEngine.evaluate(
            session: session, tasks: [], health: health,
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 200
        )
        #expect(decision.state == .ready)
        #expect(decision.reasons.contains("sleepRequested"))
    }

    @Test("cap expiry wins and never resets on fresh work")
    func capNotResetting() throws {
        var session = try makeSession(capAt: 100)
        var decision = PolicyEngine.evaluate(
            session: session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 10
        )
        #expect(decision.state == .protected)
        session = decision.session
        let cap = session.capDeadlineMonotonic
        decision = PolicyEngine.evaluate(
            session: session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 100
        )
        #expect(decision.state == .expired)
        #expect(decision.reasons.contains("capReached"))
        #expect(decision.session.capDeadlineMonotonic == cap)
        session = decision.session
        // Fresh work after expiry stays expired.
        decision = PolicyEngine.evaluate(
            session: session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 101
        )
        #expect(decision.state == .expired)
        #expect(decision.reasons.contains("capReached"))
        #expect(decision.session.capDeadlineMonotonic == cap)
    }

    @Test("forward clock jump expires grace and cap like elapsed wall time")
    func clockJump() throws {
        var session = try makeSession(capAt: 1_000)
        var decision = PolicyEngine.evaluate(
            session: session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 10
        )
        session = decision.session
        // Jump past grace (140) but before cap: enters grace, then releases.
        decision = PolicyEngine.evaluate(
            session: session, tasks: [], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 500
        )
        #expect(decision.state == .completionGrace)
        decision = PolicyEngine.evaluate(
            session: decision.session, tasks: [], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 700
        )
        #expect(decision.state == .ready)
        // Jump past cap: expired even with holding work.
        decision = PolicyEngine.evaluate(
            session: decision.session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 5_000
        )
        #expect(decision.state == .expired)
    }

    @Test("unknown readings while nothing is held block holding without latching (wake, trial 8)")
    func unknownReadingsWhileReadyDoNotLatch() throws {
        let session = try makeSession()   // ready
        let unknown = SafetySignal(reasons: ["thermalUnknown", "lidUnknown"])
        var decision = PolicyEngine.evaluate(session: session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: unknown, recoveryConflict: false, nowMonotonic: 10)
        #expect(decision.state == .ready && !decision.session.latchedSafetyStop)
        decision = PolicyEngine.evaluate(session: decision.session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: .clear, recoveryConflict: false, nowMonotonic: 15)
        #expect(decision.state == .protected)
        // While held, unknown still stops and latches.
        decision = PolicyEngine.evaluate(session: decision.session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: unknown, recoveryConflict: false, nowMonotonic: 20)
        #expect(decision.state == .safetyStopped && decision.session.latchedSafetyStop)
    }

    @Test("a latch caused only by missing readings ends by itself after they have been back for 15 s")
    func missingReadingsLatchRecovers() throws {
        func step(_ session: ProtectionSession, _ safety: SafetySignal, at t: Double) throws -> PolicyDecision {
            try PolicyEngine.evaluate(session: session, tasks: [makeTask()], health: healthy(), config: config(), armed: true,
                                      safety: safety, recoveryConflict: false, nowMonotonic: t)
        }
        var decision = try step(makeSession(), .clear, at: 10)
        #expect(decision.state == .protected)
        decision = try step(decision.session, SafetySignal(reasons: ["lidUnknown"]), at: 20)   // 2026-11-30, 18:02:19
        #expect(decision.state == .safetyStopped)
        decision = try step(decision.session, .clear, at: 21)
        #expect(decision.state == .safetyStopped)   // readings are back, but not yet for 15 s
        decision = try step(decision.session, .clear, at: 35)
        #expect(decision.state == .safetyStopped)
        decision = try step(decision.session, .clear, at: 36)
        #expect(decision.state == .protected && !decision.session.latchedSafetyStop && decision.session.stopReasons.isEmpty)
        // A new gap starts the count again.
        decision = try step(decision.session, SafetySignal(reasons: ["batteryUnknown"]), at: 40)
        decision = try step(decision.session, .clear, at: 45)
        decision = try step(decision.session, SafetySignal(reasons: ["batteryUnknown"]), at: 50)
        decision = try step(decision.session, .clear, at: 55)
        #expect(decision.state == .safetyStopped)
    }

    @Test("a real cause is never hidden by a later missing reading and never ends by itself")
    func realLatchStaysLatched() throws {
        func step(_ session: ProtectionSession, _ safety: SafetySignal, at t: Double) throws -> PolicyDecision {
            try PolicyEngine.evaluate(session: session, tasks: [makeTask()], health: healthy(), config: config(), armed: true,
                                      safety: safety, recoveryConflict: false, nowMonotonic: t)
        }
        var decision = try step(makeSession(), .clear, at: 10)
        decision = try step(decision.session, SafetySignal(reasons: ["thermalCritical"]), at: 20)
        decision = try step(decision.session, SafetySignal(reasons: ["lidUnknown"]), at: 21)
        #expect(Set(decision.session.stopReasons) == ["thermalCritical", "lidUnknown"])
        decision = try step(decision.session, .clear, at: 22)
        decision = try step(decision.session, .clear, at: 500)
        #expect(decision.state == .safetyStopped && decision.session.latchedSafetyStop)
    }

    @Test("with the lid closed and nothing held, new work waits instead of asking for a hold")
    func lidClosedWhileReadyDoesNotStartAHold() throws {
        let closed = try HealthSnapshot(batteryPercent: 80, powerSource: .ac, thermalPressure: .nominal, lidState: .closed)
        var decision = PolicyEngine.evaluate(session: try makeSession(), tasks: [try makeTask()], health: closed,
            config: try config(), armed: true, safety: .clear, recoveryConflict: false, nowMonotonic: 10)
        #expect(decision.state == .ready && decision.reasons == ["lidClosedNotHeld"])
        decision = PolicyEngine.evaluate(session: decision.session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: .clear, recoveryConflict: false, nowMonotonic: 15)
        #expect(decision.state == .protected)
        // Once held, closing the lid keeps the hold: that is the point of closed lid.
        decision = PolicyEngine.evaluate(session: decision.session, tasks: [try makeTask()], health: closed,
            config: try config(), armed: true, safety: .clear, recoveryConflict: false, nowMonotonic: 20)
        #expect(decision.state == .protected)
    }

    @Test("safety latches and requires explicit re-arm")
    func safetyLatchAndRearm() throws {
        var session = try makeSession()
        var decision = PolicyEngine.evaluate(
            session: session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 10
        )
        session = decision.session
        decision = PolicyEngine.evaluate(
            session: session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true,
            safety: SafetySignal(reasons: ["thermalSerious"]),
            recoveryConflict: false, nowMonotonic: 20
        )
        #expect(decision.state == .safetyStopped)
        session = decision.session
        // Hazard clears but holding work remains: latch holds.
        decision = PolicyEngine.evaluate(
            session: session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 30
        )
        #expect(decision.state == .safetyStopped)
        #expect(decision.reasons.contains("safetyLatched"))
        // Only explicit re-arm leaves safetyStopped.
        session = PolicyEngine.rearm(decision.session)
        #expect(session.latchedSafetyStop == false)
        decision = PolicyEngine.evaluate(
            session: session, tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 40
        )
        #expect(decision.state == .protected)
    }

    @Test("waiting never holds power, within or past its deadline")
    func waitingDeadline() throws {
        let session = try makeSession()
        let waiting = try makeTask(state: .waiting, waitUntil: 50)
        #expect(!PolicyEngine.holdsPower(waiting, now: 10))
        #expect(PolicyEngine.holdsSession(waiting, now: 10))
        #expect(!PolicyEngine.holdsSession(waiting, now: 60))
        var decision = PolicyEngine.evaluate(
            session: session, tasks: [waiting], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 10
        )
        #expect(decision.state != .protected)
        #expect(decision.session.taskIDs == Set(["task-1"]))
        decision = PolicyEngine.evaluate(
            session: decision.session, tasks: [waiting], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 60
        )
        #expect(decision.state != .protected)
    }

    @Test("unknown holds only through its bounded deadline and never extends cap")
    func unknownBounded() throws {
        let session = try makeSession(capAt: 1_000)
        let unknown = try makeTask(state: .unknown, unknownUntil: 50)
        var decision = PolicyEngine.evaluate(
            session: session, tasks: [unknown], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 10
        )
        #expect(decision.state == .protected)
        #expect(decision.session.capDeadlineMonotonic == 1_000)
        decision = PolicyEngine.evaluate(
            session: decision.session, tasks: [unknown], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: false, nowMonotonic: 60
        )
        // Unclear work still gets its countdown (owner decision 2026-11-11), then sleeps with the lid closed.
        #expect(decision.state == .completionGrace && decision.session.graceDeadlineMonotonic != nil)
        #expect(decision.reasons.contains("workUncertain"))
        #expect(!decision.reasons.contains("sleepRequested"))
        var grace = try makeSession(capAt: 1_000)
        grace.effectiveState = .completionGrace
        grace.graceDeadlineMonotonic = 20
        let closed = try HealthSnapshot(batteryPercent: 80, powerSource: .ac, thermalPressure: .nominal,
            lidState: .closed, internalDisplayState: .asleep, capabilityVerified: true)
        decision = PolicyEngine.evaluate(session: grace, tasks: [], health: closed,
            config: try config(), armed: true, safety: .clear, recoveryConflict: false,
            completionUncertain: true, nowMonotonic: 60)
        #expect(decision.state == .ready && decision.session.graceDeadlineMonotonic == nil)
        #expect(decision.reasons.contains("sleepRequested") && decision.reasons.contains("workUncertain"))
    }

    @Test("recovery conflict becomes recoveryRequired")
    func recoveryConflict() throws {
        let decision = PolicyEngine.evaluate(
            session: try makeSession(), tasks: [try makeTask()], health: try healthy(),
            config: try config(), armed: true, safety: .clear,
            recoveryConflict: true, nowMonotonic: 10
        )
        #expect(decision.state == .recoveryRequired)
    }

    @Test("config patch validates atomically and rejects unknown keys")
    func configValidation() throws {
        let base = try Configuration()
        var patch = ConfigPatch()
        patch.completionDelayMinutes = 5
        patch.batteryFloorPercent = 60  // above 10...50
        do {
            _ = try base.applying(patch)
            Issue.record("expected out-of-range throw")
        } catch let error {
            #expect(error == .outOfRange(field: "batteryFloorPercent", value: 60, allowed: "10...50"))
        }
        do {
            _ = try ConfigPatch(jsonDictionary: ["noSuchKey": true])
            Issue.record("expected unknown-key throw")
        } catch let error {
            #expect(error == .unknownKeys(["noSuchKey"]))
        }
        // Failed patch leaves base untouched (atomicity).
        #expect(base.completionDelayMinutes == 2)
    }

    @Test("migration clamps bounds and never arms")
    func migrationNeverArms() throws {
        let migrated = try Configuration.migrate(from: [
            "mode": "auto",
            "closedLidOptIn": true,
            "runCapMinutes": 9_999,
            "batteryFloorPercent": 1,
        ])
        #expect(migrated.mode == .off)
        #expect(migrated.closedLidOptIn == false)
        #expect(migrated.runCapMinutes == 480)
        #expect(migrated.batteryFloorPercent == 10)
    }

    @Test("model bounds reject invalid IDs, strings and percents")
    func modelBounds() throws {
        do {
            _ = try AgentTask(
                id: "", sessionID: "s", runID: "r", state: .working,
                evidenceKind: .lifecycle, confidence: .exact
            )
            Issue.record("expected empty-ID throw")
        } catch {
            #expect(error == .emptyID)
        }
        do {
            _ = try HealthSnapshot(batteryPercent: 101)
            Issue.record("expected percent throw")
        } catch {
            #expect(error == .outOfRange(field: "batteryPercent", value: 101))
        }
    }

    @Test("lifetime holds only Auto and cannot outrank safety or cap")
    func lifetimeContribution() throws {
        let auto = try makeSession()
        var decision = PolicyEngine.evaluate(
            session: auto, tasks: [], health: try healthy(), config: try config(),
            armed: true, safety: .clear, recoveryConflict: false,
            lifetimeHoldReason: "lifetimeRuleActive", nowMonotonic: 10)
        #expect(decision.state == .protected)
        #expect(decision.reasons == ["lifetimeRuleActive"])

        decision = PolicyEngine.evaluate(
            session: decision.session, tasks: [], health: try healthy(), config: try config(),
            armed: true, safety: .clear, recoveryConflict: false,
            lifetimeCompletionSuppressed: true, nowMonotonic: 20)
        #expect(decision.state == .ready)
        #expect(decision.reasons.contains("lifetimeEpochUnconfirmed"))
        #expect(decision.session.graceDeadlineMonotonic == nil)

        let timed = try makeSession(mode: .timed)
        decision = PolicyEngine.evaluate(
            session: timed, tasks: [], health: try healthy(), config: try config(),
            armed: true, safety: .clear, recoveryConflict: false,
            lifetimeHoldReason: "lifetimeRuleActive", nowMonotonic: 10)
        #expect(decision.state == .protected)
        #expect(decision.reasons == ["requestedProtection"])

        let expired = try makeSession(capAt: 10)
        decision = PolicyEngine.evaluate(
            session: expired, tasks: [], health: try healthy(), config: try config(),
            armed: true, safety: .clear, recoveryConflict: false,
            lifetimeHoldReason: "lifetimeRuleActive", nowMonotonic: 10)
        #expect(decision.state == .expired)
        #expect(decision.reasons == ["capReached"])

        decision = PolicyEngine.evaluate(
            session: auto, tasks: [], health: try healthy(), config: try config(),
            armed: true, safety: SafetySignal(reasons: ["thermalSerious"]),
            recoveryConflict: false, lifetimeHoldReason: "lifetimeRuleActive", nowMonotonic: 10)
        #expect(decision.state == .safetyStopped)
        #expect(decision.reasons == ["thermalSerious"])
    }
}

/// Spec 040 SC-001: pause and resume in the shared engine (the simulator and the app run the same function).
@Suite("Session pause (spec 040)")
struct PauseTests {
    private func step(_ session: ProtectionSession, at now: Double, safety: SafetySignal = .clear) throws -> PolicyDecision {
        PolicyEngine.evaluate(session: session, tasks: [], health: try healthy(), config: try config(), armed: true,
                              safety: safety, recoveryConflict: false, nowMonotonic: now)
    }

    @Test func pauseReleasesEveryHoldAndIgnoresSafetyWhileNothingIsHeld() throws {
        var session = try makeSession(mode: .timed, capAt: 3_600)
        session = try step(session, at: 10).session
        #expect(session.effectiveState == .protected)
        session.paused = true
        session.pausedUntilMonotonic = 10 + 1_800
        let paused = try step(session, at: 20, safety: SafetySignal(reasons: ["notCharging"]))
        #expect(paused.state == .ready && paused.reasons == ["paused"])
        #expect(!paused.session.latchedSafetyStop)
    }

    @Test func pauseEndResumesAndResumeRechecksSafety() throws {
        var session = try makeSession(mode: .timed, capAt: 7_200)
        session.paused = true
        session.pausedUntilMonotonic = 1_810
        #expect(try step(session, at: 1_000).state == .ready)
        // A sleep across the end: the next step after wake resumes.
        let resumed = try step(session, at: 2_500)
        #expect(resumed.state == .protected && !resumed.session.paused && resumed.session.pausedUntilMonotonic == nil)
        let refused = try step(session, at: 2_500, safety: SafetySignal(reasons: ["batteryFloor"]))
        #expect(refused.state == .safetyStopped && !refused.session.paused)
    }

    @Test func pausePastTheTimedEndEndsTheSession() throws {
        var session = try makeSession(mode: .timed, capAt: 600)
        session.paused = true
        session.pausedUntilMonotonic = nil   // until resumed
        let ended = try step(session, at: 600)
        #expect(ended.state == .expired && ended.reasons == ["capReached"] && !ended.session.paused)
        #expect(ended.session.capDeadlineMonotonic == 600)
    }

    @Test func pauseFieldsRoundTripAndOldSessionsDecode() throws {
        var session = try makeSession()
        session.paused = true
        session.pausedUntilMonotonic = 42
        let decoded = try JSONDecoder().decode(ProtectionSession.self, from: JSONEncoder().encode(session))
        #expect(decoded == session)
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(try makeSession())) as! [String: Any]
        old.removeValue(forKey: "paused"); old.removeValue(forKey: "pausedUntilMonotonic")
        let legacy = try JSONDecoder().decode(ProtectionSession.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(!legacy.paused && legacy.pausedUntilMonotonic == nil)
    }
}

/// Spec 040 SC-002 (Core half): the totals behind a session summary.
@Suite("Session tally (spec 040)")
struct SessionTallyTests {
    @Test func lidTimeBatteryAgentsAndPausesAddUp() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        var tally = SessionTally(sessionID: "session-1", mode: .auto, startedAt: start, monotonic: 0)
        func health(_ lid: LidState, _ power: PowerSource, _ battery: Double) throws -> HealthSnapshot {
            try HealthSnapshot(batteryPercent: battery, powerSource: power, thermalPressure: .nominal, cpuPercent: 5,
                               lidState: lid, internalDisplayState: .awake, capabilityVerified: true)
        }
        tally.observe(health: try health(.open, .ac, 90), workingAgents: ["Codex"], date: start, monotonic: 0)
        tally.observe(health: try health(.closed, .battery, 80), workingAgents: ["Codex", "Claude Code"], date: start, monotonic: 60)
        tally.observe(health: try health(.closed, .battery, 70.4), workingAgents: [], date: start, monotonic: 660)
        tally.observe(health: try health(.open, .battery, 69.6), workingAgents: [], date: start, monotonic: 700)
        tally.paused()
        let summary = tally.summary(endedAt: start.addingTimeInterval(725), endReason: "sessionStopped")
        #expect(summary.durationSeconds == 725 && summary.lidClosedSeconds == 600)
        #expect(summary.batteryStartPercent == 80 && summary.batteryEndPercent == 70)
        #expect(summary.agents == ["Claude Code", "Codex"] && summary.pauses == 1 && summary.endReason == "sessionStopped")
        let record = try StoredTransition(sessionID: "session-1", stateRevision: 1, category: .summary, newState: .ready,
                                          reasonCodes: ["sessionSummary", "sessionStopped"], summary: summary)
        let exported = ActivityStore.redacted(record, salt: "s")
        #expect(exported.summary == summary && exported.sessionPseudonym != "session-1")
    }
}
