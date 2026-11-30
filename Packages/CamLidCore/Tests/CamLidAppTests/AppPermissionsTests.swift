import AppKit
import Foundation
import SwiftUI
import Testing
import CamLidCore
import CamLidCLI
@testable import CamLidApp

@Suite("Native app permissions") @MainActor struct AppPermissionsTests {
    /// Accessibility is asked for only while a selected editor reads its chat through it, and never at launch.
    @Test func accessibilityIsNeverAskedAtStartupOrWithoutAnEditorThatNeedsIt() {
        var reads = 0, prompts = 0
        let permissions = AppPermissions(supported: true,
            checkAccessibility: { reads += 1; return false }, promptAccessibility: { prompts += 1 })
        permissions.requestAtStartup(); permissions.requestAtStartup()
        permissions.refresh(); permissions.requestAccessibility()
        #expect(permissions.accessibility == "notRequired" && reads == 0 && prompts == 0 && !permissions.promptRequested)
        permissions.accessibilityNeeded = { true }
        permissions.requestAtStartup(); permissions.refresh()
        #expect(permissions.accessibility == "denied" && prompts == 0 && !permissions.accessibilityGranted)
        permissions.requestAccessibility()
        #expect(prompts == 1 && permissions.promptRequested)
    }

    @Test func accessibilityReadsAuthorizedOnlyWhenNeededAndTrusted() {
        let permissions = AppPermissions(supported: true, checkAccessibility: { true }, promptAccessibility: {})
        permissions.refresh()
        #expect(permissions.accessibility == "notRequired" && !permissions.accessibilityGranted)
        permissions.accessibilityNeeded = { true }
        permissions.refresh()
        #expect(permissions.accessibility == "authorized" && permissions.accessibilityGranted)
        let unsupported = AppPermissions(supported: false, checkAccessibility: { Issue.record("A test host never reads trust"); return true })
        unsupported.accessibilityNeeded = { true }
        unsupported.refresh()
        #expect(unsupported.accessibility == "notRequired")
    }

    @Test func unsupportedHostNeverOpensSettings() {
        let permissions = AppPermissions(supported: false,
            openSettings: { _ in Issue.record("Unsupported host Settings"); return false })
        permissions.open(.notifications)
        #expect(permissions.settingsError != nil && !permissions.promptRequested)
    }

    @Test func settingsDestinationsAndTheirFailureMessages() {
        var urls: [URL] = []
        let fallback = URL(fileURLWithPath: "/System/Applications/System Settings.app")
        let permissions = AppPermissions(supported: true, openSettings: { urls.append($0); return false })
        permissions.open(.accessibility)
        #expect(urls == [AppPermission.accessibility.settingsURL, fallback] && permissions.settingsError != nil)
        let accessibilityError = permissions.settingsError
        urls.removeAll()
        permissions.open(.notifications)
        #expect(urls == [AppPermission.notifications.settingsURL, fallback])
        #expect(permissions.settingsError != nil && permissions.settingsError != accessibilityError)
        let success = AppPermissions(supported: true, openSettings: { _ in true })
        success.open(.notifications)
        #expect(success.settingsError == nil)
    }

    /// A request from Settings prompts only while a selected editor needs Accessibility; selecting VS Code is what makes it so.
    @Test func anAuthorizeRequestPromptsOnlyWhileASelectedEditorNeedsAccessibility() throws {
        var prompts = 0
        let permissions = AppPermissions(supported: true, checkAccessibility: { false }, promptAccessibility: { prompts += 1 },
            openSettings: { _ in true })
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator(permissions: permissions)
        func status() throws -> [String: Any] {
            let reply = try JSONDecoder().decode(CLIResult.self, from: app.handleControl(.status, payload: Data()))
            let object = try #require(JSONSerialization.jsonObject(with: Data(reply.json.utf8)) as? [String: Any])
            return try #require(object["permissions"] as? [String: Any])
        }
        app.receiveUtilityEvent(.authorizeAccessibility)
        app.receiveUtilityEvent(.visibility(dashboard: false, settings: true))
        app.receiveUtilityEvent(.refreshPermissions)
        #expect(prompts == 0 && !permissions.promptRequested)
        #expect(try status()["accessibility"] as? String == "notRequired")
        var patch = ConfigPatch(); patch.adapterEnrollment = ["vscode"]
        guard case .saved = app.applySettingsPatch(patch, expectedRevision: 1) else { Issue.record("Could not select VS Code"); return }
        app.receiveUtilityEvent(.refreshPermissions)
        #expect(try status()["accessibility"] as? String == "denied")
        app.receiveUtilityEvent(.authorizeAccessibility)
        #expect(prompts == 1 && permissions.promptRequested)
        app.receiveUtilityEvent(.openPermissionSettings(.accessibility))
        #expect(permissions.settingsError == nil)
    }

    @Test func optionalNotificationRequestDoesNotEnableAlertCategories() async throws {
        var status = "notDetermined", prompts = 0
        let notifications = OutcomeNotifications(supported: true, readPermission: { status }, requestPermission: { prompts += 1; status = "authorized" },
            deliver: { _ in Issue.record("Permission is not a notification") })
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator(outcomeNotifications: notifications)
        app.receiveUtilityEvent(.authorizeNotifications)
        for _ in 0..<20 { await Task.yield() }
        #expect(prompts == 1 && notifications.permission == "authorized")
        let reply = try JSONDecoder().decode(CLIResult.self, from: app.handleControl(.status, payload: Data()))
        let object = try #require(JSONSerialization.jsonObject(with: Data(reply.json.utf8)) as? [String: Any])
        #expect(object["powerActuation"] as? Bool == false)
    }

    @Test(arguments: ["authorized", "denied", "unavailable", "unknown"]) func notificationsPaneRendersWithoutOSRequests(_ status: String) throws {
        let editor = SettingsEditor(configuration: try Configuration(), revision: 1, section: .general)
        editor.notificationPermission = status
        editor.onAuthorizeNotifications = { Issue.record("Rendering cannot request notifications") }
        let host = NSHostingController(rootView: SettingsView(editor: editor, statusSummary: "No power",
            onCommit: { _, _ in Issue.record("Permissions cannot save config"); return .failed("Fixture") }, onClose: {}, onOpenActivityLog: {}))
        host.view.frame = NSRect(x: 0, y: 0, width: 580, height: 500)
        host.view.layoutSubtreeIfNeeded()
        #expect(host.view.fittingSize.width > 0 && host.view.fittingSize.height > 0)
        func hasScrollView(_ view: NSView) -> Bool {
            view is NSScrollView || view.subviews.contains { hasScrollView($0) }
        }
        #expect(hasScrollView(host.view))
        #expect(!editor.isDirty && editor.revision == 1)
        let data = try JSONEncoder().encode(UtilityUIEvent.openPermissionSettings(.notifications))
        guard case .openPermissionSettings(.notifications) = try JSONDecoder().decode(UtilityUIEvent.self, from: data) else {
            Issue.record("Notifications route did not round-trip"); return
        }
    }
}
