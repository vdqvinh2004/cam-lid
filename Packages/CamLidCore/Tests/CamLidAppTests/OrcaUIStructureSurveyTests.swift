import Foundation
import Testing
import CamLidCore
import CamLidCLI
@testable import CamLidApp

@Suite("QA-only bounded structural survey") struct OrcaUIStructureSurveyTests {

    @Test @MainActor func ordinaryStatusHasNoSurveyOrActivityQualification() throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        let reply = try JSONDecoder().decode(CLIResult.self, from: app.handleControl(.status, payload: Data()))
        let object = try #require(JSONSerialization.jsonObject(with: Data(reply.json.utf8)) as? [String: Any])
        #expect(object["orcaUIStructureSurvey"] is NSNull)
        #expect((object["orcaUIObservation"] as? [String: Any])?["completionCoverageQualified"] as? Bool == false)
        #expect(object["powerActuation"] as? Bool == false)
    }
}
