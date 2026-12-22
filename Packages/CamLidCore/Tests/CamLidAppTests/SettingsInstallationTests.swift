import Foundation
import os
import Testing
import Darwin
import CamLidCore
import CamLidCLI
@testable import CamLidApp

@Suite("Unconfirmed settings installation", .serialized)
struct SettingsInstallationTests {
    @Test @MainActor func cancelledBeforeInstallationAdmissionCannotInvokeInstaller() async throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
        let destination = fixture.root.appendingPathComponent("preferences.json")
        let preparer = PreferenceWritePreparer(writer: { data, url in try data.write(to: url) },
            installer: { _, _ in Issue.record("Cancelled installation invoked installer") })
        let source = try #require(await preparer.prepare(Data("{}".utf8), beside: destination, deadline: ContinuousTime.now + 30))
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await preparer.install(source, at: destination, deadline: ContinuousTime.now + 30) { _ in }
        }
        if case .failed = await cancelled.value {} else { Issue.record("Cancelled admission must fail") }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test @MainActor func confirmedFailureReplacesUncertaintyAndDiscardCannotHideStartedInstall() async throws {
        let editor = SettingsEditor(configuration: try Configuration(), revision: 1)
        editor.configureAsyncAutosave { _, _ in .unconfirmed("Outcome unconfirmed — still finishing") }
        editor.selectPreset(5, field: .completionDelay)
        #expect(!(await editor.settle(timeout: .seconds(10))))
        editor.installationPending = true
        editor.discard()
        #expect(editor.isDirty && editor.hasPendingWrites)
        #expect(editor.message?.contains("may apply later") == true)
        editor.installationFinished(success: false)
        #expect(!editor.isDirty && editor.message?.hasPrefix("Not applied") == true)
        editor.selectPreset(10, field: .completionDelay)
        #expect(!(await editor.settle(timeout: .seconds(10))))
        editor.installationFinished(success: false)
        #expect(editor.fieldMessages["completionDelayMinutes"]?.hasPrefix("Not applied") == true)
    }

    @Test @MainActor func lateInstallationIsUnconfirmedSerializedAndReconciledOnce() async throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let gate = InstallationGate(); defer { gate.release.signal() }
        let app = gate.coordinator(fixture) { source, destination in
            guard Darwin.rename(source.path, destination.path) == 0 else { throw POSIXError(.EIO) }
        }
        var patch = ConfigPatch(); patch.completionDelayMinutes = 7
        let outcome = await app.applySettingsPatchAsync(patch, expectedRevision: 1)
        guard case .unconfirmed = outcome else { Issue.record("Expected unconfirmed installation; got \(outcome)"); return }
        #expect(app.hasPendingSettingsInstallation)
        var other = ConfigPatch(); other.runCapMinutes = 30
        guard case .unconfirmed = await app.applySettingsPatchAsync(other, expectedRevision: 1) else { Issue.record("Expected serialized refusal"); return }
        guard case .failed = app.applySettingsPatch(other, expectedRevision: 1) else { Issue.record("Compatibility writer must refuse too"); return }
        #expect(!(await app.settleSettingsInstallation(timeout: 0.01)))
        gate.release.signal()
        #expect(await app.settleSettingsInstallation())
        let reply = try JSONDecoder().decode(CLIResult.self, from: app.handleControl(.configGet, payload: Data()))
        #expect(reply.json.contains("\"revision\":2") && reply.json.contains("\"completionDelayMinutes\":7"))
        #expect(reply.json.contains("\"runCapMinutes\":120"))
        #expect(await app.flushHistory())
        let records = FileHistoryStorage(directory: fixture.root.appendingPathComponent("history")).load()
        #expect(records.filter { $0.reasonCodes.contains("configApplied") }.count == 1)
        #expect(records.filter { $0.reasonCodes.contains("configCommitUnconfirmed") }.count == 1)
    }

    @Test @MainActor func controlTimeoutReportsReadBackRequiredAndLateFailureRetainsRevision() async throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let gate = InstallationGate(); defer { gate.release.signal() }
        let app = gate.coordinator(fixture) { _, _ in throw POSIXError(.EIO) }
        let options = CLIOptions(flags: ["patchJSON": "{\"completionDelayMinutes\":7}"])
        let data = try await app.handleControlAsync(.configSet, payload: JSONEncoder().encode(options),
            deadline: ContinuousTime.now + 10)
        let response = try JSONDecoder().decode(CLIResult.self, from: data)
        #expect(response.exitCode == 5 && response.json.contains("commitUnconfirmed"))
        #expect(response.json.contains("\"mayApplyLater\":true") && response.json.contains("\"readBackRequired\":true"))
        gate.release.signal()
        #expect(await app.settleSettingsInstallation())
        let saved = try JSONDecoder().decode(CLIResult.self, from: app.handleControl(.configGet, payload: Data()))
        #expect(saved.json.contains("\"revision\":1") && saved.json.contains("\"completionDelayMinutes\":2"))
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("history/preferences.json").path))
        #expect(await app.flushHistory())
    }

    @Test @MainActor func lateConfirmedValueClearsOnlyMatchingUnconfirmedInput() async throws {
        let editor = SettingsEditor(configuration: try Configuration(), revision: 1)
        editor.configureAsyncAutosave { _, _ in .unconfirmed("Outcome unconfirmed — storage is still finishing") }
        editor.selectPreset(5, field: .completionDelay)
        #expect(!(await editor.settle(timeout: .seconds(10))))
        #expect(editor.isDirty)
        var matching = try Configuration(); matching.completionDelayMinutes = 5
        editor.receive(configuration: matching, revision: 2)
        #expect(!editor.isDirty && editor.message == "Applied")
        editor.selectPreset(10, field: .completionDelay)
        #expect(!(await editor.settle(timeout: .seconds(10))))
        var unrelated = matching; unrelated.runCapMinutes = 30
        editor.receive(configuration: unrelated, revision: 3)
        #expect(editor.isDirty && editor.numbers[.completionDelay] == "10")
    }
}

private final class InstallationGate: Sendable {
    let release = DispatchSemaphore(value: 0)
    private let expiry = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    @MainActor func coordinator(_ fixture: QARefinementSupport,
                                install: @escaping @Sendable (URL, URL) throws -> Void) -> AppCoordinator {
        let app = AppCoordinator(locations: .test(root: fixture.root), preferences: fixture.preferences,
            settingsInstaller: { [self] source, destination in
                // Expire only after admission and keep the write pending until the assertions finish.
                guard let expire = expiry.withLock({ $0 }) else { throw POSIXError(.EINVAL) }
                expire()
                guard release.wait(timeout: .now() + 10) == .success else { throw POSIXError(.ETIMEDOUT) }
                try install(source, destination)
            }, settingsInstallTimeout: { [self] _, expire in expiry.withLock { $0 = expire } })
        app.useTestBudgets()
        return app
    }
}
