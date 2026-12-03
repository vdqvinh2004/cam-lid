import Foundation
import UserNotifications
import CamLidCore

struct NotificationBudget {
    private var ordinary: [(key: String, time: Double)] = []
    private var criticalSession: String?
    private var criticalReasons: Set<String> = []
    mutating func admit(session: String, event: String, category: NotificationCategory, reason: String, now: Double) -> Bool {
        guard now.isFinite, now >= 0 else { return false }
        ordinary.removeAll { now - $0.time >= 600 || now < $0.time }
        if category == .safety || category == .restoration {
            if criticalSession != session { criticalSession = session; criticalReasons.removeAll() }
            let key = category.rawValue + ":" + reason
            guard criticalReasons.count < 64, criticalReasons.insert(key).inserted else { return false }
            return true
        }
        let key = session + ":" + event + ":" + category.rawValue + ":" + reason
        guard ordinary.count < 5, !ordinary.contains(where: { $0.key == key }) else { return false }
        ordinary.append((key, now)); return true
    }
}
@MainActor final class OutcomeNotifications {
    private var budget = NotificationBudget()
    private var phoneBudget = NotificationBudget()
    private var requesting = false
    private(set) var permission = "notDetermined"
    /// What the Notifications setting shows. Where macOS cannot ask (outside an app bundle), it is always unavailable.
    var permissionState: String { !supported ? "unavailable" : requesting ? "requesting" : permission }
    var onPermissionChanged: (() -> Void)?
    private var enabled: [NotificationCategory] = []
    private let supported: Bool
    private let readPermission: @MainActor () async -> String
    private let requestPermission: @MainActor () async throws -> Void
    private let deliver: @MainActor (UNNotificationRequest) async throws -> Void
    init(supported: Bool = Bundle.main.bundleURL.pathExtension == "app",
         readPermission: @escaping @MainActor () async -> String = {
             switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
             case .authorized: "authorized"
             case .denied: "denied"
             case .notDetermined: "notDetermined"
             case .provisional: "provisional"
             @unknown default: "unknown"
             }
         }, requestPermission: @escaping @MainActor () async throws -> Void = {
             _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
         }, deliver: @escaping @MainActor (UNNotificationRequest) async throws -> Void = {
             try await UNUserNotificationCenter.current().add($0)
         }) {
        self.supported = supported; self.readPermission = readPermission
        self.requestPermission = requestPermission; self.deliver = deliver
    }
    func configure(categories: [NotificationCategory]) { enabled = categories }
    func refresh() async {
        guard supported else { permission = "unavailable"; return }
        permission = await readPermission()
        onPermissionChanged?()
    }
    func authorizeFromUserAction() async {
        guard supported, !requesting else { return }
        requesting = true
        defer { requesting = false; onPermissionChanged?() }
        await refresh()
        guard permission == "notDetermined" else { return }
        onPermissionChanged?()
        do { try await requestPermission(); await refresh() }
        catch { permission = "unavailable" }
        onPermissionChanged?()
    }
    /// Called for every notification that passes the category and budget checks, whether or not macOS lets it show. Phone
    /// alerts (spec 036) follow it, so the phone gets the same categories and the same text.
    var onAdmitted: ((NotificationCategory, AlertText.Message) -> Void)?

    /// `message` is built by `AlertText` from fixed templates, agent display names and reason labels only.
    func emit(category: NotificationCategory, session: String, event: String, reason: String, now: Double, message: AlertText.Message) {
        guard enabled.contains(category) else { return }
        // The phone has its own budget: a Mac notification that macOS refuses must not use up the phone's.
        if phoneBudget.admit(session: session, event: event, category: category, reason: reason, now: now) { onAdmitted?(category, message) }
        guard supported else { return }
        Task { @MainActor in
            await refresh()
            guard enabled.contains(category), ["authorized", "provisional"].contains(permission),
                  budget.admit(session: session, event: event, category: category, reason: reason, now: now) else { return }
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: Self.content(message), trigger: nil)
            try? await deliver(request)
        }
    }

    static func content(_ message: AlertText.Message) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = message.title
        content.body = message.body
        content.sound = .default
        return content
    }
}
