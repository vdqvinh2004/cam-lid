import CamLidCore
import Foundation

/// Why a pause or resume did not happen. The raw value is the CLI's refusal reason.
enum PauseFailure: String, Error, Equatable {
    case appUnavailable, applicationTerminating, noSession, sessionStopped, notPaused, invalidDuration
}

/// Spec 040: pause and resume a session, and the one summary row each session gets in Activity.
extension AppCoordinator {
    static let pauseChoices = [30, 60]
    static let openTallyKey = "CamLidOpenSessionTally"

    /// Pauses for `minutes`, or until resumed when nil. While paused nothing is held (the engine evaluates to ready), so the
    /// Mac sleeps as usual. Pausing a paused session changes its end. The Timed end does not move (D3).
    @discardableResult
    func pauseSession(minutes: Int?) -> Result<Double?, PauseFailure> {
        guard !authorityUnavailable else { return .failure(.appUnavailable) }
        guard !terminationFlowActive else { return .failure(.applicationTerminating) }
        guard var active = session else { return .failure(.noSession) }
        guard ![.safetyStopped, .expired, .off].contains(active.effectiveState) else { return .failure(.sessionStopped) }
        if let minutes, !Self.pauseChoices.contains(minutes) { return .failure(.invalidDuration) }
        let now = uptime()
        if !active.paused { sessionTally?.paused() }
        active.paused = true
        active.pausedUntilMonotonic = minutes.map { now + Double($0) * 60 }
        session = active
        record(category: .stateTransition, newState: active.effectiveState, reasons: ["sessionPaused"])
        saveTally(force: true)
        refresh()
        return .success(active.pausedUntilMonotonic.map { $0 - now })
    }

    /// Resumes now. The session takes its holds again through the same checks as a start (D2).
    func resumeSession() -> Result<Void, PauseFailure> {
        guard !authorityUnavailable else { return .failure(.appUnavailable) }
        guard !terminationFlowActive else { return .failure(.applicationTerminating) }
        guard var active = session else { return .failure(.noSession) }
        guard active.paused else { return .failure(.notPaused) }
        active.paused = false
        active.pausedUntilMonotonic = nil
        session = active
        record(category: .stateTransition, newState: active.effectiveState, reasons: ["sessionResumed"])
        endIfResumeRefused()
        refresh()
        return .success(())
    }

    /// D2: a resume that a start would refuse (battery below the start level) ends the session with that reason. Heat,
    /// power and lid are checked by the policy on the next step, as for a running session.
    func endIfResumeRefused() {
        guard session != nil, let reason = config.batteryEntryRefusal(health: currentHealth()) else { return }
        record(category: .stateTransition, newState: .ready, reasons: ["resumeRefused", reason])
        sessionEndReason = reason
        session = nil
    }

    func pausedText(now: Double) -> String? {
        guard let active = session, active.paused else { return nil }
        guard let until = active.pausedUntilMonotonic else { return tr("Paused until resumed") }
        let end = Date().addingTimeInterval(max(0, until - now))
        return trf("Paused until %@", end.formatted(date: .omitted, time: .shortened))
    }

    // MARK: - Summary

    /// Called whenever the session is replaced or cleared: the old one gets its summary, a new one its tally.
    func sessionReplaced(old: ProtectionSession?) {
        if let old { writeSessionSummary(for: old, endReason: sessionEndReason ?? "sessionStopped") }
        sessionEndReason = nil
        sessionTally = session.map { SessionTally(sessionID: $0.id, mode: $0.requestedMode, startedAt: Date(), monotonic: uptime()) }
        lastTallySave = -.infinity
    }

    func writeSessionSummary(endReason: String) {
        guard let session else { return }
        writeSessionSummary(for: session, endReason: endReason)
    }

    private func writeSessionSummary(for ended: ProtectionSession, endReason: String) {
        guard let tally = sessionTally, tally.sessionID == ended.id else { return }
        sessionTally = nil
        // A stop after a safety stop or the cap ended nothing new: the session ended for that reason.
        let reason = ended.effectiveState == .safetyStopped ? ended.stopReasons.first ?? "safetyLatched"
            : ended.effectiveState == .expired ? "capReached" : endReason
        record(category: .summary, newState: ended.effectiveState, reasons: ["sessionSummary", reason],
               summary: tally.summary(endedAt: Date(), endReason: reason), sessionID: ended.id)
        preferences.removeObject(forKey: Self.openTallyKey)
    }

    func observeSessionTally(health: HealthSnapshot, badges: [AgentBadgeState], now: Double) {
        let working = badges.filter { $0.detectionEnabled && $0.workingCount > 0 }
            .map { AgentProviderCatalog.info(for: $0.provider)?.title ?? $0.provider }
        sessionTally?.observe(health: health, workingAgents: working, date: Date(), monotonic: now)
        saveTally(force: false)
    }

    /// The running tally is saved about once a minute, so a crash still leaves a summary at the next launch (FR-004).
    private func saveTally(force: Bool) {
        let now = uptime()
        guard let tally = sessionTally, force || now - lastTallySave >= 60,
              let data = try? JSONEncoder().encode(tally) else { return }
        lastTallySave = now
        preferences.set(data, forKey: Self.openTallyKey)
    }

    /// A tally left by a run that did not end its session becomes a summary marked "ended by recovery".
    func recoverSessionSummary() {
        guard let data = preferences.data(forKey: Self.openTallyKey) else { return }
        preferences.removeObject(forKey: Self.openTallyKey)
        guard let tally = try? JSONDecoder().decode(SessionTally.self, from: data) else { return }
        record(category: .summary, newState: .off, reasons: ["sessionSummary", "endedByRecovery"],
               summary: tally.summary(endedAt: tally.lastObservedAt, endReason: "endedByRecovery"), sessionID: tally.sessionID)
    }

    // MARK: - Status menu

    public var menuBarPaused: Bool { session?.paused == true }
    public var menuBarCanPause: Bool {
        guard let state = session?.effectiveState else { return false }
        return ![.safetyStopped, .expired, .off].contains(state) && !terminationFlowActive
    }
    public func menuBarPause(minutes: Int?) { pauseSession(minutes: minutes) }
    public func menuBarResume() { _ = resumeSession() }
}
