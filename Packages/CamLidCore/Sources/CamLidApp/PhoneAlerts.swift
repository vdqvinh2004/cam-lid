import CamLidCore
import CoreGraphics
import Foundation
import Security

// Spec 036 D3–D8 and ADR 0007: opt-in phone alerts through ntfy or a Telegram bot. One way only: nothing comes back
// from the phone. The text is the notification's (`AlertText`) plus the battery percent; no Mac name, user name or
// serial. Secrets (the ntfy topic and token, the Telegram token and chat) live only in the Keychain.

enum PhoneChannel: String, Codable, CaseIterable, Sendable { case ntfy, telegram }

enum PhoneSecret: String, Codable, CaseIterable, Sendable {
    case ntfyTopic = "ntfy.topic", ntfyToken = "ntfy.token", telegramToken = "telegram.token", telegramChat = "telegram.chat"

    /// Checked before a secret is stored: the token and topic go into a URL path or a header, so nothing else may pass.
    func isValid(_ value: String) -> Bool {
        let pattern = switch self {
        case .ntfyTopic: "^[A-Za-z0-9_-]{1,64}$"
        case .ntfyToken: "^[A-Za-z0-9_-]{1,128}$"
        case .telegramToken: "^[0-9]{5,16}:[A-Za-z0-9_-]{30,64}$"
        case .telegramChat: "^(-?[0-9]{1,20}|@[A-Za-z0-9_]{5,32})$"
        }
        return value.range(of: pattern, options: .regularExpression) != nil
    }
}

/// The settings that are not secret, kept in preferences.
struct PhoneAlertSettings: Codable, Equatable, Sendable {
    var ntfyEnabled = false
    var ntfyServer = PhoneAlerts.defaultNtfyServer
    var telegramEnabled = false
    /// D7: on by default, so a user at the Mac is not buzzed twice.
    var onlyWhileAway = true
}

/// What Settings and `camlid alerts status` show. The topic is shown in Settings only, where the user copies it into the
/// ntfy app; `camlid alerts status` reports only whether it is set.
struct PhoneAlertsStatus: Codable, Equatable, Sendable {
    var settings = PhoneAlertSettings()
    var ntfyTopic: String?
    var ntfyTopicSet = false
    var ntfyTokenSet = false
    var telegramTokenSet = false
    var telegramChatSet = false
    /// The last send, test or chat lookup: `<channel>:<code>`, for example `ntfy:sent` or `telegram:httpStatus:401`.
    var lastResult: String?
}

/// A change from Settings or the CLI. Every one goes through `PhoneAlerts.apply`.
enum PhoneAlertsChange: Codable, Sendable, Equatable {
    case enable(PhoneChannel, Bool)
    case ntfyServer(String)
    /// nil removes the secret.
    case secret(PhoneSecret, String?)
    case newTopic
    case onlyWhileAway(Bool)
    case test(PhoneChannel)
    case findTelegramChat
    case clear(PhoneChannel)
}

// MARK: - Keychain

protocol SecretStore: AnyObject, Sendable {
    func read(_ secret: PhoneSecret) -> String?
    func exists(_ secret: PhoneSecret) -> Bool
    @discardableResult func write(_ secret: PhoneSecret, _ value: String?) -> Bool
}

/// Generic passwords in the login keychain, one service per CamLid copy (a QA copy has its own).
final class KeychainSecretStore: SecretStore, @unchecked Sendable {
    let service: String
    private let lock = NSLock()
    private var cache: [PhoneSecret: String] = [:]

    init(service: String) { self.service = service }

    private func query(_ secret: PhoneSecret) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: secret.rawValue]
    }

    /// Cached after the first read, so the keychain is asked once per launch.
    func read(_ secret: PhoneSecret) -> String? {
        lock.lock(); if let value = cache[secret] { lock.unlock(); return value }; lock.unlock()
        var query = query(secret)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        lock.lock(); cache[secret] = value; lock.unlock()
        return value
    }

    /// Asks only for attributes, which never shows a keychain prompt.
    func exists(_ secret: PhoneSecret) -> Bool {
        lock.lock(); if cache[secret] != nil { lock.unlock(); return true }; lock.unlock()
        var query = query(secret)
        query[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
    }

    func write(_ secret: PhoneSecret, _ value: String?) -> Bool {
        lock.lock(); cache[secret] = nil; lock.unlock()
        let status: OSStatus
        if let value {
            let data = Data(value.utf8)
            let update = SecItemUpdate(query(secret) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if update == errSecItemNotFound {
                var add = query(secret)
                add[kSecValueData as String] = data
                add[kSecAttrLabel as String] = "CamLid phone alerts (\(secret.rawValue))"
                status = SecItemAdd(add as CFDictionary, nil)
            } else {
                status = update
            }
        } else {
            let delete = SecItemDelete(query(secret) as CFDictionary)
            status = delete == errSecItemNotFound ? errSecSuccess : delete
        }
        if status == errSecSuccess, let value { lock.lock(); cache[secret] = value; lock.unlock() }
        return status == errSecSuccess
    }
}

final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [PhoneSecret: String] = [:]
    func read(_ secret: PhoneSecret) -> String? { lock.lock(); defer { lock.unlock() }; return values[secret] }
    func exists(_ secret: PhoneSecret) -> Bool { read(secret) != nil }
    func write(_ secret: PhoneSecret, _ value: String?) -> Bool { lock.lock(); values[secret] = value; lock.unlock(); return true }
}

// MARK: - Requests

protocol PhoneTransport: Sendable {
    /// The body and HTTP status. Throws for a network failure.
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

struct URLSessionPhoneTransport: PhoneTransport {
    /// No cookies, cache or credentials store, and a fixed user agent.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.httpAdditionalHeaders = ["User-Agent": "CamLid"]
        return URLSession(configuration: configuration)
    }()

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await Self.session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

/// Why a send did not happen. The code is what Activity and `lastResult` show; it never holds a secret.
struct PhoneFailure: Error, Equatable { let code: String }

enum PhoneRequests {
    /// HTTPS only, a host, no user, query or fragment, and no path: a self-hosted ntfy is addressed by its root.
    static func ntfyServer(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.utf8.count <= 200, let parts = URLComponents(string: trimmed), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil, parts.query == nil,
              parts.fragment == nil, parts.path.isEmpty || parts.path == "/" else { return nil }
        var root = parts
        root.path = ""
        return root.url
    }

    static func text(_ message: AlertText.Message, battery: Int?) -> String {
        battery.map { message.body + "\n" + trf("Battery %lld%%", $0) } ?? message.body
    }

    /// ntfy's JSON publish (POST to the server root), so a title in any language needs no header encoding.
    static func ntfy(server: String, topic: String, token: String?, message: AlertText.Message, battery: Int?) throws(PhoneFailure) -> URLRequest {
        guard let root = ntfyServer(server) else { throw PhoneFailure(code: "invalidServer") }
        guard PhoneSecret.ntfyTopic.isValid(topic) else { throw PhoneFailure(code: "invalidTopic") }
        var request = URLRequest(url: root)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token {
            guard PhoneSecret.ntfyToken.isValid(token) else { throw PhoneFailure(code: "invalidToken") }
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "topic": topic, "title": message.title, "message": text(message, battery: battery),
        ], options: [.sortedKeys])
        return request
    }

    static func telegram(token: String, chat: String, message: AlertText.Message, battery: Int?) throws(PhoneFailure) -> URLRequest {
        var request = try telegramURL(token: token, method: "sendMessage")
        guard PhoneSecret.telegramChat.isValid(chat) else { throw PhoneFailure(code: "invalidChat") }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let chatID: Any = Int64(chat) ?? chat
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "chat_id": chatID, "text": message.title + "\n" + text(message, battery: battery), "disable_web_page_preview": true,
        ], options: [.sortedKeys])
        return request
    }

    static func telegramURL(token: String, method: String) throws(PhoneFailure) -> URLRequest {
        guard PhoneSecret.telegramToken.isValid(token), let url = URL(string: "https://api.telegram.org/bot\(token)/\(method)") else {
            throw PhoneFailure(code: "invalidToken")
        }
        return URLRequest(url: url)
    }

    /// The chat of the newest message the bot received, from `getUpdates`.
    static func latestChat(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let updates = object["result"] as? [[String: Any]] else { return nil }
        for update in updates.reversed() {
            for key in ["message", "edited_message", "channel_post", "my_chat_member"] {
                if let chat = (update[key] as? [String: Any])?["chat"] as? [String: Any], let id = chat["id"] as? NSNumber {
                    return id.stringValue
                }
            }
        }
        return nil
    }
}

// MARK: - Alerts

@MainActor final class PhoneAlerts {
    nonisolated static let defaultNtfyServer = "https://ntfy.sh"
    static let settingsKey = "CamLidPhoneAlerts"
    static let hourlyLimit = 20
    static let retrySeconds = 30.0

    let secrets: SecretStore
    private let preferences: any PreferenceStore
    private let transport: PhoneTransport
    private let wait: @Sendable (Double) async -> Void
    private let clock: () -> Double
    /// The lid is closed or the screen is locked.
    var isAway: () -> Bool = { false }
    /// A send that failed twice, or was refused by the hourly limit: channel and reason code, for Activity.
    var onDropped: ((PhoneChannel, String) -> Void)?
    var onChanged: (() -> Void)?
    private var sent: [Double] = []
    private(set) var lastResult: String?
    private var pending: [Task<Void, Never>] = []

    init(preferences: any PreferenceStore, secrets: SecretStore, transport: PhoneTransport = URLSessionPhoneTransport(),
         wait: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
         clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.preferences = preferences; self.secrets = secrets; self.transport = transport; self.wait = wait; self.clock = clock
    }

    var settings: PhoneAlertSettings {
        get { preferences.data(forKey: Self.settingsKey).flatMap { try? JSONDecoder().decode(PhoneAlertSettings.self, from: $0) } ?? .init() }
        set { preferences.set(try? JSONEncoder().encode(newValue), forKey: Self.settingsKey); onChanged?() }
    }

    /// The topic is read only while ntfy is on: a read can bring up the keychain prompt, and an off channel needs no topic.
    func status(showTopic: Bool) -> PhoneAlertsStatus {
        let current = settings
        return PhoneAlertsStatus(settings: current, ntfyTopic: showTopic && current.ntfyEnabled ? secrets.read(.ntfyTopic) : nil,
                          ntfyTopicSet: secrets.exists(.ntfyTopic), ntfyTokenSet: secrets.exists(.ntfyToken),
                          telegramTokenSet: secrets.exists(.telegramToken), telegramChatSet: secrets.exists(.telegramChat),
                          lastResult: lastResult)
    }

    func isConfigured(_ channel: PhoneChannel) -> Bool {
        switch channel {
        case .ntfy: secrets.exists(.ntfyTopic)
        case .telegram: secrets.exists(.telegramToken) && secrets.exists(.telegramChat)
        }
    }

    var enabledChannels: [PhoneChannel] {
        let current = settings
        return PhoneChannel.allCases.filter { $0 == .ntfy ? current.ntfyEnabled : current.telegramEnabled }
    }

    /// A random topic: 32 lowercase letters and digits after `camlid-`. A topic is as good as a password on ntfy.sh.
    static func newTopic() -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        var generator = SystemRandomNumberGenerator()
        return "camlid-" + String((0..<32).map { _ in alphabet[Int(generator.next(upperBound: UInt(alphabet.count)))] })
    }

    /// Applies one change. Returns a refusal reason, or nil when it was applied (or started, for a test or a lookup).
    @discardableResult
    func apply(_ change: PhoneAlertsChange) -> String? {
        switch change {
        case .enable(.ntfy, let on):
            if on, !secrets.exists(.ntfyTopic), !secrets.write(.ntfyTopic, Self.newTopic()) { return "keychainUnavailable" }
            settings.ntfyEnabled = on
        case .enable(.telegram, let on):
            if on, !isConfigured(.telegram) { return "alertsNotConfigured" }
            settings.telegramEnabled = on
        case .ntfyServer(let text):
            guard let root = PhoneRequests.ntfyServer(text) else { return "invalidServer" }
            settings.ntfyServer = root.absoluteString
        case .secret(let secret, let value):
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            let stored = trimmed?.isEmpty == true ? nil : trimmed
            if let stored, !secret.isValid(stored) { return "invalidSecret" }
            guard secrets.write(secret, stored) else { return "keychainUnavailable" }
            if stored == nil {
                var current = settings
                if secret == .ntfyTopic { current.ntfyEnabled = false }
                if secret == .telegramToken || secret == .telegramChat { current.telegramEnabled = false }
                settings = current
            } else {
                onChanged?()
            }
        case .newTopic:
            guard secrets.write(.ntfyTopic, Self.newTopic()) else { return "keychainUnavailable" }
            onChanged?()
        case .onlyWhileAway(let on):
            settings.onlyWhileAway = on
        case .test(let channel):
            guard isConfigured(channel) else { return "alertsNotConfigured" }
            guard admitRate() else { return "rateLimited" }
            let message = AlertText.Message(title: tr("CamLid: test alert"), body: tr("Phone alerts from CamLid work."))
            track { await self.deliver(channel, message, battery: nil, retry: false) }
        case .findTelegramChat:
            guard secrets.exists(.telegramToken) else { return "alertsNotConfigured" }
            track { await self.findTelegramChat() }
        case .clear(let channel):
            let names: [PhoneSecret] = channel == .ntfy ? [.ntfyTopic, .ntfyToken] : [.telegramToken, .telegramChat]
            for name in names where !secrets.write(name, nil) { return "keychainUnavailable" }
            var current = settings
            if channel == .ntfy { current.ntfyEnabled = false; current.ntfyServer = Self.defaultNtfyServer } else { current.telegramEnabled = false }
            settings = current
        }
        return nil
    }

    /// A notification CamLid admitted (D7: the same categories as on the Mac). Sent to each enabled channel unless the
    /// user is at the Mac and asked for alerts only while away, or the hourly limit is reached.
    func forward(_ message: AlertText.Message, battery: Int?) {
        let channels = enabledChannels
        guard !channels.isEmpty, !settings.onlyWhileAway || isAway() else { return }
        guard admitRate() else {
            for channel in channels { onDropped?(channel, "rateLimited") }
            return
        }
        for channel in channels { track { await self.deliver(channel, message, battery: battery, retry: true) } }
    }

    /// At most `hourlyLimit` alerts an hour, tests included. One alert to both channels counts once.
    private func admitRate() -> Bool {
        let now = clock()
        sent.removeAll { now - $0 >= 3_600 || now < $0 }
        guard sent.count < Self.hourlyLimit else { return false }
        sent.append(now)
        return true
    }

    private func track(_ work: @escaping @MainActor () async -> Void) {
        pending.append(Task { await work() })
    }

    /// Waits for every send started so far (tests and quit).
    func settle() async {
        while !pending.isEmpty {
            let running = pending
            pending.removeAll()
            for task in running { await task.value }
        }
    }

    private func deliver(_ channel: PhoneChannel, _ message: AlertText.Message, battery: Int?, retry: Bool) async {
        var failure = await attempt(channel, message, battery: battery)
        if let code = failure, retry, !Self.permanent(code) {
            await wait(Self.retrySeconds)
            failure = await attempt(channel, message, battery: battery)
        }
        lastResult = channel.rawValue + ":" + (failure ?? "sent")
        if let failure, retry { onDropped?(channel, failure) }
        onChanged?()
    }

    /// Failures a retry cannot fix.
    private static func permanent(_ code: String) -> Bool {
        ["notConfigured", "invalidServer", "invalidTopic", "invalidToken", "invalidChat"].contains(code)
    }

    /// One request. Secrets are read off the main thread, since a keychain read can wait for the user.
    private func attempt(_ channel: PhoneChannel, _ message: AlertText.Message, battery: Int?) async -> String? {
        let secrets = secrets
        let server = settings.ntfyServer
        let built: Result<URLRequest, PhoneFailure> = await Task.detached {
            switch channel {
            case .ntfy:
                guard let topic = secrets.read(.ntfyTopic) else { return .failure(PhoneFailure(code: "notConfigured")) }
                let token = secrets.exists(.ntfyToken) ? secrets.read(.ntfyToken) : nil
                do { return .success(try PhoneRequests.ntfy(server: server, topic: topic, token: token, message: message, battery: battery)) }
                catch { return .failure(error as? PhoneFailure ?? PhoneFailure(code: "invalidRequest")) }
            case .telegram:
                guard let token = secrets.read(.telegramToken), let chat = secrets.read(.telegramChat) else {
                    return .failure(PhoneFailure(code: "notConfigured"))
                }
                do { return .success(try PhoneRequests.telegram(token: token, chat: chat, message: message, battery: battery)) }
                catch { return .failure(error as? PhoneFailure ?? PhoneFailure(code: "invalidRequest")) }
            }
        }.value
        switch built {
        case .failure(let failure): return failure.code
        case .success(let request): return await send(request)
        }
    }

    /// nil when the server accepted it. Errors are reduced to a code: a URL error's text would carry the bot token.
    private func send(_ request: URLRequest) async -> String? {
        do {
            let (_, status) = try await transport.send(request)
            return (200..<300).contains(status) ? nil : "httpStatus:\(status)"
        } catch {
            return "networkError"
        }
    }

    /// D6: one `getUpdates` call after the user has written to the bot; the newest chat becomes the chat ID.
    private func findTelegramChat() async {
        let secrets = secrets
        let request = await Task.detached { () -> URLRequest? in
            secrets.read(.telegramToken).flatMap { token in try? PhoneRequests.telegramURL(token: token, method: "getUpdates") }
        }.value
        var result = "invalidToken"
        if let request {
            do {
                let (data, status) = try await transport.send(request)
                if !(200..<300).contains(status) { result = "httpStatus:\(status)" }
                else if let chat = PhoneRequests.latestChat(data), PhoneSecret.telegramChat.isValid(chat) {
                    result = secrets.write(.telegramChat, chat) ? "chatFound" : "keychainUnavailable"
                } else { result = "noChat" }
            } catch { result = "networkError" }
        }
        lastResult = "telegram:" + result
        onChanged?()
    }

    /// The screen is locked (the login window shows over the session).
    nonisolated static func screenLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool == true
    }
}
