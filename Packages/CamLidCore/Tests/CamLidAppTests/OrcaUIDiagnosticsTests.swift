import Foundation
import Testing
import CamLidCore
import CamLidCLI
@testable import CamLidApp

@Suite("Bounded Orca UI read diagnostics") struct OrcaUIDiagnosticsTests {

    @Test func metadataSanitizesUnexpectedRolesAndNonFiniteFrames() {
        let step = OrcaUIStructureStep(depth: 1, role: "PRIVATE_TRANSCRIPT", rect: CGRect(x: CGFloat.infinity, y: 0, width: 20, height: 20))
        #expect(step.role == "other" && step.frame == nil)
        let valid = OrcaUIStructureStep(depth: 2, role: "AXGroup", rect: CGRect(x: 1, y: 2, width: 3, height: 4))
        #expect(valid.frame == [1, 2, 3, 4])
    }

    @Test @MainActor func statusPublishesFixedMetadataWithoutGrantingCoverage() throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        let reply = try JSONDecoder().decode(CLIResult.self, from: app.handleControl(.status, payload: Data()))
        let object = try #require(JSONSerialization.jsonObject(with: Data(reply.json.utf8)) as? [String: Any])
        let observation = try #require(object["orcaUIObservation"] as? [String: Any])
        let diagnostic = try #require(observation["readDiagnostics"] as? [String: Any])
        #expect(Set(diagnostic.keys) == ["stage", "nodesVisited", "axError", "arrayCount", "ancestorPath"])
        #expect((diagnostic["ancestorPath"] as? [Any])?.isEmpty == true)
        #expect(diagnostic["stage"] as? String == "notRead")
        #expect(diagnostic["nodesVisited"] as? Int == 0)
        #expect(observation["completionCoverageQualified"] as? Bool == false)
        #expect(object["powerActuation"] as? Bool == false)
    }
}
