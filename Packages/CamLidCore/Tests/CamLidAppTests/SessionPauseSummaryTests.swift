import Foundation
import Testing
import CamLidCore
import CamLidCLI
@testable import CamLidApp

/// Spec 040 in the app: pause and resume, and one summary row per session (SC-001, SC-002).
@Suite("Session pause and summary", .serialized)
struct SessionPauseSummaryTests {
    @MainActor private func coordinator(_ defaults: MemoryPreferences, root: URL) -> AppCoordinator {
        AppCoordinator(locations: .test(root: root, history: root), preferences: defaults,
            healthReader: { try! HealthSnapshot(batteryPercent: 80, powerSource: .ac, thermalPressure: .nominal, lidState: .open) })
    }

    private func temporaryRoot() throws -> URL {
        let root = URL(fileURLWithPath: "/tmp/cl-pause-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    @Test @MainActor func pauseHoldsNothingResumeHoldsAgainAndStopWritesOneSummary() async throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let defaults = MemoryPreferences()
        let app = coordinator(defaults, root: root)
        app.changeMode(.timed)
        await app.startPreviewSession(mode: .timed)
        #expect(app.session?.effectiveState == .protected)

        guard case .success(let seconds) = app.pauseSession(minutes: 30) else { Issue.record("pause refused"); return }
        #expect(seconds.map { abs($0 - 1_800) < 2 } == true)
        #expect(app.session?.effectiveState == .ready && app.session?.paused == true)
        #expect(app.dashboardData().statusTitle == "Paused")
        #expect(app.dashboardData().pausedText?.hasPrefix("Paused until ") == true)
        #expect(defaults.data(forKey: AppCoordinator.openTallyKey) != nil)
        #expect(app.pauseSession(minutes: 45) == .failure(.invalidDuration))

        if case .failure(let failure) = app.resumeSession() { Issue.record("resume refused: \(failure)") }
        #expect(app.session?.effectiveState == .protected && app.session?.paused == false)
        guard case .failure(.notPaused) = app.resumeSession() else { Issue.record("expected notPaused"); return }

        app.menuBarStopProtection()
        #expect(app.pauseSession(minutes: nil) == .failure(.noSession))
        #expect(await app.flushHistory())
        let summaries = (await app.history.transitions() ?? []).compactMap(\.summary)
        #expect(summaries.count == 1)
        #expect(summaries.first?.pauses == 1 && summaries.first?.endReason == "sessionStopped" && summaries.first?.mode == .timed)
        #expect(defaults.data(forKey: AppCoordinator.openTallyKey) == nil)
    }

    @Test @MainActor func aTallyLeftByACrashBecomesARecoverySummary() async throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let defaults = MemoryPreferences()
        let tally = SessionTally(sessionID: UUID().uuidString, mode: .auto, startedAt: Date(timeIntervalSince1970: 1_000), monotonic: 0)
        defaults.set(try JSONEncoder().encode(tally), forKey: AppCoordinator.openTallyKey)
        let app = coordinator(defaults, root: root)
        app.recoverSessionSummary()
        app.recoverSessionSummary()   // the key is gone: nothing more
        #expect(await app.flushHistory())
        let summaries = (await app.history.transitions() ?? []).compactMap(\.summary)
        #expect(summaries.count == 1 && summaries.first?.endReason == "endedByRecovery")
        #expect(defaults.data(forKey: AppCoordinator.openTallyKey) == nil)
    }

    @Test @MainActor func cliPauseAndResumeUseTheSamePath() async throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let app = coordinator(MemoryPreferences(), root: root)
        func operate(_ name: String, _ flags: [String: String] = [:]) async throws -> CLIResult {
            await app.operate(try JSONEncoder().encode(OperateRequest(name: name, options: CLIOptions(flags: flags))))
        }
        #expect(try await operate("pause", ["for": "30m"]).json.contains("noSession"))
        app.changeMode(.timed)
        await app.startPreviewSession(mode: .timed)
        #expect(try await operate("pause", ["for": "2h"]).json.contains("invalidDuration"))
        #expect(try await operate("pause").json.contains("invalidOptions"))
        let paused = try await operate("pause", ["until-resumed": "true"])
        #expect(paused.exitCode == 0 && app.session?.paused == true && app.session?.pausedUntilMonotonic == nil)
        #expect(try await operate("resume").exitCode == 0)
        #expect(app.session?.paused == false)
        app.changeMode(.off)
        #expect(await app.flushHistory())
    }
}
