import AppKit
import SwiftUI

/// Spec 036 FR-008: phone alerts, under the notification categories they follow. Tokens are write-only here: the field
/// says "Saved" once one is stored, and the value never comes back from the main process.
struct SettingsPhoneAlertsSection: View {
    @ObservedObject var editor: SettingsEditor
    @State private var server = ""
    @State private var ntfyToken = ""
    @State private var telegramToken = ""
    @State private var chat = ""

    private var status: PhoneAlertsStatus { editor.phoneAlerts }
    private var telegramReady: Bool { status.telegramTokenSet && status.telegramChatSet }

    var body: some View {
        Section {
            Toggle(tr("Send alerts with ntfy"), isOn: Binding(get: { status.settings.ntfyEnabled },
                                                               set: { editor.changePhoneAlerts(.enable(.ntfy, $0)) }))
                .help(tr("Send CamLid's notifications to the ntfy app on your phone. Turning it on makes a private topic."))
                .accessibilityIdentifier("camlid.settings.alerts.ntfy")
            if status.settings.ntfyEnabled || status.ntfyTopicSet {
                LabeledContent(tr("Topic")) {
                    HStack {
                        Text(status.ntfyTopic ?? tr("Not set")).font(.body.monospaced()).textSelection(.enabled).lineLimit(1)
                            .truncationMode(.middle)
                        Button(tr("Copy")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(status.ntfyTopic ?? "", forType: .string)
                        }
                        .disabled(status.ntfyTopic == nil)
                        .help(tr("Copy the topic, then subscribe to it in the ntfy app. Anyone with the topic can read the alerts."))
                        Button(tr("New Topic")) { editor.changePhoneAlerts(.newTopic) }
                            .help(tr("Replace the topic. Subscribe to the new one on your phone."))
                    }
                }
                LabeledContent(tr("Server")) {
                    TextField(tr("Server"), text: $server, prompt: Text(status.settings.ntfyServer))
                        .labelsHidden()
                        .onSubmit { if !server.isEmpty { editor.changePhoneAlerts(.ntfyServer(server)); server = "" } }
                        .help(tr("An HTTPS ntfy server. Press Return to save."))
                        .accessibilityLabel(tr("ntfy server"))
                }
                secretRow(tr("Access token"), text: $ntfyToken, saved: status.ntfyTokenSet, secret: .ntfyToken,
                          prompt: tr("Optional, for a protected server"), identifier: "ntfyToken")
                Button(tr("Send Test Alert")) { editor.changePhoneAlerts(.test(.ntfy)) }
                    .disabled(!status.ntfyTopicSet)
                    .accessibilityIdentifier("camlid.settings.alerts.ntfy.test")
            }

            Toggle(tr("Send alerts with a Telegram bot"), isOn: Binding(get: { status.settings.telegramEnabled },
                                                                         set: { editor.changePhoneAlerts(.enable(.telegram, $0)) }))
                .disabled(!telegramReady && !status.settings.telegramEnabled)
                .help(telegramReady ? tr("Send CamLid's notifications to your Telegram chat with your bot.")
                      : tr("Save the bot token and find the chat ID first."))
                .accessibilityIdentifier("camlid.settings.alerts.telegram")
            secretRow(tr("Bot token"), text: $telegramToken, saved: status.telegramTokenSet, secret: .telegramToken,
                      prompt: tr("From @BotFather"), identifier: "telegramToken")
            LabeledContent(tr("Chat ID")) {
                HStack {
                    TextField(tr("Chat ID"), text: $chat, prompt: Text(status.telegramChatSet ? tr("Saved") : tr("Write to your bot, then Find")))
                        .labelsHidden()
                        .onSubmit { saveChat() }
                        .accessibilityLabel(tr("Telegram chat ID"))
                    Button(tr("Find")) { editor.changePhoneAlerts(.findTelegramChat) }
                        .disabled(!status.telegramTokenSet)
                        .help(tr("Ask Telegram once for the chat of the newest message to your bot."))
                        .accessibilityLabel(tr("Find chat ID"))
                }
            }
            Button(tr("Send Test Alert")) { editor.changePhoneAlerts(.test(.telegram)) }
                .disabled(!telegramReady)
                .accessibilityLabel(tr("Send Telegram test alert"))
                .accessibilityIdentifier("camlid.settings.alerts.telegram.test")

            Toggle(tr("Only while the lid is closed or the screen is locked"),
                   isOn: Binding(get: { status.settings.onlyWhileAway }, set: { editor.changePhoneAlerts(.onlyWhileAway($0)) }))
                .help(tr("While you are at the Mac, alerts show only on the Mac."))
                .accessibilityIdentifier("camlid.settings.alerts.awayOnly")
            if let result = status.lastResult {
                Text(Self.resultText(result)).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("camlid.settings.alerts.result")
            }
        } header: {
            Text(tr("Phone alerts"))
        } footer: {
            Text(tr("Off by default. CamLid sends the notification text and the battery percent over HTTPS to the service you choose, for the categories above, at most 20 an hour. The topic and tokens stay in the Keychain."))
        }
    }

    private func secretRow(_ title: String, text: Binding<String>, saved: Bool, secret: PhoneSecret, prompt: String,
                           identifier: String) -> some View {
        LabeledContent(title) {
            HStack {
                SecureField(title, text: text, prompt: Text(saved ? tr("Saved") : prompt))
                    .labelsHidden()
                    .onSubmit { save(secret, text) }
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("camlid.settings.alerts." + identifier)
                Button(tr("Save")) { save(secret, text) }.disabled(text.wrappedValue.isEmpty)
                if saved {
                    Button(tr("Remove")) { editor.changePhoneAlerts(.secret(secret, nil)) }
                        .accessibilityLabel(tr("Remove ") + title)
                }
            }
        }
    }

    private func save(_ secret: PhoneSecret, _ text: Binding<String>) {
        guard !text.wrappedValue.isEmpty else { return }
        editor.changePhoneAlerts(.secret(secret, text.wrappedValue))
        text.wrappedValue = ""
    }

    private func saveChat() {
        guard !chat.isEmpty else { return }
        editor.changePhoneAlerts(.secret(.telegramChat, chat))
        chat = ""
    }

    /// `lastResult` in words. Codes come from `PhoneAlerts` and `changePhoneAlerts`; an unknown one is shown as it is.
    static func resultText(_ result: String) -> String {
        let parts = result.split(separator: ":", maxSplits: 1).map(String.init)
        let code = parts.count == 2 ? parts[1] : result
        let channel = parts.first == "telegram" ? "Telegram" : parts.first == "ntfy" ? "ntfy" : ""
        let text: String
        switch code {
        case "sent": text = tr("Last alert delivered.")
        case "chatFound": text = tr("Chat ID found and saved.")
        case "noChat": text = tr("No message found. Write to your bot in Telegram, then click Find again.")
        case "networkError": text = tr("Could not reach the service. Check the network.")
        case "invalidSecret": text = tr("That value is not valid. Check it and save again.")
        case "invalidServer": text = tr("Use an HTTPS server address with no path.")
        case "alertsNotConfigured": text = tr("Save the bot token and find the chat ID first.")
        case "keychainUnavailable": text = tr("The Keychain refused the change. Unlock the login keychain, then retry.")
        case "rateLimited": text = tr("At most 20 alerts an hour. Try again later.")
        case let other where other.hasPrefix("httpStatus:"):
            text = trf("The service refused the alert (HTTP %@).", String(other.dropFirst("httpStatus:".count)))
        default: text = code
        }
        return channel.isEmpty ? text : channel + ": " + text
    }
}
