import CamLidCore
import Foundation

/// Spec 040: the one summary row each session gets in Activity. (Pause was removed by the owner, 2026-12-03.)
extension AppCoordinator {
    static let openTallyKey = "CamLidOpenSessionTally"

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

}
