import Testing
import AppKit
import SwiftUI
import CamLidCore
@testable import CamLidApp
struct AgentBadgeTests {
    @Test @MainActor func agentBadgeKeepsMarkInsidePaddedSlot() {
        let badge = AgentBadge(provider: "orca", title: "Orca")
        let host = NSHostingController(rootView: badge)
        host.sizingOptions = []
        let size = host.sizeThatFits(in: NSSize(width: 400, height: 100))
        #expect(AgentBadgeMetrics.markSize < AgentBadgeMetrics.markSlotSize)
        #expect(size.height >= AgentBadgeMetrics.markSlotSize + AgentBadgeMetrics.verticalPadding * 2)
    }

    @Test func orcaExplanationSeparatesReceiptAgeFromStateFreshness() throws {
        let task = try AgentTask(id: "orca/pane", sessionID: "outside", runID: "pane",
            state: .working, evidenceKind: .lifecycle, confidence: .inferred)
        let active = AgentBadgeState(provider: "orca", enabled: true, tasks: [task], evidenceAgeSeconds: 3)
        #expect(active.workingCount == 1 && active.observedState == "Active")
        #expect(active.observationExplanation.contains("Confidence: inferred"))
        #expect(active.observationExplanation.contains("Last update 3 seconds ago."))
        #expect(active.observationExplanation.contains("its own panes only"))
        for rows in [[], [try row("idle", .idle)]] {
            let inactive = AgentBadgeState(provider: "orca", enabled: true, tasks: rows, evidenceAgeSeconds: 0, cliDetected: true)
            #expect(inactive.installationText == "CLI detected" && inactive.workingCount == 0)
            #expect(inactive.observationExplanation.contains("its own panes only"))
        }
    }
    @Test func receiptExplanationRejectsInvalidAgesAndBoundsOldAgeText() {
        for age in [Double.nan, .infinity, -.infinity, -1] {
            let state = AgentBadgeState(provider: "orca", enabled: true, tasks: [], evidenceAgeSeconds: age)
            #expect(state.observationExplanation.contains("No update yet."))
        }
        let old = AgentBadgeState(provider: "orca", enabled: true, tasks: [], evidenceAgeSeconds: .greatestFiniteMagnitude)
        #expect(old.observationExplanation.contains("over an hour ago"))
    }
    @Test func processExplanationNeverPromotesInstallationOrPresenceToWork() {
        let state = AgentBadgeState(provider: "codex", enabled: true, tasks: [], processCount: 1, cliDetected: true)
        #expect(state.observedState == "Unknown" && state.workingCount == 0 && state.waitingCount == 0)
        #expect(state.observationExplanation.contains("Confidence: unknown") && state.observationExplanation.contains("a running process alone proves nothing"))
        #expect(AgentBadgeState.workingSummary([state]).contains("No selected agents reporting work"))
    }
    func row(_ id: String, _ state: TaskState) throws -> AgentTask {
        try AgentTask(id: "orca/" + id, sessionID: id, runID: id, state: state, evidenceKind: .lifecycle, confidence: .exact)
    }
    @Test func unknownCoverageIsNotPresentedAsAbsenceInCompactBadge() {
        let badge = AgentBadgeState(provider: "orca", enabled: true, tasks: [], observationKnown: false)
        #expect(badge.observedState == "Unknown" && badge.compactDetail == "No task reported")
    }
    @Test func enrollmentDoesNotInventActivity() {
        #expect(AgentBadgeState(provider: "codex", enabled: true, tasks: []).observedState == "Not detected")
    }
    @Test func parallelAndUnknownAggregation() throws {
        let rows = try [row("a", .idle), row("b", .working), row("c", .unknown)]
        let active = AgentBadgeState(provider: "orca", enabled: true, tasks: rows)
        #expect(active.observedState == "Active" && active.workingCount == 1 && active.unknownCount == 1)
        #expect(AgentBadgeState(provider: "orca", enabled: true, tasks: try [row("a", .idle), row("b", .unknown)]).observedState == "Unknown")
        #expect(AgentBadgeState(provider: "orca", enabled: false, tasks: rows).observedState == "Active")
    }
    @Test func staleIdleAndWaitingRemainDistinct() throws {
        // Orca's evidence stays fresh for its stale window (three polls): 16 s is Inactive, 46 s is stale.
        #expect(AgentBadgeState(provider: "orca", enabled: true, tasks: [try row("a", .idle)], evidenceAgeSeconds: 16).observedState == "Inactive")
        #expect(AgentBadgeState(provider: "orca", enabled: true, tasks: [try row("a", .idle)], evidenceAgeSeconds: 46).observedState == "Unknown")
        #expect(AgentBadgeState(provider: "orca", enabled: true, tasks: [try row("a", .waiting)], evidenceAgeSeconds: 16).observedState == "Waiting")
        let hashed = try AgentTask(id: "evt-123", sessionID: "s", runID: "r", state: .working, evidenceKind: .lifecycle, confidence: .exact)
        #expect(AgentBadgeState(provider: "codex", enabled: true, tasks: [hashed]).observedState == "Active")
    }
    @Test func dashboardShowsOnlyWorkingEnabledAgents() throws {        let working = AgentBadgeState(provider: "orca", enabled: true, tasks: [try row("a", .working)])
        let idle = AgentBadgeState(provider: "codex", enabled: true, tasks: [try row("b", .idle)])
        let disabled = AgentBadgeState(provider: "cursor", enabled: false, tasks: [try row("c", .working)])
        let unknown = AgentBadgeState(provider: "opencode", enabled: true, tasks: [try row("d", .unknown)])
        let data = DashboardData(mode: .auto, state: .ready, reasonText: "",
            agents: [working, idle, disabled, unknown])
        #expect(data.workingAgents.map(\.provider) == ["orca"])
        #expect(DashboardData(mode: .off, state: .off, reasonText: "").workingAgents.isEmpty)
    }
    @Test func settingsAvailabilityReflectsDetectionSupport() {
        let soon = AgentBadgeState(provider: "not-in-the-catalog", enabled: false, tasks: [])
        #expect(!soon.supportsDetection && soon.settingsUnavailableReason == "Support soon")
        let absent = AgentBadgeState(provider: "cursor", enabled: false, tasks: [])
        #expect(absent.supportsDetection && absent.settingsUnavailableReason == "Not detected")
        let cli = AgentBadgeState(provider: "freebuff", enabled: false, tasks: [], cliDetected: true)
        #expect(cli.settingsUnavailableReason == nil && cli.isDetected)
        let app = AgentBadgeState(provider: "antigravity", enabled: false, tasks: [], appDetected: true)
        #expect(app.settingsUnavailableReason == nil && app.installationText == "App detected")
    }

    /// Antigravity counts only its `agy` CLI process; the IDE app stays presence-only like Cursor, so its CPU never reads as work.
    @Test func antigravityIsObservedThroughItsCLIOnly() {
        #expect(AgentProviderCatalog.info(for: "antigravity")?.processNames == ["agy"])
        #expect(AppCoordinator.activityProviders.contains("antigravity"))
        #expect(!AppCoordinator.activityProviders.contains("cursor"))
    }

    @Test func providerMarksMapToBundledAssets() {
        for info in AgentProviderCatalog.providers {
            let state = AgentBadgeState(provider: info.id, enabled: true, tasks: [])
            #expect(state.markAssetName == info.assetName)
        }
        #expect(AgentBadgeState(provider: "opencode", enabled: true, tasks: []).markAssetName == nil)
        #expect(AgentBadgeState(provider: "opencode", enabled: true, tasks: []).usesVectorMark)
        #expect(AgentBadgeState(provider: "mystery", enabled: true, tasks: []).markAssetName == nil)
    }
    @Test @MainActor func bundledMarksLoadAtRuntime() {
        // Exercises the real production path (Bundle.module inside CamLidApp).
        for info in AgentProviderCatalog.providers where info.assetName != nil {
            guard let image = AgentMarkView.image(for: info.id) else {
                Issue.record("missing bundled mark: \(info.id)")
                continue
            }
            #expect(image.size.width > 0 && image.size.height > 0)
        }
        #expect(AgentMarkView.image(for: "opencode") == nil)
        #expect(AgentMarkView.image(for: "mystery") == nil)
    }
    @Test func waitingSummaryAndDetailStayDistinctFromWork() throws {
        let waiting = AgentBadgeState(provider: "opencode", enabled: true, tasks: [try row("a", .waiting)])
        #expect(waiting.waitingCount == 1 && waiting.observedState == "Waiting")
        #expect(waiting.compactDetail == "Waiting for user · 1 task")
        #expect(waiting.detail.contains("Waiting for user"))
        #expect(waiting.observationExplanation.contains("never keep the Mac awake"))
        #expect(AgentBadgeState.waitingSummary([waiting]) == "1 selected agent waiting for user")
        #expect(AgentBadgeState.waitingSummary([]) == "No selected agents waiting for user")
        let mixed = AgentBadgeState(provider: "orca", enabled: true, tasks: [try row("w", .working), try row("q", .waiting)])
        #expect(AgentBadgeState.waitingSummary([waiting, mixed]) == "1 selected agent waiting for user")
        #expect(AgentBadgeState.workingSummary([waiting, mixed]) == "1 selected agent reporting work")
    }
    @Test func dashboardListsWaitingSeparatelyFromWorking() throws {
        let working = AgentBadgeState(provider: "orca", enabled: true, tasks: [try row("a", .working)])
        let waiting = AgentBadgeState(provider: "opencode", enabled: true, tasks: [try row("b", .waiting)])
        let both = AgentBadgeState(provider: "codex", enabled: true, tasks: [try row("c", .working), try row("d", .waiting)])
        let data = DashboardData(mode: .auto, state: .ready, reasonText: "",
            agents: [working, waiting, both])
        #expect(data.workingAgents.map(\.provider) == ["codex", "orca"])
        #expect(data.waitingAgents.map(\.provider) == ["opencode"])
        #expect(data.listedAgents.map(\.provider) == ["codex", "opencode", "orca"])
    }
    /// Agents and playing music sources share one A–Z row on the Dashboard.
    @Test func dashboardBadgesMergeAgentsAndMusicAlphabetically() throws {
        let orca = AgentBadgeState(provider: "orca", enabled: true, tasks: [try row("o", .working)])
        let codex = AgentBadgeState(provider: "codex", enabled: true, tasks: [try row("c", .working)])
        let data = DashboardData(mode: .auto, state: .ready, reasonText: "", stopEnabled: true,
            agents: [orca, codex], playingMusic: [.spotify, .appleMusic])
        #expect(data.dashboardBadges.map(\.title) == ["Apple Music", "Codex", "Orca", "Spotify"])
    }
    @Test func agentBadgeDisplayOrderIsAlphabeticalAndDetectedFirst() {
        let windsurf = AgentBadgeState(provider: "windsurf", enabled: true, tasks: [])
        let codex = AgentBadgeState(provider: "codex", enabled: true, tasks: [], cliDetected: true)
        let aider = AgentBadgeState(provider: "aider", enabled: true, tasks: [])
        let antigravity = AgentBadgeState(provider: "antigravity", enabled: true, tasks: [], appDetected: true)
        let agents = [windsurf, codex, aider, antigravity]

        #expect(agents.sortedForAgentDisplay().map(\.title)
            == ["Aider", "Antigravity", "Codex", "Windsurf / Devin"])
        #expect(agents.sortedForAgentDisplay(detectedFirst: true).map(\.provider)
            == ["antigravity", "codex", "aider", "windsurf"])
    }
    @Test func mixedWorkingAndWaitingShowsBothCountsWaitingFirst() throws {
        let mixed = AgentBadgeState(provider: "orca", enabled: true, tasks: [try row("w", .working), try row("q", .waiting)])
        #expect(mixed.workingCount == 1 && mixed.waitingCount == 1)
        #expect(mixed.compactDetail.contains("Active") && mixed.compactDetail.contains("1 waiting"))
        #expect(mixed.detail.contains("1 waiting"))
        #expect(AgentBadgeState.workingSummary([mixed]) == "1 selected agent reporting work")
        #expect(AgentBadgeState.waitingSummary([mixed]) == "No selected agents waiting for user")
    }

    /// 2026-12-22: 20 agent processes at once made every scan incomplete, so Auto never trusted a completion.
    @Test @MainActor func manyAgentProcessesStillMakeACompleteScan() throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        let records = try (0..<60).map {
            try ProcessRecord(identity: ProcessIdentity(pid: Int32(100 + $0), startTime: 1), executableName: "codex",
                lastSeenMonotonic: ContinuousTime.now)
        }
        let candidates = ProcessDiscovery(provider: InMemoryProcessList(records: records),
            patterns: AgentProviderCatalog.processPatterns, maxFallbackEntries: NativeProcessList.maximumAgentProcesses).discover()
        app.receiveProcessSnapshot(candidates, complete: true, observedAt: ContinuousTime.now)
        #expect(app.badgeStates().first { $0.provider == "codex" }?.processCount == 60)
        #expect(app.utilityUIState().observationReady)
    }

    /// The CPU sampler kept 64 agents, picked in no order: a working one could be left out and read as finished.
    @Test func theActivitySamplerKeepsEveryAgent() throws {
        let sleepers = try (0..<70).map { _ in
            try Process.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["20"])
        }
        defer { sleepers.forEach { $0.terminate() } }
        // As a local model, which is sampled without a terminal.
        let sampled = NativeProcessList().activityProcesses(providerByName: ["sleep": "probe"], localModels: ["probe"])
        #expect(Set(sleepers.map(\.processIdentifier)).isSubset(of: Set(sampled.map(\.pid))))
    }

    /// `badgeStates()` attributes synthetic processes per provider from one snapshot. Only an injected in-memory process
    /// list is used: no observation, refresh, session or real process scan.
    @Test @MainActor func badgeStatesAttributeSyntheticProcessesPerProvider() throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        try #require(app.config.adapterEnrollment.isEmpty)
        func snapshot(complete: Bool) throws {
            let records = try [("codex", 101), ("claude", 102), ("claude", 103), ("bash", 104)].map { name, pid in
                try ProcessRecord(identity: ProcessIdentity(pid: pid, startTime: 1), executableName: name,
                    lastSeenMonotonic: ContinuousTime.now)
            }
            let candidates = ProcessDiscovery(provider: InMemoryProcessList(records: records),
                patterns: AgentProviderCatalog.processPatterns, maxFallbackEntries: 20).discover()
            #expect(candidates.map(\.provider).sorted() == ["claude", "claude", "codex"])
            app.receiveProcessSnapshot(candidates, complete: complete, observedAt: ContinuousTime.now)
        }
        func byProvider() -> [String: AgentBadgeState] {
            let badges = app.badgeStates()
            #expect(badges.map(\.provider) == AgentBadgeState.providers)
            return Dictionary(uniqueKeysWithValues: badges.map { ($0.provider, $0) })
        }

        // An incomplete scan shows the processes it saw but cannot prove anything else is absent.
        try snapshot(complete: false)
        let partial = byProvider()
        #expect(partial["codex"]?.processCount == 1 && partial["claude"]?.processCount == 2)
        #expect(partial["cursor"]?.processCount == 0 && partial["cursor"]?.observedState == "Unknown")

        try snapshot(complete: true)
        let badges = byProvider()
        for provider in ["codex", "claude"] {
            let badge = try #require(badges[provider])
            // A running process alone is presence, never work.
            #expect(badge.observedState == "Unknown" && badge.readiness == "disconnected" && badge.confidence == "unknown")
            #expect(badge.workingCount == 0 && badge.waitingCount == 0 && badge.unknownCount == 0)
            #expect(badge.evidenceAgeSeconds == nil && badge.isDetected && !badge.estimated)
        }
        #expect(badges["codex"]?.processCount == 1 && badges["claude"]?.processCount == 2)
        for badge in badges.values where !["codex", "claude"].contains(badge.provider) {
            #expect(badge.processCount == 0 && badge.workingCount == 0 && badge.evidenceAgeSeconds == nil, "\(badge.provider)")
            #expect(badge.observedState == "Not detected" && badge.readiness == "disconnected", "\(badge.provider)")
        }
        // Nothing is enrolled, so every row stays disabled while still showing what it saw.
        #expect(badges.values.allSatisfy { !$0.detectionEnabled })
        #expect(AgentBadgeState.workingSummary(Array(badges.values)).contains("No selected agents reporting work"))
    }
}
