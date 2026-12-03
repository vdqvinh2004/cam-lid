import Foundation
import CamLidCore

/// Advice for one refusal reason. Agents act on these fields instead of parsing text.
public struct RefusalInfo: Sendable, Equatable {
    /// The exit code a refusal with this reason uses unless its caller passes another.
    public let exit: Int
    /// Whether the same call can succeed later without a change the caller makes.
    public let retryable: Bool
    /// The next step, in plain words an agent can act on.
    public let hint: String
}

/// Every refusal reason the CLI returns, with its exit code, retry advice and next step.
public enum CLIReasons {
    public static let fallback = RefusalInfo(exit: 2, retryable: false,
        hint: "Run `camlid commands` to see every command, its flags and its refusal reasons.")

    public static func info(_ reason: String) -> RefusalInfo { table[reason] ?? fallback }

    public static let table: [String: RefusalInfo] = [
        // The input can be fixed by the caller.
        "unknownCommand": RefusalInfo(exit: 2, retryable: false, hint: "Run `camlid commands` to list the commands."),
        "unknownOption": RefusalInfo(exit: 2, retryable: false, hint: "Use only the flags that `camlid commands` lists for this command."),
        "invalidOptions": RefusalInfo(exit: 2, retryable: false, hint: "Check the arguments against the usage line in `camlid commands`."),
        "missingSubcommand": RefusalInfo(exit: 2, retryable: false, hint: "Name the subcommand; `camlid commands` lists them."),
        "missingFile": RefusalInfo(exit: 2, retryable: false, hint: "Pass --file <path>, or write the setting as `config set <key> <value>`."),
        "invalidFile": RefusalInfo(exit: 2, retryable: false, hint: "The file must be readable JSON with a size under the limit."),
        "invalidConfig": RefusalInfo(exit: 2, retryable: false, hint: "A setting has a wrong type or value. `camlid config get` shows the valid shape."),
        "invalidRevision": RefusalInfo(exit: 2, retryable: false, hint: "Pass --expectedRevision as a whole number from `camlid config get`."),
        "invalidMode": RefusalInfo(exit: 2, retryable: false, hint: "Use --mode auto or --mode timed."),
        "durationUnitRequired": RefusalInfo(exit: 2, retryable: false,
            hint: "Write the duration with a unit: 45m, 2h or infinite. A bare number is refused, so 60 is not read as seconds."),
        "invalidUntil": RefusalInfo(exit: 2, retryable: false, hint: "Write the end as 24-hour local time HH:MM, for example --until 18:30."),
        "untilTooSoon": RefusalInfo(exit: 2, retryable: false, hint: "That time is less than 5 minutes away. Choose a later time."),
        "alertsNotConfigured": RefusalInfo(exit: 3, retryable: false, hint: "Set the channel's secrets first: Telegram needs its token and chat ID. See `camlid alerts status`."),
        "invalidServer": RefusalInfo(exit: 2, retryable: false, hint: "Give an HTTPS server root, such as https://ntfy.sh, with no path, query or user."),
        "invalidSecret": RefusalInfo(exit: 2, retryable: false, hint: "Pipe the secret on standard input. A topic is letters, digits, - and _; a Telegram token looks like 123456:ABC…; a chat ID is a number."),
        "keychainUnavailable": RefusalInfo(exit: 4, retryable: true, hint: "The Keychain refused the secret. Unlock the login keychain, then retry."),
        "rateLimited": RefusalInfo(exit: 3, retryable: true, hint: "At most 20 phone alerts an hour. Try again later."),
        "invalidPID": RefusalInfo(exit: 2, retryable: false, hint: "Give a process id above 1, as `pgrep` prints it, or use --parent."),
        "processNotFound": RefusalInfo(exit: 3, retryable: false, hint: "No process has that id. It may have ended already."),
        "processNotOwned": RefusalInfo(exit: 3, retryable: false, hint: "That process belongs to another user. CamLid holds only for your own processes."),
        "urlInvalid": RefusalInfo(exit: 2, retryable: false, hint: "Use a camlid:// link: camlid://start, camlid://stop or camlid://toggle."),
        "urlUnknownAction": RefusalInfo(exit: 2, retryable: false, hint: "A link can start, stop or toggle. Settings change only in CamLid or with `camlid config set`."),
        "urlInvalidParameter": RefusalInfo(exit: 2, retryable: false, hint: "start takes mode=auto|timed and, for timed, one of minutes=N, hours=N or until=HH:MM. stop and toggle take nothing."),
        "urlInvalidDuration": RefusalInfo(exit: 2, retryable: false, hint: "A link's timer is whole minutes from 5 to 480 (hours 1 to 8), or until=HH:MM at least 5 minutes away."),
        "urlDurationOverLimit": RefusalInfo(exit: 3, retryable: false, hint: "The length is over the session limit (runCapMinutes). Ask for less, or raise the limit in Settings."),
        "invalidDuration": RefusalInfo(exit: 2, retryable: false,
            hint: "A Timed duration is infinite or whole minutes from 5 to 480, written as 45m or 2h. Zero is written as infinite."),
        "durationRequired": RefusalInfo(exit: 2, retryable: false,
            hint: "Timed needs a duration: --duration 45m, --duration 2h or --duration infinite."),
        "durationNotApplicable": RefusalInfo(exit: 2, retryable: false,
            hint: "Auto has no timer. Use --mode timed with --duration, or drop --duration."),
        "confirmationRequired": RefusalInfo(exit: 2, retryable: true,
            hint: "This changes or deletes data. Run the same command again with the confirmation switch named in the usage line."),
        "revisionConflict": RefusalInfo(exit: 2, retryable: true,
            hint: "Settings changed since you read them. Run `camlid config get`, check the new value, then retry with its revision."),
        "unknownProvider": RefusalInfo(exit: 2, retryable: false, hint: "Use a provider id from `camlid agents list`."),
        "unknownSource": RefusalInfo(exit: 2, retryable: false, hint: "Use chromium, spotify, apple-music or safari."),
        "ruleNotFound": RefusalInfo(exit: 2, retryable: false, hint: "Find the rule id with `camlid watch list`."),
        "invalidRuleID": RefusalInfo(exit: 2, retryable: false, hint: "Pass the rule id that `camlid watch list` shows: a UUID."),
        "invalidRule": RefusalInfo(exit: 2, retryable: false,
            hint: "The program cannot be watched as given. Check the executable path or the bundle id, and that the rule is not a duplicate."),
        "unknownSetting": RefusalInfo(exit: 2, retryable: false,
            hint: "Use a setting name from `camlid config get`, for example `camlid config set runCapMinutes 120`."),
        "overwriteRefused": RefusalInfo(exit: 2, retryable: false,
            hint: "The file already exists. Pass --force to replace it, or choose another path."),
        "exportFailed": RefusalInfo(exit: 4, retryable: true, hint: "The export could not be written. Check the path and retry."),
        "ownedOnlyRequired": RefusalInfo(exit: 2, retryable: false,
            hint: "Recovery acts only on protection CamLid owns. Pass --owned-only."),
        "missingOutput": RefusalInfo(exit: 2, retryable: false, hint: "Pass --output <path> for the file to write."),
        "executableNotFound": RefusalInfo(exit: 2, retryable: false, hint: "No executable exists at that path. Check the path with `ls`."),
        "applicationNotInstalled": RefusalInfo(exit: 2, retryable: false,
            hint: "No installed app has that bundle id. Check it with `mdls -name kMDItemCFBundleIdentifier <app>`."),
        "unknownSession": RefusalInfo(exit: 2, retryable: false, hint: "Use a sessionPseudonym from `camlid logs list`."),
        "unknownWindow": RefusalInfo(exit: 2, retryable: false, hint: "Use one of the window names in the usage line of `camlid open`."),
        "invalidLanguage": RefusalInfo(exit: 2, retryable: false, hint: "Use system, english or vietnamese."),
        "invalidCursor": RefusalInfo(exit: 2, retryable: false, hint: "Start again without --cursor, then use the nextCursor of the new reply."),
        "invalidFilter": RefusalInfo(exit: 2, retryable: false, hint: "Use a category from `camlid logs list --category` or a reason code from a record."),
        "skillConflict": RefusalInfo(exit: 2, retryable: false,
            hint: "A SKILL.md that CamLid did not write is already there. Add --replace to overwrite it."),
        "skillModified": RefusalInfo(exit: 2, retryable: false,
            hint: "The installed skill file was edited, so CamLid kept it. Delete it yourself, or install again with --replace."),
        // The state of the Mac or the app refuses the call.
        "sessionAlreadyActive": RefusalInfo(exit: 3, retryable: false,
            hint: "A session of another mode or duration is running. Add --replace to switch, `camlid session duration` to change its timer, or `camlid stop` first."),
        "noTimedSession": RefusalInfo(exit: 3, retryable: false,
            hint: "No Timed session is running. Start one with `camlid start --mode timed --duration 45m`."),
        "noAutoSession": RefusalInfo(exit: 3, retryable: false,
            hint: "No Auto session is running. Start one with `camlid start --mode auto`."),
"modeOff": RefusalInfo(exit: 3, retryable: false, hint: "The saved mode is off. Start with --mode auto or --mode timed."),
        "noSession": RefusalInfo(exit: 3, retryable: false, hint: "No session is running. Start one with `camlid start`."),
        "sessionStopped": RefusalInfo(exit: 3, retryable: false,
            hint: "The session already stopped (safety or time limit). Stop it with `camlid stop` and start a new one."),
        "notPaused": RefusalInfo(exit: 3, retryable: false, hint: "The session is not paused. `camlid status` shows session.paused."),
        "closedLidNotPermitted": RefusalInfo(exit: 3, retryable: false,
            hint: "Closed-lid protection is not permitted on this Mac yet. Run `camlid doctor` and `camlid helper status`."),
        "batteryEntryLow": RefusalInfo(exit: 3, retryable: true,
            hint: "The battery is below the start level. Connect the charger, then retry."),
        "batteryUnknown": RefusalInfo(exit: 3, retryable: true, hint: "The battery reading is unavailable. Retry once `camlid status` shows readings."),
        "notCharging": RefusalInfo(exit: 3, retryable: true,
            hint: "Charger-only mode is on and the Mac is not charging. Connect the charger, or change the setting with `camlid config set chargingOnly false`."),
        "updateNotReady": RefusalInfo(exit: 3, retryable: true,
            hint: "No update is ready to install. Run `camlid update check`, then read `camlid update status` until installationAvailable is true."),
        "sessionActive": RefusalInfo(exit: 3, retryable: true,
            hint: "A session is running. Add --stop-session to end it before the update restarts CamLid."),
        "notificationsUnavailable": RefusalInfo(exit: 3, retryable: false, hint: "Notifications are not available in this build of CamLid."),
        "qaCopy": RefusalInfo(exit: 3, retryable: false,
            hint: "This is a QA copy of CamLid. It cannot change the installed app or the shared skill file. Use the installed app's camlid."),
        "applicationTerminating": RefusalInfo(exit: 3, retryable: true, hint: "CamLid is quitting. Open CamLid again, then retry."),
        // The app or helper cannot be reached, or cannot finish now.
        "appUnavailable": RefusalInfo(exit: 4, retryable: true,
            hint: "CamLid is not running or cannot be reached. Ask the user to open CamLid, then retry. Do not launch it yourself."),
        "storageUnavailable": RefusalInfo(exit: 4, retryable: true,
            hint: "CamLid could not read or save its data in time. Retry. Before you retry a deletion, read `camlid logs list` to see what remains."),
        "networkUnavailable": RefusalInfo(exit: 4, retryable: true, hint: "GitHub could not be reached. Retry later; installed CamLid is unchanged."),
        "skillWriteFailed": RefusalInfo(exit: 4, retryable: true, hint: "The skill file could not be written. Check that the home folder is writable, then retry."),
        "loginItemFailed": RefusalInfo(exit: 4, retryable: true,
            hint: "macOS did not change the login item. Ask the user to check Login Items in System Settings."),
        "notificationsRequestFailed": RefusalInfo(exit: 4, retryable: true, hint: "macOS did not start the notification request. Retry in a moment."),
        "invalidAppReply": RefusalInfo(exit: 4, retryable: true,
            hint: "CamLid answered in an unexpected way. Retry; if it persists, run `camlid doctor`."),
        // Recovery is needed, or the outcome is not known yet.
        "recoveryRequired": RefusalInfo(exit: 5, retryable: false,
            hint: "CamLid must finish recovery first. Run `camlid recover --owned-only --dry-run`, then read `camlid status`."),
        "commitUnconfirmed": RefusalInfo(exit: 5, retryable: true,
            hint: "The change may still apply. Read `camlid config get` before you write again."),
        "powerUnknown": RefusalInfo(exit: 3, retryable: true,
            hint: "The power source is not known yet. Retry once `camlid status` shows the power source."),
        "closedLidOff": RefusalInfo(exit: 3, retryable: false,
            hint: "Keep awake with the lid closed is off in Settings. Turn it on with `camlid config set closedLidOptIn true` once `camlid doctor` shows the helper ready, or drop --closed-lid."),
        "macIdentityUnavailable": RefusalInfo(exit: 3, retryable: false,
            hint: "CamLid cannot read this Mac's model and macOS build, so it cannot record the untested-Mac acknowledgement. Ask the user to record it in Settings › Closed Lid."),
        "settingsPending": RefusalInfo(exit: 3, retryable: true,
            hint: "Settings are still being saved. Wait a moment, then read `camlid config get` and retry."),
        "notStarted": RefusalInfo(exit: 3, retryable: true, hint: "CamLid did not start the session. Read `camlid status` for the reason, then retry."),
    ]
}

/// Builds the JSON replies. Each reply has `schemaVersion` and `command`; refusals add `reason`, `retryable` and `hint`.
public enum CLIReply {
    /// A refusal. The exit code defaults to the reason's entry in `CLIReasons`.
    public static func refused(_ command: String, reason: String, exit: Int? = nil, detail: String? = nil,
                               hint: String? = nil, extra: [String: Any] = [:]) -> CLIResult {
        let info = CLIReasons.info(reason)
        var object = extra
        object["accepted"] = false
        object["reason"] = reason
        object["retryable"] = info.retryable
        object["hint"] = hint ?? info.hint
        if let detail { object["detail"] = detail }
        return encode(command, object, exit: exit ?? info.exit)
    }

    /// A successful write. `changed` is false when the setting or state already had the requested value.
    public static func done(_ command: String, changed: Bool, _ fields: [String: Any] = [:]) -> CLIResult {
        var object = fields
        object["accepted"] = true
        object["changed"] = changed
        return encode(command, object, exit: 0)
    }

    /// A read. It has no `accepted` key.
    public static func read(_ command: String, _ fields: [String: Any], exit: Int = 0) -> CLIResult {
        encode(command, fields, exit: exit)
    }

    static func encode(_ command: String, _ fields: [String: Any], exit: Int) -> CLIResult {
        var object = fields
        object["schemaVersion"] = 1
        object["command"] = command
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return CLIResult(json: String(decoding: data, as: UTF8.self), exitCode: exit)
    }
}

/// The timer limits. The CLI and the app read the same numbers, so a value refused here is refused there too.
public enum TimerRules {
    /// Whole minutes a Timed session may run. Zero is Infinite and is not in this range.
    public static let minutes = 5...480
    /// Minutes an Auto session waits after its work ends.
    public static let sleepDelay = 0...30

    public static func isTimer(_ value: Int) -> Bool { value == 0 || minutes.contains(value) }
}

/// A duration as written on the command line.
public enum DurationArg: Sendable, Equatable {
    case minutes(Int)
    case infinite
}

/// Reads `45m`, `2h` or `infinite`. Units are required: a bare number is refused, so `60` is never read as seconds.
public enum DurationText {
    public enum Failure: Error, Sendable, Equatable {
        case unitRequired
        case invalid
    }

    public static func parse(_ raw: String, allowInfinite: Bool) -> Result<DurationArg, Failure> {
        if raw == "infinite" { return allowInfinite ? .success(.infinite) : .failure(.invalid) }
        if !raw.isEmpty, raw.allSatisfy({ $0.isASCII && $0.isNumber }) { return .failure(.unitRequired) }
        guard let unit = raw.last, unit == "m" || unit == "h" else { return .failure(.invalid) }
        let digits = String(raw.dropLast())
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(digits) else {
            return .failure(.invalid)
        }
        return .success(.minutes(unit == "h" ? value * 60 : value))
    }

    /// Spec 039 D3: whole minutes from `now` to the next `HH:MM` (24-hour, local time), rounded up; nil if not `HH:MM`.
    /// Durations past the longest timer read as the longest timer; the session limit then caps them as any timer.
    public static func minutesUntil(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let hour = Int(parts[0]), let minute = Int(parts[1]), (0...23).contains(hour), (0...59).contains(minute),
              let next = calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute, second: 0),
                                           matchingPolicy: .nextTime) else { return nil }
        return min(TimerRules.minutes.upperBound, Int((next.timeIntervalSince(now) / 60).rounded(.up)))
    }
}

/// Where a session was started from (spec 039 FR-005). The Dashboard, menu and shortcut key are `ui`.
public enum SessionSource: String, Sendable, Codable, CaseIterable {
    case ui, cli, shortcuts, url
}

/// `camlid start`, read and checked the same way on the command line and in the app.
public struct StartRequest: Sendable, Equatable {
    public let mode: RequestedMode
    /// nil when no duration was given. Zero means Infinite.
    public let minutes: Int?
    public let replace: Bool
    public let saveMode: Bool
    public let closedLid: Bool
    public var source: SessionSource = .cli

    /// The request, or the refusal to return as it is.
    public static func parse(_ options: CLIOptions, now: Date = Date()) -> StartParse {
        let raw = options.flags["mode"] ?? "auto"
        guard let parsed = RequestedMode(rawValue: raw), parsed != .off else {
            return .refused(CLIReply.refused("start", reason: "invalidMode", detail: raw))
        }
        // The Dashboard shows Manual as Timed, so the command reads it as Timed too.
        let mode: RequestedMode = parsed == .manual ? .timed : parsed
        var minutes: Int?
        if let text = options.flags["until"] {
            guard mode != .auto else { return .refused(CLIReply.refused("start", reason: "durationNotApplicable", detail: text)) }
            guard options.flags["duration"] == nil else { return .refused(CLIReply.refused("start", reason: "invalidOptions",
                hint: "Give --duration or --until, not both.")) }
            guard let value = DurationText.minutesUntil(text, now: now) else {
                return .refused(CLIReply.refused("start", reason: "invalidUntil", detail: text))
            }
            guard TimerRules.minutes.contains(value) else { return .refused(CLIReply.refused("start", reason: "untilTooSoon", detail: text)) }
            minutes = value
        }
        if let text = options.flags["duration"] {
            guard mode != .auto else { return .refused(CLIReply.refused("start", reason: "durationNotApplicable", detail: text)) }
            switch DurationText.parse(text, allowInfinite: true) {
            case .failure(.unitRequired):
                return .refused(CLIReply.refused("start", reason: "durationUnitRequired", detail: text))
            case .failure(.invalid):
                return .refused(CLIReply.refused("start", reason: "invalidDuration", detail: text))
            case .success(.infinite):
                minutes = 0
            case .success(.minutes(let value)):
                guard TimerRules.minutes.contains(value) else {
                    return .refused(CLIReply.refused("start", reason: "invalidDuration", detail: text))
                }
                minutes = value
            }
        }
        if mode == .timed, minutes == nil {
            return .refused(CLIReply.refused("start", reason: "durationRequired"))
        }
        guard let source = SessionSource(rawValue: options.flags["source"] ?? "cli"), source != .ui else {
            return .refused(CLIReply.refused("start", reason: "invalidOptions", detail: options.flags["source"]))
        }
        return .accepted(StartRequest(mode: mode, minutes: minutes,
            replace: options.flags["replace"] != nil,
            saveMode: options.flags["save-mode"] != nil,
            closedLid: options.flags["closed-lid"] != nil || options.flags["closedLid"] != nil, source: source))
    }
}

/// The outcome of reading a start request.
public enum StartParse: Sendable {
    case accepted(StartRequest)
    case refused(CLIResult)
}

/// One app-side operation: the catalog name and the flags and positionals it was given.
public struct OperateRequest: Codable, Sendable, Equatable {
    public let name: String
    public let options: CLIOptions

    public init(name: String, options: CLIOptions) {
        self.name = name
        self.options = options
    }
}

/// The version and build of the CamLid app that contains this tool. The tool lives in CamLid.app/Contents/Helpers.
public enum BuildInfo {
    public static func enclosingApp(executable: URL?) -> (version: String?, build: String?) {
        guard let executable else { return (nil, nil) }
        let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let bundle = Bundle(url: app) else { return (nil, nil) }
        return (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
    }
}
