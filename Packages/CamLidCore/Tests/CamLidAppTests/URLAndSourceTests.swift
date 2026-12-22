import Foundation
import Testing
import CamLidCore
import CamLidCLI
@testable import CamLidApp

/// Spec 039 in the app: `camlid://` links, the session source, and relative or clock-time timer changes.
@Suite("camlid:// links and session source", .serialized)
struct URLAndSourceTests {
    @MainActor private func coordinator(root: URL) -> AppCoordinator {
        AppCoordinator(locations: .test(root: root, history: root), preferences: MemoryPreferences(),
            healthReader: { try! HealthSnapshot(batteryPercent: 80, powerSource: .ac, thermalPressure: .nominal, lidState: .open) })
    }

    private func temporaryRoot() throws -> URL {
        let root = URL(fileURLWithPath: "/tmp/cl-url-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    @MainActor private func operate(_ app: AppCoordinator, _ name: String, _ positionals: [String] = [],
                                    _ flags: [String: String] = [:]) async throws -> [String: Any] {
        let result = await app.operate(try JSONEncoder().encode(OperateRequest(name: name, options: CLIOptions(flags: flags, positionals: positionals))))
        return try #require(JSONSerialization.jsonObject(with: Data(result.json.utf8)) as? [String: Any])
    }

    @MainActor private func reasons(_ app: AppCoordinator) async -> [[String]] {
        _ = await app.flushHistory()
        return (await app.history.transitions(timeout: 10) ?? []).map(\.reasonCodes)
    }

    @Test @MainActor func aLinkStartsWithItsSourceNeverReplacesAndRecordsRefusals() async throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let app = coordinator(root: root)

        let refused = try await operate(app, "open-url", ["camlid://config?mode=timed"])
        #expect(refused["reason"] as? String == "urlUnknownAction" && app.session == nil)

        let started = try await operate(app, "open-url", ["camlid://start?mode=timed&minutes=30"])
        #expect(started["accepted"] as? Bool == true && app.session?.requestedMode == .timed && app.sessionSource == .url)
        #expect(started["durationSeconds"] as? Int == 1_800)

        // A running session of another mode is not replaced by a link.
        let second = try await operate(app, "open-url", ["camlid://start?mode=auto"])
        #expect(second["reason"] as? String == "sessionAlreadyActive" && app.session?.requestedMode == .timed)

        let toggled = try await operate(app, "open-url", ["camlid://toggle"])
        #expect(toggled["action"] as? String == "stop" && app.session == nil)
        _ = try await operate(app, "open-url", ["camlid://toggle"])
        #expect(app.session?.requestedMode == .auto && app.sessionSource == .url)
        _ = try await operate(app, "open-url", ["camlid://stop"])
        #expect(app.session == nil)

        let recorded = await reasons(app)
        #expect(recorded.contains(["urlRefused", "urlUnknownAction"]))
        #expect(recorded.contains(["urlRefused", "sessionAlreadyActive"]))
        #expect(recorded.contains(["sessionStarted", "source:url"]))
    }

    @Test @MainActor func theSourceIsUIUnlessACommandSaysOtherwise() async throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let app = coordinator(root: root)
        await app.startPreviewSession(mode: .auto)
        #expect(app.sessionSource == .ui)
        app.menuBarStopProtection()
        _ = await app.startFromControl(try JSONEncoder().encode(CLIOptions(flags: ["mode": "auto", "source": "shortcuts"])))
        #expect(app.sessionSource == .shortcuts)
        app.menuBarStopProtection()
        _ = await app.startFromControl(Data())
        #expect(app.sessionSource == .cli)
        app.menuBarStopProtection()
        let recorded = await reasons(app)
        for source in ["ui", "shortcuts", "cli"] { #expect(recorded.contains(["sessionStarted", "source:" + source])) }
    }

    @Test @MainActor func theTimerTakesMinutesAddedOrRemovedAndAClockTime() async throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let app = coordinator(root: root)
        #expect(try await operate(app, "session duration", ["+15m"])["reason"] as? String == "noTimedSession")
        app.changeMode(.timed)
        await app.startPreviewSession(mode: .timed)
        #expect(try await operate(app, "session duration", ["60m"])["durationSeconds"] as? Int == 3_600)
        #expect(try await operate(app, "session duration", ["+15m"])["durationSeconds"] as? Int == 4_500)
        #expect(try await operate(app, "session duration", ["-70m"])["durationSeconds"] as? Int == 300)
        #expect(try await operate(app, "session duration", ["-1m"])["reason"] as? String == "invalidDuration")
        #expect(try await operate(app, "session duration", ["+15"])["reason"] as? String == "invalidDuration")
        #expect(try await operate(app, "session duration")["reason"] as? String == "invalidOptions")
        #expect(try await operate(app, "session duration", ["45m"], ["until": "10:00"])["reason"] as? String == "invalidOptions")
        #expect(try await operate(app, "session duration", [], ["until": "9"])["reason"] as? String == "invalidUntil")

        let parts = Calendar.current.dateComponents([.hour, .minute], from: Date().addingTimeInterval(2 * 3_600))
        let until = String(format: "%02d:%02d", parts.hour!, parts.minute!)
        let seconds = try #require(try await operate(app, "session duration", [], ["until": until])["durationSeconds"] as? Int)
        #expect((119 * 60...121 * 60).contains(seconds))
        app.changeMode(.off)
        _ = await app.flushHistory()
    }
}
