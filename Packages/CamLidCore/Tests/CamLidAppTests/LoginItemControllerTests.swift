import Foundation
import Testing
import CamLidCLI
import CamKit
import CamLidCore
@testable import CamLidApp

@Suite("M8 login intent") struct LoginItemControllerTests {
    @Test @MainActor func savedLoginIntentNeverResumesAMode() throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        var patch = ConfigPatch(); patch.launchAtLogin = true; patch.mode = .auto
        guard case .saved = app.applySettingsPatch(patch, expectedRevision: 1) else {
            Issue.record("Login intent did not save"); return
        }
        let restarted = fixture.makeCoordinator()
        let reply = try JSONDecoder().decode(CLIResult.self, from: restarted.handleControl(.status, payload: Data()))
        let object = try JSONSerialization.jsonObject(with: Data(reply.json.utf8)) as! [String: Any]
        #expect(object["configuredMode"] as? String == "auto")
        #expect(object["activeSessionMode"] is NSNull && object["powerActuation"] as? Bool == false)
    }
    /// CamLid's login item is CamKit's: reading the state never registers, and a failure stays visible until a refresh.
    @Test @MainActor func noRegistrationDuringStatusReadAndErrorsRemainVisible() {
        var registered = 0; var disabled = 0
        let item = CamLoginItem(status: { .notRegistered }, register: { registered += 1 }, unregister: { disabled += 1 })
        item.refresh()
        #expect(item.state == .notRegistered && registered == 0 && disabled == 0)
        item.set(true)
        #expect(registered == 1 && item.state == .notRegistered)
        item.set(false)
        #expect(disabled == 1)
        let failing = CamLoginItem(status: { .requiresApproval }, register: { throw TestFailure.denied }, unregister: {})
        failing.set(true)
        #expect(failing.state == .error && failing.note != nil)
        failing.refresh(); #expect(failing.state == .requiresApproval)
        // The state crosses to the Settings process as its raw value, the strings CamLid used before.
        #expect(CamLoginItem.State.allCases.map(\.rawValue) == ["enabled", "requiresApproval", "notRegistered", "notFound", "error"])
    }
}
private enum TestFailure: Error { case denied }
