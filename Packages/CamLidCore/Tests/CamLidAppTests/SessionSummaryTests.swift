import Foundation
import Testing
import CamLidCore
import CamLidCLI
@testable import CamLidApp

/// Spec 040 in the app: one summary row per session (SC-002).
@Suite("Session summary", .serialized)
struct SessionSummaryTests {
    @MainActor private func coordinator(_ defaults: MemoryPreferences, root: URL) -> AppCoordinator {
        AppCoordinator(locations: .test(root: root, history: root), preferences: defaults,
            healthReader: { try! HealthSnapshot(batteryPercent: 80, powerSource: .ac, thermalPressure: .nominal, lidState: .open) })
    }

    private func temporaryRoot() throws -> URL {
        let root = URL(fileURLWithPath: "/tmp/cl-summary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    @Test @MainActor func stopWritesOneSummary() async throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let defaults = MemoryPreferences()
        let app = coordinator(defaults, root: root)
        app.changeMode(.timed)
        await app.startPreviewSession(mode: .timed)
        #expect(app.session?.effectiveState == .protected)
        app.menuBarStopProtection()
        #expect(await app.flushHistory())
        let summaries = (await app.history.transitions(timeout: 10) ?? []).compactMap(\.summary)
        #expect(summaries.count == 1)
        #expect(summaries.first?.endReason == "sessionStopped" && summaries.first?.mode == .timed)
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
        let summaries = (await app.history.transitions(timeout: 10) ?? []).compactMap(\.summary)
        #expect(summaries.count == 1 && summaries.first?.endReason == "endedByRecovery")
        #expect(defaults.data(forKey: AppCoordinator.openTallyKey) == nil)
    }
}
