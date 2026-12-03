import CamLidCLI
import CamLidCore
import Foundation

/// Spec 036: phone alerts in the app. Settings and `camlid alerts` both change them through `changePhoneAlerts`.
extension AppCoordinator {
    func wirePhoneAlerts() {
        phoneAlerts.isAway = { [weak self] in
            self?.latestHealth?.lidState == .closed || PhoneAlerts.screenLocked()
        }
        phoneAlerts.onDropped = { [weak self] channel, code in
            guard let self else { return }
            // The code is a fixed reason (`rateLimited`, `httpStatus:403`, `networkError`); it never holds a secret.
            self.record(category: .configuration, newState: self.sessionStateForRecord(),
                        reasons: ["phoneAlertDropped", channel.rawValue + ":" + code])
        }
        phoneAlerts.onChanged = { [weak self] in
            guard let self, self.utilityUI?.isRunning == true else { return }
            self.utilityUI?.send(.update(self.utilityUIState()))
        }
        outcomeNotifications.onAdmitted = { [weak self] _, message in
            guard let self else { return }
            self.phoneAlerts.forward(message, battery: self.latestHealth?.batteryPercent.map { Int($0.rounded()) })
        }
    }

    /// One change; the refusal reason, or nil when applied or started.
    @discardableResult
    func changePhoneAlerts(_ change: PhoneAlertsChange) -> String? {
        let refusal = phoneAlerts.apply(change)
        if refusal == nil, case .enable(let channel, let on) = change {
            record(category: .configuration, newState: sessionStateForRecord(),
                   reasons: [on ? "phoneAlertsOn" : "phoneAlertsOff", channel.rawValue])
        }
        if refusal == nil, case .clear(let channel) = change {
            record(category: .configuration, newState: sessionStateForRecord(), reasons: ["phoneAlertsCleared", channel.rawValue])
        }
        return refusal
    }

    // MARK: - camlid alerts

    func alertsOperation(_ name: String, _ options: CLIOptions) -> CLIResult {
        let command = name.replacingOccurrences(of: " ", with: "-")
        let channel = options.positionals.first.flatMap(PhoneChannel.init(rawValue:))
        switch name {
        case "alerts status":
            return CLIReply.read(command, alertsObject())
        case "alerts test":
            guard let channel else { return CLIReply.refused(command, reason: "invalidOptions") }
            if let refusal = changePhoneAlerts(.test(channel)) { return CLIReply.refused(command, reason: refusal) }
            return CLIReply.done(command, changed: false, ["channel": channel.rawValue, "sending": true])
        case "alerts clear":
            guard let channel else { return CLIReply.refused(command, reason: "invalidOptions") }
            if let refusal = changePhoneAlerts(.clear(channel)) { return CLIReply.refused(command, reason: refusal) }
            return CLIReply.done(command, changed: true, alertsObject())
        default:
            return alertsSet(command, options)
        }
    }

    /// `alerts set <ntfy|telegram|away-only> <on|off> [--server URL] [--secret topic|token|chat-id] [--find-chat]`.
    /// The CLI reads a secret from standard input and sends it as `--secret <kind>=<value>`; it refuses one typed inline.
    private func alertsSet(_ command: String, _ options: CLIOptions) -> CLIResult {
        guard options.positionals.count == 2, let target = options.positionals.first,
              let on = ["on": true, "off": false][options.positionals[1]] else {
            return CLIReply.refused(command, reason: "invalidOptions")
        }
        if target == "away-only" {
            guard options.flags["server"] == nil, options.flags["secret"] == nil, options.flags["find-chat"] == nil else {
                return CLIReply.refused(command, reason: "invalidOptions")
            }
            changePhoneAlerts(.onlyWhileAway(on))
            return CLIReply.done(command, changed: true, alertsObject())
        }
        guard let channel = PhoneChannel(rawValue: target) else { return CLIReply.refused(command, reason: "invalidOptions") }
        var changes: [PhoneAlertsChange] = []
        if let server = options.flags["server"] {
            guard channel == .ntfy else { return CLIReply.refused(command, reason: "invalidOptions") }
            changes.append(.ntfyServer(server))
        }
        if let raw = options.flags["secret"] {
            let parts = raw.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let kinds: [String: PhoneSecret] = channel == .ntfy ? ["topic": .ntfyTopic, "token": .ntfyToken]
                : ["token": .telegramToken, "chat-id": .telegramChat]
            guard parts.count == 2, let secret = kinds[parts[0]], !parts[1].isEmpty else {
                return CLIReply.refused(command, reason: "invalidSecret")
            }
            changes.append(.secret(secret, parts[1]))
        }
        if options.flags["find-chat"] != nil {
            guard channel == .telegram else { return CLIReply.refused(command, reason: "invalidOptions") }
            changes.append(.findTelegramChat)
        }
        // A chat lookup finishes later, so `on` waits for `alerts status` to show the chat.
        if !(on && changes.contains(.findTelegramChat)) { changes.append(.enable(channel, on)) }
        for change in changes {
            if let refusal = changePhoneAlerts(change) { return CLIReply.refused(command, reason: refusal) }
        }
        return CLIReply.done(command, changed: true, alertsObject())
    }

    /// The state without secrets: whether each is set, never its value.
    func alertsObject() -> [String: Any] {
        let status = phoneAlerts.status(showTopic: false)
        return [
            "ntfy": ["enabled": status.settings.ntfyEnabled, "server": status.settings.ntfyServer,
                     "topicSet": status.ntfyTopicSet, "tokenSet": status.ntfyTokenSet] as [String: Any],
            "telegram": ["enabled": status.settings.telegramEnabled, "tokenSet": status.telegramTokenSet,
                         "chatSet": status.telegramChatSet] as [String: Any],
            "onlyWhileAway": status.settings.onlyWhileAway,
            "lastResult": status.lastResult as Any? ?? NSNull(),
        ]
    }
}

extension AppCoordinator {
    /// What Settings shows: the topic (to subscribe in the ntfy app), never a token. A refused change shows as the result.
    /// The topic is read only while Settings › Notifications is open: reading a secret can bring up the keychain's
    /// password prompt (a new build is a new app to the keychain), which must not appear at every launch.
    func phoneAlertsState() -> PhoneAlertsStatus {
        phoneAlertsState(showsTopic: utilityUI?.settingsVisible == true
            && SettingsSection(rawValue: preferences.string(forKey: "CamLidSettingsSection") ?? "") == .notifications)
    }

    func phoneAlertsState(showsTopic: Bool) -> PhoneAlertsStatus {
        var status = phoneAlerts.status(showTopic: showsTopic)
        if let notice = phoneAlertsNotice { status.lastResult = "settings:" + notice; phoneAlertsNotice = nil }
        return status
    }
}
