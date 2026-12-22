import AppKit
import CamLidCore
@testable import CamLidApp

@MainActor
struct QARefinementSupport {
    let root = URL(fileURLWithPath: "/tmp/camlid-refinement-" + UUID().uuidString)
    /// One in-memory store per fixture, shared by every coordinator it makes, so a "relaunch" sees the same settings.
    let preferences = MemoryPreferences()
    func makeCoordinator(failingWrites: Bool = false, outcomeNotifications: OutcomeNotifications? = nil, permissions: AppPermissions? = nil,
        healthReader: (() -> HealthSnapshot)? = { try! HealthSnapshot(batteryPercent: 80, powerSource: .ac, thermalPressure: .nominal, lidState: .open) },
        systemIdentity: (() -> (model: String?, osBuild: String?))? = nil) -> AppCoordinator {
        let failure: @Sendable (Data, URL) throws -> Void = { _, _ in throw CocoaError(.fileWriteNoPermission) }
        let writer: (@Sendable (Data, URL) throws -> Void)? = failingWrites ? failure : nil
        let app = AppCoordinator(locations: .test(root: root),
            preferences: preferences,
            settingsWriter: writer, outcomeNotifications: outcomeNotifications, permissions: permissions, healthReader: healthReader,
            // Never the real Mac identity or the real installed helper: a qualified row now matches the owner's Mac.
            helperController: HelperController(status: { .notInstalled }, keepAwakeApps: { [] }),
            holdTransportFactory: { NeverTransport() }, closedLidSupportRow: { nil }, systemIdentity: systemIdentity ?? { (nil, nil) },
            // Never the agents actually running on this Mac (this suite itself runs under one).
            activitySampler: { _ in ([], ContinuousTime.now) })
        app.useTestBudgets()
        return app
    }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
}


extension AppCoordinator {
    /// The app's short budgets (0.7 and 0.8 s) fail under CPU load, and a test then reports work that did not happen.
    func useTestBudgets() {
        _ = NSApplication.shared   // starting the coordinator installs the main menu, which crashes while NSApp is nil
        settingsWriteBudget = 30; historyBudget = 30; controlAllowance = 30
    }
}

/// All five M4b stories have isolated render/state fixtures. These never enter
/// AppCoordinator sensor/power inputs or a production preferences domain.
@MainActor
extension QARefinementSupport {
    func dashboardFixture(state: EffectiveState = .unavailable) -> DashboardData {
        DashboardData(mode: .auto, state: state, reasonText: "Isolated QA fixture",
            tasks: (0..<20).map { DashboardTaskRow(id: "fixture-\($0)", provider: "Codex long provider label", stateText: "unknown", confidenceText: "unknown") },
            taskSummaryText: "20 fixture tasks", temperatureText: "Unavailable · no qualified sensor",
            isStale: true, banner: .unsupported, bannerMessage: "Fixture · no power actuation", stopEnabled: false)
    }
    func preferencesFixture() throws -> SettingsEditor {
        let editor = SettingsEditor(configuration: try Configuration(completionDelayMinutes: 7), revision: 1)
        editor.configureAsyncAutosave { _, _ in .failed("Fixture storage failure") }
        return editor
    }
    func sensorFixtures() -> [SensorReadings] {
        [SensorReadings(thermalPressure: .nominal, measuredAtMonotonic: 20,
            lidObservation: LidObservation(state: .closed, sampledAtMonotonic: 20)),
         SensorReadings(thermalPressure: .critical, measuredAtMonotonic: 20,
            lidObservation: LidObservation(state: .open, sampledAtMonotonic: 10)),
         SensorReadings(measuredAtMonotonic: 20)]
    }
    func agentFixtures() throws -> [AgentBadgeState] {
        try ["orca", "codex", "opencode", "claude"].enumerated().map { index, provider in
            let state: TaskState = [.working, .waiting, .idle, .unknown][index]
            let task = try AgentTask(id: "fixture-" + provider, sessionID: "fixture", runID: provider,
                state: state, evidenceKind: .lifecycle, confidence: state == .unknown ? .unknown : .exact)
            return AgentBadgeState(provider: provider, enabled: true, tasks: [task], evidenceAgeSeconds: 0)
        }
    }
    func protectionFixture() -> ProtectionReadiness {
        ProtectionReadiness(facts: ProtectionReadinessFacts(buildKind: .release, supportRowID: nil,
            supportRowQualified: false, helperTrusted: false, helperAvailable: false, recoveryRequired: false,
            recoveryJournalReady: false, ownershipEvidence: .unknown, matchingGlobalOverrideObserved: false,
            backendVerified: false, leaseVerified: false, safetyQualifying: false, requestedClosedLidIntent: true))
    }
}

/// Fails every call, so a test coordinator can never reach the real helper.
struct NeverTransport: PowerHoldTransport {
    func send(_ action: HoldAction) async -> HoldReply? { nil }
    func close() {}
}
