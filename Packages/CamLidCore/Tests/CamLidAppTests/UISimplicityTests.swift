import CamKit
import Foundation
import Testing
import CamLidCore
import CamLidCLI
@testable import CamLidApp

@Suite("UI simplicity truth", .serialized)
struct UISimplicityTests {
    @Test func autoHidesTimerCountdownWithoutReservingSpace() {
        let auto = DashboardData(mode: .auto, state: .ready, reasonText: "", capRemainingSeconds: 900, stopEnabled: true)
        let timed = DashboardData(mode: .timed, state: .ready, reasonText: "", capRemainingSeconds: 900, stopEnabled: true)
        let infinite = DashboardData(mode: .timed, state: .ready, reasonText: "", stopEnabled: true)
        #expect(auto.timerRemainingSeconds == nil)
        #expect(timed.timerRemainingSeconds == 900)
        #expect(infinite.timerRemainingSeconds == nil)
    }
    @Test @MainActor func settingsAndUtilitySizingRemainIndependentOfLiveSessions() throws {
        let configuration = try Configuration()
        let editor = SettingsEditor(configuration: configuration, revision: 1)
        #expect(!editor.isDirty && editor.draft.mode == configuration.mode)
        editor.configureAutosave { _, revision in .saved(revision: revision + 1) }
        editor.setMode(.manual)
        #expect(editor.draft.runCapMinutes == configuration.runCapMinutes)
        editor.setMode(.timed)
        editor.selectPreset(30, field: .runCap)
        #expect(editor.draft.mode == .timed && editor.draft.runCapMinutes == 30)
        #expect(!editor.isDirty)
        #expect(ActivityLogView.preferredHeight(recordCount: 0, hasError: false) < ActivityLogView.preferredHeight(recordCount: 6, hasError: false))
        #expect(ActivityLogView.preferredHeight(recordCount: 100_000, hasError: true) <= 480)
        let unavailable = UpdatesView(snapshot: UpdateSnapshot(phase: .unavailable, reason: "noCompatibleUpdate"), canCheck: false, onCheck: {})
        let checking = UpdatesView(snapshot: UpdateSnapshot(phase: .checking, reason: "checkingReleases"), canCheck: false, onCheck: {})
        #expect(unavailable.showsButtons && !checking.showsButtons)
        #expect(Set(OnboardingPage.allCases.map(\.preferredHeight)).count == 1)
    }
    @Test @MainActor func infiniteChoiceSurvivesAutoAndMenusHideStopWhenIdle() async throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        let menu = MenuBarController(); menu.actions = app
        #expect(menu.buildMenu().items.first { $0.tag == 1 }?.title == "Auto")
        #expect(menu.buildMenu().items.first { $0.tag == 2 } == nil)   // no Stop item; the running mode is the stop control
        var patch = ConfigPatch(); patch.timerMinutes = 0
        guard case .saved = await app.applySettingsPatchAsync(patch, expectedRevision: 1) else { Issue.record("Could not save Infinite"); return }
        await app.activateDashboardMode(.auto, expectedRevision: 2)
        await app.activateDashboardMode(.auto, expectedRevision: 3)
        await app.activateDashboardMode(.timed, expectedRevision: 3)
        func status() throws -> [String: Any] {
            let reply = try JSONDecoder().decode(CLIResult.self, from: app.handleControl(.status, payload: Data()))
            return try #require(JSONSerialization.jsonObject(with: Data(reply.json.utf8)) as? [String: Any])
        }
        let infinite = try #require(status()["session"] as? [String: Any])
        #expect(infinite["capDeadlineMonotonic"] == nil)
        // The running mode's item stays enabled and checked: choosing it stops the session.
        let timedItem = try #require(menu.buildMenu().items.first { $0.tag == 3 })
        #expect(timedItem.isEnabled && timedItem.state == .on)
        _ = timedItem.target?.perform(timedItem.action, with: timedItem)
        #expect(app.session == nil)
        await app.activateDashboardMode(.auto, expectedRevision: 4)
        // A switch replaces the running session with one of the new mode, which starts its own cap (spec 031 D4).
        let bounded = try #require(status()["session"] as? [String: Any])
        #expect(bounded["requestedMode"] as? String == "auto")
        #expect(bounded["id"] as? String != infinite["id"] as? String)
        #expect(bounded["capDeadlineMonotonic"] as? Double == (bounded["startedAtMonotonic"] as? Double ?? 0) + 7200)
        await app.activateDashboardMode(.timed, expectedRevision: 5)
        let unlimitedAgain = try #require(status()["session"] as? [String: Any])
        // The saved Infinite choice survives the switch, so the new Timed session has no cap.
        #expect(unlimitedAgain["requestedMode"] as? String == "timed")
        #expect(unlimitedAgain["capDeadlineMonotonic"] == nil)
        await app.activateDashboardMode(.timed, expectedRevision: 6)
        var finite = ConfigPatch(); finite.timerMinutes = 5
        guard case .saved = await app.applySettingsPatchAsync(finite, expectedRevision: 6) else { Issue.record("Could not save finite timer"); return }
        await app.activateDashboardMode(.auto, expectedRevision: 7)
        let auto = try #require(status()["session"] as? [String: Any])
        await app.activateDashboardMode(.timed, expectedRevision: 8)
        let shortened = try #require(status()["session"] as? [String: Any])
        #expect(shortened["requestedMode"] as? String == "timed")
        #expect(shortened["id"] as? String != auto["id"] as? String)
        #expect(shortened["capDeadlineMonotonic"] as? Double == (shortened["startedAtMonotonic"] as? Double ?? 0) + 300)
        // Owner-approved cleanup (2026-11-01): three panes.
        #expect(SettingsSection.allCases.map(\.title) == ["General", "Agents", "Notifications", "Closed Lid", "Updates"])
    }
    @Test @MainActor func statusMenuHasNoDashboardItemAndTimedUsesTheSettingsDuration() async throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        let menu = MenuBarController(); menu.actions = app
        let items = menu.buildMenu().items
        #expect(items.contains { $0.title == "Show Dashboard" } == false)
        #expect(items.first { $0.tag == 3 }?.title == "Timed")
        #expect(items.first { $0.tag == 3 }?.isEnabled == true)
        var patch = ConfigPatch(); patch.timerMinutes = 45
        guard case .saved = await app.applySettingsPatchAsync(patch, expectedRevision: app.revision) else {
            Issue.record("Could not save the Timed duration"); return
        }
        app.menuBarStartTimedProtection()
        for _ in 0..<1_000 where app.session == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        let reply = try JSONDecoder().decode(CLIResult.self, from: app.handleControl(.status, payload: Data()))
        let status = try #require(JSONSerialization.jsonObject(with: Data(reply.json.utf8)) as? [String: Any])
        let session = try #require(status["session"] as? [String: Any])
        #expect(session["requestedMode"] as? String == "timed")
        // The Settings default (45 minutes) is the Timed duration, counted from the start.
        #expect((session["capDeadlineMonotonic"] as? Double ?? 0) - (session["startedAtMonotonic"] as? Double ?? 0) == 2_700)
    }

    @Test @MainActor func dashboardModesStartSwitchAndToggle() async throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        func status() throws -> [String: Any] {
            let reply = try JSONDecoder().decode(CLIResult.self, from: app.handleControl(.status, payload: Data()))
            return try #require(JSONSerialization.jsonObject(with: Data(reply.json.utf8)) as? [String: Any])
        }
        await app.activateDashboardMode(.timed, expectedRevision: 1)
        let first = try #require(status()["session"] as? [String: Any])
        await app.activateDashboardMode(.auto, expectedRevision: 2)
        let switched = try #require(status()["session"] as? [String: Any])
        #expect(switched["requestedMode"] as? String == "auto")
        // The switch replaces the session: the new Auto session has its own id and its own cap (spec 031 D4).
        #expect(switched["id"] as? String != first["id"] as? String)
        #expect(switched["capDeadlineMonotonic"] as? Double == (switched["startedAtMonotonic"] as? Double ?? 0) + 7200)
        await app.activateDashboardMode(.auto, expectedRevision: 3)
        #expect(try status()["session"] == nil)
        await app.activateDashboardMode(.manual, expectedRevision: 3)
        let noTimer = try #require(status()["session"] as? [String: Any])
        #expect(noTimer["requestedMode"] as? String == "manual")
        #expect(noTimer["capDeadlineMonotonic"] == nil)
        await app.activateDashboardMode(.off, expectedRevision: 4)
        #expect(try status()["session"] == nil)
        await app.activateDashboardMode(.manual, expectedRevision: 4)
        #expect(try status()["session"] != nil)
        #expect(try status()["powerActuation"] as? Bool == false)
    }

    @Test @MainActor func rejectedDashboardModeCannotStartSession() async throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator(failingWrites: true)
        await app.activateDashboardMode(.timed, expectedRevision: 1)
        #expect(!app.menuBarCanStop)
        let stale = QARefinementSupport(); defer { stale.cleanup() }
        let other = stale.makeCoordinator()
        await other.activateDashboardMode(.auto, expectedRevision: 0)
        #expect(!other.menuBarCanStop)
    }

    @Test func missingAndStaleMetricsNeverLookHealthy() throws {
        let missing = DashboardMetric.from(nil)
        #expect(missing.count == 4 && missing.allSatisfy { $0.value == "Unknown" })
        let health = try HealthSnapshot(batteryPercent: 42.4, powerSource: .battery,
            thermalPressure: .nominal, cpuPercent: 18.3, lidState: .open)
        let fresh = DashboardMetric.from(health)
        #expect(fresh.first { $0.id == "battery" }?.value == "42%")
        #expect(fresh.first { $0.id == "cpu" }?.value == "18%")
        #expect(fresh.first { $0.id == "thermal" }?.value == "Normal")
        #expect(!fresh.contains { $0.id == "temperature" })
        #expect(DashboardMetric.from(health, isStale: true).allSatisfy { $0.value == "Unknown" })
        #expect(health.cpuPercent == 18.3)
    }

    @Test func qualifiedTemperatureDoesNotReplacePressureAndStaleLidIsUnknown() throws {
        let temperature = TemperatureObservation(valueCelsius: 53.26, sensorID: "fixture-soc",
            displayName: "SoC", source: "qualified-test", sampledAtMonotonic: 100,
            availability: "available", reasonCode: nil)
        let health = try HealthSnapshot(thermalPressure: .critical,
            lid: LidObservation(state: .closed, sampledAtMonotonic: 100).projected(now: 110), temperature: temperature)
        let metrics = DashboardMetric.from(health)
        #expect(metrics.first { $0.id == "thermal" }?.value == "Critical · 53.3°C")   // one heat chip
        #expect(!metrics.contains { $0.id == "temperature" })
        #expect(metrics.first { $0.id == "lid" }?.value == "Unknown")
        #expect(metrics.first { $0.id == "thermal" }?.detail.contains("SoC: 53.3°C") == true)
    }

    /// The battery chip carries the battery's temperature ("90% · 43.0°C"), with no separate chip, and warms at 42 °C.
    @Test func batteryTemperatureSharesTheBatteryChip() throws {
        let heat = TemperatureObservation(valueCelsius: 43, sensorID: "fixture-battery", displayName: "Battery",
            source: "qualified-test", sampledAtMonotonic: 100, availability: "available", reasonCode: nil)
        let health = try HealthSnapshot(batteryPercent: 90, powerSource: .battery, thermalPressure: .nominal,
            lidState: .open, batteryTemperature: heat)
        let metrics = DashboardMetric.from(health)
        let battery = try #require(metrics.first { $0.id == "battery" })
        #expect(battery.value == "90% · 43.0°C")
        #expect(battery.attention)
        #expect(!metrics.contains { $0.id == "batteryTemperature" })
    }

    @Test func enrollmentSelectionDoesNotInventWork() throws {
        let work = try AgentTask(id: "codex/run", sessionID: "s", runID: "run",
            state: .working, evidenceKind: .lifecycle, confidence: .exact)
        #expect(AgentBadgeState(provider: "codex", enabled: false, tasks: [work]).compactDetail.contains("Active"))
        #expect(AgentBadgeState(provider: "codex", enabled: true, tasks: []).compactDetail == "Not detected")
        #expect(AgentBadgeState(provider: "codex", enabled: true, tasks: [], processCount: 1).observedState == "Unknown")
        #expect(AgentBadgeState(provider: "codex", enabled: true, tasks: [work]).compactDetail.contains("Active"))
    }

    @Test func eventTitlesAndSearchKeepRawReasons() throws {
        let event = try StoredTransition(stateRevision: 0, category: .configuration,
            previousState: .off, newState: .ready, reasonCodes: ["configApplied"])
        #expect(ActivityPresentation.title(event) == "Settings updated")
        #expect(ActivityFilter(query: "settings updated").matches(event))
        #expect(ActivityFilter(query: "configApplied").matches(event))
        #expect(!ActivityFilter(reasonCode: "agentEvent").matches(event))
        let transition = try StoredTransition(stateRevision: 1, category: .stateTransition,
            previousState: .ready, newState: .safetyStopped, reasonCodes: ["batteryFloor"])
        #expect(ActivityPresentation.title(transition).contains("→"))
    }

    @Test @MainActor func offStartCannotSelectModeOrCreateSession() async throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        var patch = ConfigPatch(); patch.mode = .off
        guard case .saved = await app.applySettingsPatchAsync(patch, expectedRevision: 1) else {
            Issue.record("Could not save Off"); return
        }
        #expect(app.menuBarCanStart) // Auto menu can start from the saved Off state.
        await app.startPreviewSession()
        let reply = try JSONDecoder().decode(CLIResult.self, from: app.handleControl(.status, payload: Data()))
        let status = try #require(JSONSerialization.jsonObject(with: Data(reply.json.utf8)) as? [String: Any])
        #expect(status["session"] == nil)
        #expect(status["mode"] as? String == "off")
        #expect(status["powerActuation"] as? Bool == false)
        #expect(await app.flushHistory())
        let events = FileHistoryStorage(directory: fixture.root.appendingPathComponent("history")).load()
        #expect(!events.contains { $0.reasonCodes.contains("sessionStarted") })
    }

    @Test @MainActor func offModeSettingsEventStaysOffInHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("camlid-ui-test-" + UUID().uuidString)
        let prefs = MemoryPreferences()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppCoordinator(locations: .test(root: root, history: root), preferences: prefs)
        app.useTestBudgets()
        var off = ConfigPatch(); off.mode = .off
        guard case .saved = await app.applySettingsPatchAsync(off, expectedRevision: 1) else {
            Issue.record("Off preference did not persist"); return
        }
        let storage = FileHistoryStorage(directory: root)
        var records: [StoredTransition] = []
        for _ in 0..<500 {
            records = storage.load()
            if records.contains(where: { $0.reasonCodes.contains("configApplied") }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(records.contains { $0.reasonCodes.contains("configApplied") && $0.newState == .off })
    }

    /// Infinite Timed ignores the session limit on the charger, so past that limit the Dashboard says how long the Mac has been
    /// kept awake and what the limit was; before it, and for a session with a deadline, it says nothing.
    @Test @MainActor func dashboardSaysWhenInfiniteTimedRunsPastTheSessionLimit() throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        func banner(startedSecondsAgo: Double, deadline: Double?, timer: Int = 0) throws -> String? {
            let now = ContinuousTime.now
            var session = try ProtectionSession(id: "long-1", requestedMode: .timed, armedClosedLid: false,
                                                startedAtMonotonic: now - startedSecondsAgo,
                                                capDeadlineMonotonic: deadline.map { now + $0 })
            session.effectiveState = .protected
            app.setSessionForTesting(session, timerMinutes: timer)
            return app.dashboardData().bannerMessage
        }
        let limit = Double(try Configuration().runCapMinutes) * 60
        #expect(try banner(startedSecondsAgo: limit - 600, deadline: nil)?.contains("longer than the session time limit") != true)
        let past = try #require(try banner(startedSecondsAgo: limit + 600, deadline: nil))
        #expect(past.contains("longer than the session time limit of \(Int(limit / 60)) min"))
        #expect(past.contains("kept the Mac awake for \(Int(limit / 60) + 10) min"))
        // With the helper, an Infinite session carries the lease's four-hour deadline and still gets the notice.
        #expect(try banner(startedSecondsAgo: limit + 600, deadline: 4 * 3600)?.contains("longer than the session time limit") == true)
        // A finite timer ends at its own deadline and says nothing here.
        #expect(try banner(startedSecondsAgo: limit + 600, deadline: 600, timer: 30)?.contains("longer than the session time limit") != true)
    }

    /// `Contents/Helpers/camlid` links to the app's executable, which is the command only under that exact name.
    @Test func theAppExecutableIsTheCommandOnlyWhenStartedAsCamlid() {
        #expect(CommandLineDispatch.isToolName("/Applications/CamLid.app/Contents/Helpers/camlid"))
        #expect(CommandLineDispatch.isToolName("/usr/local/bin/camlid") && CommandLineDispatch.isToolName("camlid"))
        #expect(!CommandLineDispatch.isToolName("/Applications/CamLid.app/Contents/MacOS/CamLid"))
        #expect(!CommandLineDispatch.isToolName("/tmp/camlid-copy") && !CommandLineDispatch.isToolName(nil))
    }
}
