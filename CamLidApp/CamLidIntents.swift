import AppIntents
import CamLidCLI
import Foundation

// Spec 039 D1: Shortcuts actions. Each one runs the same command as `camlid`, over the app's control socket, so the
// checks, refusals and Activity records are the CLI's. The socket works whichever CamLid process macOS runs the action in.
// These live in the app target because macOS reads App Intents metadata from the app's own binary.

/// A refusal from CamLid, shown by Shortcuts with the CLI's hint.
struct CamLidIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

enum CamLidControl {
    /// Runs one command and returns its reply object. macOS may have just launched CamLid for this action, so an
    /// unreachable app is retried for about three seconds before the action fails.
    static func run(_ argv: [String]) async throws -> [String: Any] {
        for attempt in 0..<10 {
            let result = await Task.detached { CommandLineTool.reply(argv) }.value
            let object = (try? JSONSerialization.jsonObject(with: Data(result.json.utf8))) as? [String: Any] ?? [:]
            if result.exitCode == 0 { return object }
            if object["reason"] as? String == "appUnavailable", attempt < 9 {
                try await Task.sleep(nanoseconds: 300_000_000)
                continue
            }
            throw CamLidIntentError(message: object["hint"] as? String ?? object["reason"] as? String ?? "CamLid refused the action.")
        }
        throw CamLidIntentError(message: "CamLid is not running.")
    }

    /// `HH:MM` of a time Shortcuts gave, in local time; the session ends at its next occurrence.
    static func clock(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}

struct StartAutoIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Auto Session"
    static let description = IntentDescription("Keeps the Mac awake while your chosen agents, commands or music work.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        _ = try await CamLidControl.run(["start", "--mode", "auto", "--source", "shortcuts"])
        return .result(dialog: "CamLid Auto session is on.")
    }
}

struct StartTimedIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Timed Session"
    static let description = IntentDescription("Keeps the Mac awake for a length of time, or until a time of day.")

    @Parameter(title: "Minutes", description: "From 5 to 480. Leave empty to give an end time.", inclusiveRange: (5, 480))
    var minutes: Int?

    @Parameter(title: "Until", description: "The time of day to end at. Used when Minutes is empty.")
    var until: Date?

    static var parameterSummary: some ParameterSummary {
        Summary("Start a CamLid session for \(\.$minutes) minutes or until \(\.$until)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        var argv = ["start", "--mode", "timed", "--source", "shortcuts"]
        if let minutes { argv += ["--duration", "\(minutes)m"] }
        else if let until { argv += ["--until", CamLidControl.clock(until)] }
        else { throw CamLidIntentError(message: String(localized: "Give Minutes or Until.")) }
        _ = try await CamLidControl.run(argv)
        return .result(dialog: "CamLid Timed session is on.")
    }
}

struct StopSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Session"
    static let description = IntentDescription("Ends the running CamLid session. The Mac sleeps as usual again.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        _ = try await CamLidControl.run(["stop"])
        return .result(dialog: "CamLid session stopped.")
    }
}

struct AdjustTimeIntent: AppIntent {
    static let title: LocalizedStringResource = "Adjust Session Time"
    static let description = IntentDescription("Adds minutes to the running Timed session, or takes them away with a negative number.")

    @Parameter(title: "Minutes", description: "Minutes to add; a negative number takes minutes away.", default: 15)
    var minutes: Int

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard minutes != 0 else { throw CamLidIntentError(message: String(localized: "Give a number of minutes other than 0.")) }
        _ = try await CamLidControl.run(["session", "duration", minutes > 0 ? "+\(minutes)m" : "-\(-minutes)m"])
        return .result(dialog: "CamLid timer changed.")
    }
}

enum PauseLength: String, AppEnum {
    case thirtyMinutes, oneHour, untilResumed

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Pause Length"
    static let caseDisplayRepresentations: [PauseLength: DisplayRepresentation] = [
        .thirtyMinutes: "30 minutes", .oneHour: "1 hour", .untilResumed: "Until resumed",
    ]
}

struct PauseSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause Session"
    static let description = IntentDescription("Pauses the running session: nothing is held, so the Mac sleeps as usual.")

    @Parameter(title: "Length", default: .thirtyMinutes)
    var length: PauseLength

    func perform() async throws -> some IntentResult & ProvidesDialog {
        switch length {
        case .thirtyMinutes: _ = try await CamLidControl.run(["pause", "--for", "30m"])
        case .oneHour: _ = try await CamLidControl.run(["pause", "--for", "1h"])
        case .untilResumed: _ = try await CamLidControl.run(["pause", "--until-resumed"])
        }
        return .result(dialog: "CamLid session paused.")
    }
}

struct ResumeSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume Session"
    static let description = IntentDescription("Resumes a paused session. It holds again only if a start would be allowed now.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        _ = try await CamLidControl.run(["resume"])
        return .result(dialog: "CamLid session resumed.")
    }
}

struct GetStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Get CamLid Status"
    static let description = IntentDescription("Tells whether a session runs, its mode, the time left, and why the Mac is awake.")

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let status = try await CamLidControl.run(["status"])
        let text = Self.describe(status)
        return .result(value: text, dialog: "\(text)")
    }

    /// One plain line from `camlid status`: state, mode, minutes left, pause and reason codes.
    static func describe(_ status: [String: Any]) -> String {
        guard let session = status["session"] as? [String: Any] else { return String(localized: "No CamLid session is running.") }
        var parts = [String(format: String(localized: "State: %@"), status["effectiveState"] as? String ?? "unknown"),
                     String(format: String(localized: "Mode: %@"), status["activeSessionMode"] as? String ?? "unknown")]
        if let end = (session["endsAt"] as? String).flatMap({ ISO8601DateFormatter().date(from: $0) }) {
            parts.append(String(format: String(localized: "%lld min left"), Int(max(0, end.timeIntervalSinceNow / 60).rounded(.up))))
        }
        if let paused = session["pausedText"] as? String { parts.append(paused) }
        if let reasons = status["reasonCodes"] as? [String], !reasons.isEmpty {
            parts.append(String(format: String(localized: "Reasons: %@"), reasons.joined(separator: ", ")))
        }
        return parts.joined(separator: " · ")
    }
}

/// The actions Spotlight and Shortcuts offer without setup. Siri phrases stay English; Siri has no Vietnamese.
struct CamLidShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartAutoIntent(), phrases: ["Start \(.applicationName) Auto", "Keep the Mac awake with \(.applicationName)"],
                    shortTitle: "Start Auto", systemImageName: "bolt.fill")
        AppShortcut(intent: StartTimedIntent(), phrases: ["Start a \(.applicationName) timer"],
                    shortTitle: "Start Timed", systemImageName: "timer")
        AppShortcut(intent: StopSessionIntent(), phrases: ["Stop \(.applicationName)"],
                    shortTitle: "Stop", systemImageName: "stop.fill")
        AppShortcut(intent: PauseSessionIntent(), phrases: ["Pause \(.applicationName)"],
                    shortTitle: "Pause", systemImageName: "pause.fill")
        AppShortcut(intent: ResumeSessionIntent(), phrases: ["Resume \(.applicationName)"],
                    shortTitle: "Resume", systemImageName: "play.fill")
        AppShortcut(intent: GetStatusIntent(), phrases: ["Get \(.applicationName) status"],
                    shortTitle: "Status", systemImageName: "info.circle")
    }
}
