import Foundation
import Testing
import CamLidCLI
import CamLidCore
@testable import CamLidApp

/// Spec 036 SC-001 and SC-002: warnings, notification text, and phone alerts against a fake network.
@Suite("Warnings and phone alerts", .serialized)
struct PhoneAlertsTests {
    private func health(battery: Double? = 80, power: PowerSource = .ac, celsius: Double? = nil) throws -> HealthSnapshot {
        let temperature = celsius.map {
            TemperatureObservation(valueCelsius: $0, sensorID: "gasGauge", displayName: "Battery", source: "test",
                                   sampledAtMonotonic: 1, availability: "available", reasonCode: nil)
        } ?? .unsupported
        return try HealthSnapshot(batteryPercent: battery, powerSource: power, thermalPressure: .nominal, lidState: .open,
                                  batteryTemperature: temperature)
    }

    // MARK: - D1 warnings

    @Test func eachWarningIsGivenOncePerSession() throws {
        var warnings = SessionWarnings()
        func check(_ id: String = "a", timer: Int? = nil, left: Double? = nil, health snapshot: HealthSnapshot) -> [SessionWarning] {
            warnings.check(sessionID: id, timerMinutes: timer, secondsLeft: left, health: snapshot, floorPercent: 20)
        }
        #expect(check(health: try health(battery: 25, power: .ac)).isEmpty)              // on power: no battery warning
        #expect(check(health: try health(battery: 26, power: .battery)).isEmpty)         // 6 points above the floor
        #expect(check(health: try health(battery: 25, power: .battery)) == [.batteryFloor])
        #expect(check(health: try health(battery: 22, power: .battery)).isEmpty)         // once
        #expect(check(timer: 20, left: 300, health: try health()).isEmpty)               // a 20-minute timer gets no end warning
        #expect(check(timer: 45, left: 601, health: try health()).isEmpty)
        #expect(check(timer: 45, left: 600, health: try health()) == [.timedEnd])
        #expect(check(timer: 45, left: 60, health: try health()).isEmpty)
        #expect(check(health: try health(celsius: 41.9)).isEmpty)
        #expect(check(health: try health(celsius: 42)) == [.batteryHeat])
        #expect(check(health: try health(celsius: 44)).isEmpty)
        // A new session can be warned again.
        #expect(check("b", health: try health(battery: 25, power: .battery, celsius: 43)) == [.batteryFloor, .batteryHeat])
    }

    // MARK: - D2 text

    @Test func bodiesNameAgentsAndNothingElse() throws {
        let finished = AlertText.sessionFinished(agents: ["Claude Code", "Codex", "/Users/me/secret-project", "my-repo"])
        #expect(finished.body.contains("Claude Code") && finished.body.contains("Codex"))
        #expect(!finished.body.contains("/") && !finished.body.contains("secret") && !finished.body.contains("my-repo"))
        #expect(AlertText.taskFailed(provider: "codex").body.hasPrefix("Codex reported a failure"))
        // A provider the catalog does not know never reaches the text.
        let unknown = AlertText.taskFinished(provider: "/Users/me/project:abc")
        #expect(unknown.body == "An agent finished its task.")
        let messages = [
            finished, unknown, AlertText.safetyStop(reason: "batteryHot"), AlertText.recovery(reason: "restorationFailed"),
            AlertText.warning(.batteryFloor, health: try health(battery: 24, power: .battery), floorPercent: 20, minutesLeft: nil),
            AlertText.warning(.timedEnd, health: try health(), floorPercent: 20, minutesLeft: 10),
            AlertText.warning(.batteryHeat, health: try health(celsius: 42.4), floorPercent: 20, minutesLeft: nil),
        ]
        for message in messages {
            let text = message.title + message.body
            #expect(!text.contains("/Users") && text.range(of: "[0-9A-F]{8}-[0-9A-F]{4}", options: .regularExpression) == nil)
        }
        #expect(messages[2].body == "Protection stopped: Battery too hot with the lid closed. The Mac sleeps as usual.")
        #expect(messages[4].body.hasPrefix("Battery at 24%. The session stops at 20%"))
        #expect(messages[5].body == "The Timed session ends in 10 minutes.")
        #expect(messages[6].body.hasPrefix("The battery is at 42 °C"))
    }

    @Test @MainActor func aNotificationThatPassesItsCategoryGoesToThePhone() {
        let local = OutcomeNotifications(supported: false)
        var forwarded: [AlertText.Message] = []
        local.onAdmitted = { _, message in forwarded.append(message) }
        let message = AlertText.safetyStop(reason: "batteryHot")
        local.emit(category: .safety, session: "s", event: "e", reason: "batteryHot", now: 1, message: message)
        #expect(forwarded.isEmpty)                                  // the category is off
        local.configure(categories: [.safety, .warning])
        local.emit(category: .safety, session: "s", event: "e", reason: "batteryHot", now: 1, message: message)
        local.emit(category: .safety, session: "s", event: "e2", reason: "batteryHot", now: 2, message: message)   // same reason: budget
        #expect(forwarded == [message])
    }

    // MARK: - D5, D6 requests

    @Test func requestsCarryOnlyTheMessageOverHTTPS() throws {
        let message = AlertText.Message(title: "CamLid: Safety stops", body: "Protection stopped.")
        let ntfy = try PhoneRequests.ntfy(server: "https://ntfy.example.org/", topic: "camlid-abc", token: nil, message: message, battery: 54)
        #expect(ntfy.url?.absoluteString == "https://ntfy.example.org" && ntfy.httpMethod == "POST")
        #expect(ntfy.value(forHTTPHeaderField: "Authorization") == nil)
        let body = try #require(JSONSerialization.jsonObject(with: ntfy.httpBody ?? Data()) as? [String: String])
        #expect(body == ["topic": "camlid-abc", "title": "CamLid: Safety stops", "message": "Protection stopped.\nBattery 54%"])
        let protected = try PhoneRequests.ntfy(server: "https://ntfy.sh", topic: "t", token: "tk_abc", message: message, battery: nil)
        #expect(protected.value(forHTTPHeaderField: "Authorization") == "Bearer tk_abc")

        for bad in ["http://ntfy.sh", "ntfy.sh", "https://user@ntfy.sh", "https://ntfy.sh/topic", "https://ntfy.sh?x=1", "https://"] {
            #expect(PhoneRequests.ntfyServer(bad) == nil, "\(bad)")
        }
        #expect(throws: PhoneFailure(code: "invalidTopic")) {
            try PhoneRequests.ntfy(server: "https://ntfy.sh", topic: "a/b", token: nil, message: message, battery: nil)
        }
        #expect(throws: PhoneFailure(code: "invalidToken")) {
            try PhoneRequests.ntfy(server: "https://ntfy.sh", topic: "t", token: "a\r\nX-Evil: 1", message: message, battery: nil)
        }

        let token = "123456789:" + String(repeating: "A", count: 35)
        let telegram = try PhoneRequests.telegram(token: token, chat: "-100123", message: message, battery: nil)
        #expect(telegram.url?.absoluteString == "https://api.telegram.org/bot\(token)/sendMessage")
        let sent = try #require(JSONSerialization.jsonObject(with: telegram.httpBody ?? Data()) as? [String: Any])
        #expect(sent["chat_id"] as? Int == -100123 && sent["text"] as? String == "CamLid: Safety stops\nProtection stopped.")
        #expect(Set(sent.keys) == ["chat_id", "text", "disable_web_page_preview"])
        #expect(throws: PhoneFailure(code: "invalidToken")) {
            try PhoneRequests.telegram(token: "1/../../x", chat: "1", message: message, battery: nil)
        }
        #expect(throws: PhoneFailure(code: "invalidChat")) {
            try PhoneRequests.telegram(token: token, chat: "1; drop", message: message, battery: nil)
        }
        let updates = #"{"ok":true,"result":[{"update_id":1,"message":{"chat":{"id":11}}},{"update_id":2,"message":{"chat":{"id":-42}}}]}"#
        #expect(PhoneRequests.latestChat(Data(updates.utf8)) == "-42")
        #expect(PhoneRequests.latestChat(Data(#"{"ok":true,"result":[]}"#.utf8)) == nil)
    }

    // MARK: - D7 rules

    @Test @MainActor func alertsAreOffByDefaultAndOnlyWhileAway() async {
        let transport = FakeTransport()
        let alerts = makeAlerts(transport)
        let message = AlertText.Message(title: "t", body: "b")
        alerts.forward(message, battery: 50)
        await alerts.settle()
        #expect(transport.requests.isEmpty)                 // nothing is on

        #expect(alerts.apply(.enable(.telegram, true)) == "alertsNotConfigured")
        #expect(alerts.apply(.enable(.ntfy, true)) == nil)
        let topic = alerts.secrets.read(.ntfyTopic)
        #expect(topic.map { $0.hasPrefix("camlid-") && $0.count == 39 && PhoneSecret.ntfyTopic.isValid($0) } == true)
        alerts.forward(message, battery: 50)
        await alerts.settle()
        #expect(transport.requests.isEmpty)                 // at the Mac, and away-only is on by default

        var away = true
        alerts.isAway = { away }
        alerts.forward(message, battery: 50)
        await alerts.settle()
        #expect(transport.requests.count == 1 && alerts.lastResult == "ntfy:sent")
        away = false
        alerts.apply(.onlyWhileAway(false))
        alerts.forward(message, battery: 50)
        await alerts.settle()
        #expect(transport.requests.count == 2)
    }

    @Test @MainActor func twentyAnHourThenDroppedWithAReason() async {
        let transport = FakeTransport()
        var now = 0.0
        let alerts = makeAlerts(transport, clock: { now })
        var dropped: [String] = []
        alerts.onDropped = { channel, code in dropped.append(channel.rawValue + ":" + code) }
        configureBoth(alerts)
        for _ in 0..<21 { alerts.forward(AlertText.Message(title: "t", body: "b"), battery: nil) }
        await alerts.settle()
        #expect(transport.requests.count == 40)             // 20 alerts, each to both channels
        #expect(dropped == ["ntfy:rateLimited", "telegram:rateLimited"])
        #expect(alerts.apply(.test(.ntfy)) == "rateLimited")
        now = 3_600
        #expect(alerts.apply(.test(.ntfy)) == nil)
        await alerts.settle()
    }

    @Test @MainActor func oneRetryAfterThirtySecondsThenDrop() async {
        let transport = FakeTransport()
        let waits = WaitLog()
        let alerts = makeAlerts(transport, wait: { await waits.add($0) })
        var dropped: [String] = []
        alerts.onDropped = { channel, code in dropped.append(channel.rawValue + ":" + code) }
        alerts.apply(.onlyWhileAway(false))
        alerts.apply(.enable(.ntfy, true))

        transport.script = [.failure, .status(200)]
        alerts.forward(AlertText.Message(title: "t", body: "b"), battery: nil)
        await alerts.settle()
        #expect(transport.requests.count == 2 && dropped.isEmpty && alerts.lastResult == "ntfy:sent")
        #expect(await waits.values == [30])

        transport.script = [.status(500), .status(503)]
        alerts.forward(AlertText.Message(title: "t", body: "b"), battery: nil)
        await alerts.settle()
        #expect(transport.requests.count == 4 && dropped == ["ntfy:httpStatus:503"])

        // A broken configuration is not retried.
        _ = alerts.secrets.write(.ntfyTopic, "bad/topic")
        alerts.forward(AlertText.Message(title: "t", body: "b"), battery: nil)
        await alerts.settle()
        #expect(transport.requests.count == 4 && dropped.last == "ntfy:invalidTopic")
    }

    @Test @MainActor func telegramFindsItsChatOnce() async {
        let transport = FakeTransport()
        let alerts = makeAlerts(transport)
        #expect(alerts.apply(.findTelegramChat) == "alertsNotConfigured")
        #expect(alerts.apply(.secret(.telegramToken, "not a token")) == "invalidSecret")
        #expect(alerts.apply(.secret(.telegramToken, Self.botToken)) == nil)
        transport.script = [.body(#"{"ok":true,"result":[{"update_id":5,"message":{"chat":{"id":777}}}]}"#)]
        #expect(alerts.apply(.findTelegramChat) == nil)
        await alerts.settle()
        #expect(alerts.secrets.read(.telegramChat) == "777" && alerts.lastResult == "telegram:chatFound")
        #expect(transport.requests.first?.url?.lastPathComponent == "getUpdates")
        #expect(alerts.apply(.enable(.telegram, true)) == nil)
        #expect(alerts.apply(.clear(.telegram)) == nil)
        #expect(!alerts.secrets.exists(.telegramToken) && !alerts.settings.telegramEnabled)
    }

    // MARK: - FR-007, FR-009 through the app

    @Test @MainActor func secretsNeverReachPreferencesActivityOrTheCLI() async throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
        let preferences = MemoryPreferences()
        let transport = FakeTransport()
        transport.script = [.failure, .failure, .failure, .failure]   // both channels, each tried twice
        let alerts = PhoneAlerts(preferences: preferences, secrets: MemorySecretStore(), transport: transport, wait: { _ in })
        let app = AppCoordinator(locations: .test(root: fixture.root, history: fixture.root), preferences: preferences,
            phoneAlerts: alerts,
            healthReader: { try! HealthSnapshot(batteryPercent: 80, powerSource: .ac, thermalPressure: .nominal, lidState: .open) })
        app.useTestBudgets()
        app.wirePhoneAlerts()
        func operate(_ name: String, _ positionals: [String], _ flags: [String: String] = [:]) async throws -> String {
            await app.operate(try JSONEncoder().encode(OperateRequest(name: name, options: CLIOptions(flags: flags, positionals: positionals)))).json
        }
        #expect(try await operate("alerts set", ["telegram", "on"]).contains("alertsNotConfigured"))
        #expect(try await operate("alerts set", ["telegram", "on"], ["secret": "token=" + Self.botToken]).contains("alertsNotConfigured"))
        let set = try await operate("alerts set", ["telegram", "on"], ["secret": "chat-id=12345"])
        #expect(set.contains("\"accepted\":true") && set.contains("\"tokenSet\":true"))
        #expect(try await operate("alerts set", ["ntfy", "on"], ["server": "http://ntfy.sh"]).contains("invalidServer"))
        #expect(try await operate("alerts set", ["ntfy", "on"], ["secret": "chat-id=1"]).contains("invalidSecret"))
        #expect(try await operate("alerts set", ["away-only", "off"]).contains("\"onlyWhileAway\":false"))
        #expect(try await operate("alerts set", ["ntfy", "on"]).contains("\"topicSet\":true"))
        let topic = try #require(alerts.secrets.read(.ntfyTopic))

        // A failed send is recorded by code only.
        alerts.forward(AlertText.Message(title: "t", body: "b"), battery: nil)
        await alerts.settle()
        let status = try await operate("alerts status", [])
        _ = await app.flushHistory()
        let reasons = (await app.history.transitions(timeout: 10) ?? []).flatMap(\.reasonCodes)
        #expect(reasons.contains("phoneAlertDropped"))
        let everything = status + reasons.joined(separator: " ") + preferences.dump
        for secret in [Self.botToken, topic, "12345"] { #expect(!everything.contains(secret), "\(secret) leaked") }
        // Settings › Notifications shows the topic, to subscribe to it. With that pane closed the topic is not read, so a
        // launch never brings up the keychain prompt.
        #expect(app.utilityUIState().phoneAlerts.ntfyTopic == nil)
        #expect(app.phoneAlertsState(showsTopic: true).ntfyTopic == topic)
        // ntfy off: the topic is kept but not read, so Settings shows no topic and asks the keychain for nothing.
        #expect(try await operate("alerts set", ["ntfy", "off"]).contains("\"topicSet\":true"))
        #expect(app.phoneAlertsState(showsTopic: true).ntfyTopic == nil)
    }

    @Test func theCLIRefusesASecretTypedOnTheCommandLine() {
        let result = Commands.runWithRealIO(argv: ["alerts", "set", "telegram", "on", "--secret", "token=123:abc"], channel: nil)
        #expect(result.exitCode == 2 && result.json.contains("invalidSecret"))
    }

    // MARK: - Helpers

    static let botToken = "123456789:" + String(repeating: "B", count: 35)

    @MainActor private func makeAlerts(_ transport: FakeTransport, clock: @escaping () -> Double = { 0 },
                                       wait: @escaping @Sendable (Double) async -> Void = { _ in }) -> PhoneAlerts {
        PhoneAlerts(preferences: MemoryPreferences(), secrets: MemorySecretStore(), transport: transport, wait: wait, clock: clock)
    }

    @MainActor private func configureBoth(_ alerts: PhoneAlerts) {
        alerts.apply(.onlyWhileAway(false))
        alerts.apply(.enable(.ntfy, true))
        alerts.apply(.secret(.telegramToken, Self.botToken))
        alerts.apply(.secret(.telegramChat, "99"))
        alerts.apply(.enable(.telegram, true))
    }
}

private actor WaitLog {
    var values: [Double] = []
    func add(_ value: Double) { values.append(value) }
}

/// Records requests and answers from a script, then with 200.
private final class FakeTransport: PhoneTransport, @unchecked Sendable {
    enum Reply { case status(Int), failure, body(String) }
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private var queue: [Reply] = []
    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return recorded }
    var script: [Reply] {
        get { lock.lock(); defer { lock.unlock() }; return queue }
        set { lock.lock(); queue = newValue; lock.unlock() }
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let reply: Reply = lock.withLock {
            recorded.append(request)
            return queue.isEmpty ? .status(200) : queue.removeFirst()
        }
        switch reply {
        case .status(let code): return (Data(), code)
        case .body(let text): return (Data(text.utf8), 200)
        case .failure: throw URLError(.notConnectedToInternet, userInfo: [NSURLErrorFailingURLStringErrorKey: request.url?.absoluteString ?? ""])
        }
    }
}

/// Settings regains focus after a keychain or admin prompt only when the prompt took focus from CamLid (2026-12-04).
@Test func aPromptReturnsFocusOnlyWhenItTookItFromCamLid() {
    let now = Date()
    // The usual order: the prompt's activation arrives while CamLid is still active.
    #expect(PromptFocus.windowToRestore(active: true, keyWindow: "settings", resigned: nil, now: now) == "settings")
    #expect(PromptFocus.windowToRestore(active: true, keyWindow: String?.none, resigned: nil, now: now) == nil)
    // The other order: CamLid resigned just before.
    #expect(PromptFocus.windowToRestore(active: false, keyWindow: nil, resigned: ("settings", now.addingTimeInterval(-0.1)), now: now) == "settings")
    // Another app was in front when the prompt appeared.
    #expect(PromptFocus.windowToRestore(active: false, keyWindow: nil, resigned: ("settings", now.addingTimeInterval(-30)), now: now) == nil)
    #expect(PromptFocus.windowToRestore(active: false, keyWindow: String?.none, resigned: nil, now: now) == nil)
}
