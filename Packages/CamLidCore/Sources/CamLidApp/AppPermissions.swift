import AppKit
import ApplicationServices

enum AppPermission: String, Codable, Sendable {
    case accessibility, notifications

    var settingsURL: URL {
        // shortcut: macOS Settings pane URLs are not stable; fall back to the Settings app.
        switch self {
        case .accessibility: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        case .notifications: URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!
        }
    }
}

@MainActor
final class AppPermissions {
    private let supported: Bool
    private let openSettings: (URL) -> Bool
    private let checkAccessibility: () -> Bool
    private let promptAccessibility: () -> Void
    /// Whether a selected editor reads its chat through Accessibility. The permission is asked for only then, never at launch.
    var accessibilityNeeded: () -> Bool = { false }
    /// `notRequired` (no selected editor needs it), `authorized`, or `denied` (not allowed, or not asked yet: macOS does not say which).
    private(set) var accessibility = "notRequired"
    private(set) var promptRequested = false
    private(set) var settingsError: String?

    init(supported: Bool = Bundle.main.bundleURL.pathExtension == "app",
         checkAccessibility: @escaping () -> Bool = { AXIsProcessTrusted() },
         promptAccessibility: @escaping () -> Void = {
             // The key is `kAXTrustedCheckOptionPrompt`, which Swift 6 will not read as a global.
             _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
         },
         openSettings: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.supported = supported
        self.checkAccessibility = checkAccessibility
        self.promptAccessibility = promptAccessibility
        self.openSettings = openSettings
    }

    var accessibilityGranted: Bool { accessibility == "authorized" }

    func refresh() {
        accessibility = supported && accessibilityNeeded() ? (checkAccessibility() ? "authorized" : "denied") : "notRequired"
    }

    /// Launch never asks for anything.
    func requestAtStartup() {}

    /// The user pressed Allow Accessibility. Nothing is asked unless a selected editor needs it.
    func requestAccessibility() {
        guard supported, accessibilityNeeded() else { return }
        promptRequested = true
        promptAccessibility()
        refresh()
    }

    func open(_ permission: AppPermission) {
        guard supported else { settingsError = tr("System Settings is unavailable in this host."); return }
        settingsError = nil
        if !openSettings(permission.settingsURL),
           !openSettings(URL(fileURLWithPath: "/System/Applications/System Settings.app")) {
            settingsError = permission == .accessibility
                ? tr("Couldn’t open System Settings. Open Privacy & Security › Accessibility.")
                : tr("Couldn’t open System Settings. Open Notifications from the Apple menu.")
        }
    }
}
