import Foundation
import Testing
import CamLidCore
@testable import CamLidCLI

/// Spec 039 SC-001: the `camlid://` grammar, `--until`, and `camlid hold`.
@Suite("Spec 039 URL, until and hold")
struct ShortcutsURLHoldTests {
    private func url(_ text: String, cap: Int = 240) -> Result<CamLidURL.Action, URLRefusal> {
        CamLidURL.parse(text, runCapMinutes: cap, now: Self.at(10, 0), calendar: Self.utc)
    }

    static let utc: Calendar = { var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!; return calendar }()
    static func at(_ hour: Int, _ minute: Int) -> Date {
        utc.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: hour, minute: minute))!
    }

    @Test func theURLGrammarAcceptsOnlyD2() {
        #expect(url("camlid://start") == .success(.start(mode: .auto, minutes: nil)))
        #expect(url("camlid://START?mode=auto") == .success(.start(mode: .auto, minutes: nil)))
        #expect(url("camlid://start?mode=timed&minutes=45") == .success(.start(mode: .timed, minutes: 45)))
        #expect(url("camlid://start?mode=timed&hours=2") == .success(.start(mode: .timed, minutes: 120)))
        #expect(url("camlid://start?mode=timed&until=11:30") == .success(.start(mode: .timed, minutes: 90)))
        #expect(url("camlid://stop") == .success(.stop))
        #expect(url("camlid://toggle") == .success(.toggle))
    }

    @Test func theURLGrammarRefusesEverythingElse() {
        // Settings, the helper and the closed lid are not actions a link can take.
        #expect(url("camlid://config?mode=timed") == .failure(.unknownAction))
        #expect(url("camlid://helper") == .failure(.unknownAction))
        #expect(url("camlid://helper/install") == .failure(.invalidURL))
        #expect(url("camlid://start?mode=auto&closedLid=1") == .failure(.invalidParameter))
        // A link never replaces a running session.
        #expect(url("camlid://start?mode=timed&minutes=30&replace=1") == .failure(.invalidParameter))
        // Lengths: the timer's range, then the session limit.
        #expect(url("camlid://start?mode=timed&minutes=300") == .failure(.durationOverLimit))
        #expect(url("camlid://start?mode=timed&minutes=300", cap: 480) == .success(.start(mode: .timed, minutes: 300)))
        #expect(url("camlid://start?mode=timed&minutes=4") == .failure(.invalidDuration))
        #expect(url("camlid://start?mode=timed&minutes=481", cap: 480) == .failure(.invalidDuration))
        #expect(url("camlid://start?mode=timed&hours=9", cap: 480) == .failure(.invalidDuration))
        #expect(url("camlid://start?mode=timed&minutes=-5") == .failure(.invalidDuration))
        #expect(url("camlid://start?mode=timed&until=25:00") == .failure(.invalidDuration))
        #expect(url("camlid://start?mode=timed") == .failure(.invalidParameter))
        #expect(url("camlid://start?mode=timed&minutes=30&hours=1") == .failure(.invalidParameter))
        #expect(url("camlid://start?mode=auto&minutes=30") == .failure(.invalidParameter))
        #expect(url("camlid://start?mode=manual") == .failure(.invalidParameter))
        #expect(url("camlid://start?mode=auto&mode=timed") == .failure(.invalidParameter))
        #expect(url("camlid://start?mode") == .failure(.invalidParameter))
        #expect(url("camlid://stop?now=1") == .failure(.invalidParameter))
        // Not a CamLid link at all.
        #expect(url("https://start") == .failure(.invalidURL))
        #expect(url("camlid://start#x") == .failure(.invalidURL))
        #expect(url("camlid://me@start") == .failure(.invalidURL))
        #expect(url("camlid://start:80") == .failure(.invalidURL))
        #expect(url("camlid://start?mode=auto&" + String(repeating: "x", count: 260)) == .failure(.invalidURL))
        #expect(url("camlid:") == .failure(.invalidURL))
    }

    @Test func untilCountsToTheNextOccurrenceAcrossMidnight() {
        #expect(DurationText.minutesUntil("00:20", now: Self.at(23, 50), calendar: Self.utc) == 30)
        #expect(DurationText.minutesUntil("23:55", now: Self.at(23, 50), calendar: Self.utc) == 5)
        // The same time is tomorrow, past the longest timer: it reads as the longest timer.
        #expect(DurationText.minutesUntil("23:50", now: Self.at(23, 50), calendar: Self.utc) == 480)
        // A part minute counts as a whole minute.
        #expect(DurationText.minutesUntil("10:06", now: Self.at(10, 0).addingTimeInterval(30), calendar: Self.utc) == 6)
        for bad in ["7:00", "24:00", "12:60", "12-30", "1230", "", "ab:cd", "12:3", "+1:00"] {
            #expect(DurationText.minutesUntil(bad, now: Self.at(10, 0), calendar: Self.utc) == nil, "\(bad)")
        }
    }

    @Test func startTakesUntilForTimedOnly() {
        let now = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date())!
        func parse(_ flags: [String: String]) -> StartParse { StartRequest.parse(CLIOptions(flags: flags), now: now) }
        guard case .accepted(let request) = parse(["mode": "timed", "until": "11:00"]) else { Issue.record("until refused"); return }
        #expect(request.minutes == 60 && request.source == .cli)
        let refusals: [([String: String], String)] = [
            (["mode": "auto", "until": "11:00"], "durationNotApplicable"),
            (["mode": "timed", "until": "11:00", "duration": "45m"], "invalidOptions"),
            (["mode": "timed", "until": "11"], "invalidUntil"),
            (["mode": "timed", "until": "10:02"], "untilTooSoon"),
            (["mode": "auto", "source": "ui"], "invalidOptions"),
            (["mode": "auto", "source": "siri"], "invalidOptions"),
        ]
        for (flags, reason) in refusals {
            guard case .refused(let result) = parse(flags) else { Issue.record("\(flags) accepted"); continue }
            #expect(result.json.contains("\"\(reason)\""), "\(flags)")
        }
        guard case .accepted(let shortcut) = parse(["mode": "auto", "source": "shortcuts"]) else { Issue.record("source refused"); return }
        #expect(shortcut.source == .shortcuts)
    }

    // MARK: - hold

    @Test func holdRefusesBadAndForeignProcessesWithoutAskingTheApp() {
        let channel = HoldChannel()
        func hold(_ flags: [String: String], _ identity: @escaping (pid_t) -> CommandHold.Identity?) -> CLIResult {
            CommandHold.execute(options: CLIOptions(flags: flags), channel: channel, identity: identity, interrupted: { false })
        }
        let mine = CommandHold.Identity(uid: getuid(), startSeconds: 1, startMicroseconds: 0)
        #expect(hold([:], { _ in mine }).json.contains("invalidOptions"))
        #expect(hold(["pid": "1", "parent": "true"], { _ in mine }).json.contains("invalidOptions"))
        #expect(hold(["pid": "1"], { _ in mine }).json.contains("invalidPID"))
        #expect(hold(["pid": "abc"], { _ in mine }).json.contains("invalidPID"))
        let missing = hold(["pid": "424242"], { _ in nil })
        #expect(missing.exitCode == 3 && missing.json.contains("processNotFound"))
        let foreign = hold(["pid": "424242"], { _ in CommandHold.Identity(uid: getuid() + 1, startSeconds: 1, startMicroseconds: 0) })
        #expect(foreign.exitCode == 3 && foreign.json.contains("processNotOwned"))
        #expect(channel.sent.isEmpty)
        let noApp = CommandHold.execute(options: CLIOptions(flags: ["pid": "424242"]), channel: nil, identity: { _ in mine })
        #expect(noApp.exitCode == 4 && noApp.json.contains("appUnavailable"))
    }

    @Test func theRealProcessTableKnowsOwnersAndTheLiving() {
        #expect(CommandHold.identity(getpid())?.uid == getuid())
        #expect(CommandHold.identity(1)?.uid == 0)   // launchd belongs to root, so `hold` would refuse it
        #expect(CommandHold.identity(pid_t(Int32.max)) == nil)
    }

    @Test func aHoldEndsWithinTenSecondsOfTheProcessExiting() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["1"]
        try process.run()
        let channel = HoldChannel()
        let started = Date()
        let result = CommandHold.execute(options: CLIOptions(flags: ["pid": String(process.processIdentifier)]), channel: channel,
                                         interrupted: { false })
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(result.exitCode == 0 && result.json.contains("\"ended\":\"processExited\""))
        #expect(channel.sent == [.admitCommand, .finishCommand])
    }

    @Test func ctrlCEndsTheHoldAndFinishesTheAdmission() {
        let channel = HoldChannel()
        let result = CommandHold.execute(options: CLIOptions(flags: ["pid": String(getpid())]), channel: channel,
                                         interrupted: { true })
        #expect(result.exitCode == 0 && result.json.contains("\"ended\":\"interrupted\""))
        #expect(channel.sent == [.admitCommand, .finishCommand])
    }

    @Test func aRefusedAdmissionIsTheHoldsReply() {
        let channel = HoldChannel(admission: { throw IPCError.policyDenied("admissionLimit") })
        let result = CommandHold.execute(options: CLIOptions(flags: ["pid": String(getpid())]), channel: channel, interrupted: { false })
        #expect(result.exitCode == 3 && result.json.contains("admissionLimit"))
        #expect(channel.sent == [.admitCommand])
    }
}

/// Admits with a receipt (or the given refusal) and answers every other call with success.
private final class HoldChannel: IPCChannel, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [AllowlistedCommand] = []
    private let admission: () throws -> Data

    init(admission: @escaping () throws -> Data = {
        let receipt = "{\"id\":\"\(UUID().uuidString)\",\"sequence\":0,\"expiresAtMonotonic\":30}"
        return try JSONEncoder().encode(CLIResult(json: receipt, exitCode: 0))
    }) { self.admission = admission }

    var sent: [AllowlistedCommand] { lock.lock(); defer { lock.unlock() }; return calls }

    func send(command: AllowlistedCommand, payload: Data) throws -> Data {
        lock.lock(); calls.append(command); lock.unlock()
        if command == .admitCommand { return try admission() }
        return try JSONEncoder().encode(CLIResult(json: "{\"schemaVersion\":1,\"accepted\":true}", exitCode: 0))
    }
}
