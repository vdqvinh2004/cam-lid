import CamKit
import Foundation
import Testing
@testable import CamLidApp
@testable import CamLidCore
import CamLidPowerWire

@MainActor private func settle(_ done: () -> Bool) async {
    for _ in 0..<100 where !done() { try? await Task.sleep(nanoseconds: 50_000_000) }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

@Suite struct HelperControllerTests {
    /// Root runs a verified copy, never the bundle in place: copy into a root-only folder, check the copy's signature
    /// against the running app's requirement, then run the copy.
    @Test func administratorCommandVerifiesACopyBeforeRunningItAndRefusesUnsafeInput() throws {
        let release = #"identifier "com.camlid.CamLid" and certificate leaf = H"f13e5527f7f83774c9ab9f60534dbef7f2a2892b""#
        let command = try #require(HelperController.administratorCommand(appBundle: "/Applications/CamLid.app", requirement: release, operation: "install"))
        // Copy, then verify, then run the copy, in that order; the original path is only ever read by ditto.
        let copy = try #require(command.range(of: #"/usr/bin/ditto '/Applications/CamLid.app' "$d/CamLid.app" || exit 1"#))
        let verify = try #require(command.range(of: "/usr/bin/codesign --verify --deep --strict -R='\(release)' \"$d/CamLid.app\""))
        let run = try #require(command.range(of: #""$d/CamLid.app/Contents/MacOS/CamLid" --helper-admin install"#))
        #expect(command.hasPrefix("d=$(/usr/bin/mktemp -d /private/var/tmp/camlid-admin."))
        #expect(copy.upperBound <= verify.lowerBound && verify.upperBound <= run.lowerBound)
        #expect(command.contains("helper-admin: signatureRefused") && command.components(separatedBy: "/Applications/CamLid.app").count == 2)
        // A local build's requirement is its code hash.
        #expect(HelperController.administratorCommand(appBundle: "/Users/x/CamLid.app", requirement: #"cdhash H"0123abcd""#, operation: "uninstall") != nil)
        for bad in ["/Apps/Cam'Lid.app", "/Apps/Cam\"Lid.app", "/Apps/Cam\\Lid.app", "/Apps/$(id).app", "/Apps/`id`.app",
                    "/Apps/CamLid", ""] {
            #expect(HelperController.administratorCommand(appBundle: bad, requirement: release, operation: "install") == nil, "\(bad)")
        }
        for bad in ["", "x' ; id ; '", "identifier \"a\" or anchor apple; id", String(repeating: "a", count: 513), "a\\b"] {
            #expect(HelperController.administratorCommand(appBundle: "/Applications/CamLid.app", requirement: bad, operation: "install") == nil, "\(bad)")
        }
        #expect(HelperController.administratorCommand(appBundle: "/Applications/CamLid.app", requirement: release, operation: "trust") == nil)
        // AppleScript sees every double quote and backslash escaped.
        #expect(HelperController.appleScriptString(#"a"b\c"#) == #"a\"b\\c"#)
    }

    /// The generated command run for real (as this user, no prompt) on a signed fixture: a matching copy runs, a bundle
    /// changed after its requirement was read is refused before any of its code runs, and the temporary copy is removed.
    @Test func theCommandRunsOnlyAVerifiedCopy() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("cml-admin-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("CamLid.app")
        let macos = app.appendingPathComponent("Contents/MacOS")
        try fm.createDirectory(at: macos, withIntermediateDirectories: true)
        let marker = root.appendingPathComponent("ran")
        func write(_ body: String) throws {
            let exe = macos.appendingPathComponent("CamLid")
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: exe)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
            try Data(#"<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.camlid.CamLid</string><key>CFBundleExecutable</key><string>CamLid</string></dict></plist>"#.utf8)
                .write(to: app.appendingPathComponent("Contents/Info.plist"))
            #expect(run("/usr/bin/codesign", ["--force", "--sign", "-", app.path]).status == 0)
        }
        func run(_ tool: String, _ args: [String]) -> (status: Int32, output: String) {
            let process = Process(); process.executableURL = URL(fileURLWithPath: tool); process.arguments = args
            let pipe = Pipe(); process.standardOutput = pipe; process.standardError = pipe
            try? process.run(); let data = pipe.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }
        try write("echo \"$0 $1 $2\" > '\(marker.path)'")
        let designated = run("/usr/bin/codesign", ["-d", "-r-", app.path]).output
        let requirement = try #require(designated.components(separatedBy: "designated => ").last?.trimmingCharacters(in: .whitespacesAndNewlines))
        let command = try #require(HelperController.administratorCommand(appBundle: app.path, requirement: requirement, operation: "install"))

        let accepted = run("/bin/sh", ["-c", command])
        #expect(accepted.status == 0, "\(accepted.output)")
        let ran = try String(contentsOf: marker, encoding: .utf8)
        #expect(ran.contains("/private/var/tmp/camlid-admin.") && ran.contains("--helper-admin install"))   // the copy, not the original
        let copied = ran.components(separatedBy: "/CamLid.app/").first ?? ""
        #expect(!copied.isEmpty && !fm.fileExists(atPath: copied))   // the temporary folder is gone

        try fm.removeItem(at: marker)
        try write("echo tampered > '\(marker.path)'")   // replaced after the requirement was read: another code hash
        let refused = run("/bin/sh", ["-c", command])
        #expect(refused.status != 0 && refused.output.contains("helper-admin: signatureRefused"))
        #expect(!fm.fileExists(atPath: marker.path))
    }

    /// The requirement comes from the running process itself (here the test host, which carries some signature).
    @Test func theRunningProcessHasADesignatedRequirement() {
        #expect(HelperController.ownDesignatedRequirement()?.isEmpty == false)
    }

    @Test func adminEntryIgnoresOrdinaryLaunchesAndRejectsUnknownOperations() {
        #expect(HelperAdminCommand.runIfRequested(arguments: ["CamLid"]) == nil)
        #expect(HelperAdminCommand.runIfRequested(arguments: ["CamLid", "--helper-admin"]) == nil)
        #expect(HelperAdminCommand.runIfRequested(arguments: ["CamLid", "--helper-admin", "trust"]) == 2)
        #expect(HelperAdminCommand.runInspectIfRequested(arguments: ["CamLid"]) == nil)
    }

    @Test @MainActor func statusMapsToPlainStatesAndInstallRefreshesAfterTheAdminRun() async {
        let installed = Flag()
        let controller = HelperController(
            status: { installed.value ? .installed(loaded: true) : .notInstalled },
            runAdmin: { _ in installed.value = true; return HelperOperationResult(accepted: true, reason: "installed", detail: nil) })
        controller.refresh()
        await settle { controller.state == "notInstalled" }
        #expect(controller.state == "notInstalled")
        controller.install()
        #expect(controller.busy)
        await settle { !controller.busy && controller.state == "installed" }
        #expect(!controller.busy && controller.state == "installed")
    }

    /// 0.3–0.5.0 sent the translated word ("cài" in Vietnamese) as the operation, so root refused it before any prompt and
    /// the helper was never reinstalled from a Vietnamese interface.
    @Test @MainActor func theOperationNameIsNeverTranslated() async {
        final class Seen: @unchecked Sendable { let lock = NSLock(); var operations: [String] = [] }
        let seen = Seen()
        let controller = HelperController(status: { .installed(loaded: true) },
            runAdmin: { op in seen.lock.withLock { seen.operations.append(op) }; return HelperOperationResult(accepted: true, reason: "installed", detail: nil) })
        CamLanguage.$override.withValue(true) { controller.install() }
        await settle { !controller.busy }
        CamLanguage.$override.withValue(true) { controller.uninstall() }
        await settle { !controller.busy }
        #expect(seen.lock.withLock { seen.operations } == ["install", "uninstall"])
    }

    @Test @MainActor func aRefusedInstallShowsAPlainReason() async {
        let controller = HelperController(
            status: { .notInstalled },
            runAdmin: { _ in HelperOperationResult(accepted: false, reason: "cancelled", detail: nil) })
        controller.install()
        await settle { !controller.busy }
        #expect(controller.state == "notInstalled" && controller.message == "Cancelled.")
    }

    @Test @MainActor func anEarlierInstallsIdentityFileAloneReadsAsNotInstalled() async {
        let onlyPins = HelperController(status: { .partial(missing: ["helper", "daemonPlist", "recoveryPlist"]) },
                                        runAdmin: { _ in HelperOperationResult(accepted: false, reason: "cancelled", detail: nil) },
                                        keepAwakeApps: { [] })
        onlyPins.refresh()
        await settle { onlyPins.state != "unknown" }
        #expect(onlyPins.state == "notInstalled")
        let broken = HelperController(status: { .partial(missing: ["recoveryPlist"]) },
                                      runAdmin: { _ in HelperOperationResult(accepted: false, reason: "cancelled", detail: nil) },
                                      keepAwakeApps: { [] })
        broken.refresh()
        await settle { broken.state != "unknown" }
        #expect(broken.state == "partial")
    }

    /// Spec 038 D5: an installed helper older than this app's is still "installed" (closed lid works) but marked outdated,
    /// so Settings can say Low Power Mode while closed needs a reinstall.
    @Test @MainActor func anOlderInstalledHelperIsOutdatedButStillInstalled() async {
        func controller(_ version: Int?) async -> HelperController {
            let made = HelperController(status: { .installed(loaded: true) },
                                        runAdmin: { _ in HelperOperationResult(accepted: false, reason: "cancelled", detail: nil) },
                                        keepAwakeApps: { [] }, installedVersion: { version })
            made.refresh()
            await settle { made.state != "unknown" }
            return made
        }
        let older = await controller(PowerHelperVersion.current - 1)
        #expect(older.state == "installed" && older.outdated)
        #expect(await !controller(PowerHelperVersion.current).outdated)
        #expect(await !controller(nil).outdated)                                  // an ad-hoc pin is each exact build
    }

    @Test func theInstallersReasonIsReadFromTheAdministratorPromptError() {
        #expect(HelperController.reason(in: "0:120: execution error: helper-admin: labelInUse (1)") == "labelInUse")
        #expect(HelperController.reason(in: "helper-admin: installed\n") == "installed")
        #expect(HelperController.reason(in: "User canceled. (-128)") == nil)
    }

    /// Claude Code (and Orca) run `caffeinate` while they work; only one started outside an agent is "another
    /// keep-awake app".
    @Test func caffeinateStartedByAnAgentIsNotAnotherKeepAwakeApp() throws {
        let table: [Int32: (parent: Int32, name: String)] = [
            100: (90, "caffeinate"), 90: (80, "orca"),                       // Orca's own caffeinate
            200: (190, "caffeinate"), 190: (180, "claude"), 180: (1, "zsh"),
            300: (290, "caffeinate"), 290: (280, "zsh"), 280: (270, "login"), 270: (1, "ghostty"),
            400: (390, "caffeinate"), 390: (380, "a"), 380: (370, "b"), 370: (360, "c"), 360: (350, "d"), 350: (1, "claude")]
        #expect(HelperController.startedByAgent(100) { table[$0] })
        #expect(HelperController.startedByAgent(200) { table[$0] })
        #expect(!HelperController.startedByAgent(300) { table[$0] })
        #expect(!HelperController.startedByAgent(400) { table[$0] })      // beyond four ancestors
        // A real caffeinate started here (not by an agent) is found and counted.
        let plain = Process()
        plain.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate"); plain.arguments = ["-t", "20"]
        try plain.run(); defer { plain.terminate() }
        let end = ContinuousTime.now + 10
        var found = false
        while !found, ContinuousTime.now < end { found = HelperController.pids(named: "caffeinate").contains(plain.processIdentifier) }
        #expect(found)
    }
}
