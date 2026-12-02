import Foundation
import Testing
import LidRecoveryJournal
@testable import CamLidPowerService

final class FakeBackend: SleepOverrideBackend {
    var disabled = false
    var writes: [Bool] = []
    var writeFails = false
    var readFails = false
    var afterWrite: (() -> Void)?
    func readDisabled() throws -> Bool {
        if readFails { throw PowerServiceFailure.backend }
        return disabled
    }
    func setDisabled(_ value: Bool) throws {
        writes.append(value)
        if writeFails { throw PowerServiceFailure.backend }
        disabled = value
        afterWrite?()
    }
}

final class FakeStore: PowerIntentStore {
    var record: JournalEntry?
    var commits = 0
    var failAt: Int?
    var loadFails = false
    var afterCommit: (() -> Void)?
    var busyCommits = 0
    func load() throws -> JournalEntry? {
        if loadFails { throw PowerServiceFailure.journal }
        return record
    }
    var beforeCommit: (() -> Void)?
    func commit(_ entry: JournalEntry, replacing revision: UInt64?) throws {
        if let hook = beforeCommit { beforeCommit = nil; hook() }
        if busyCommits > 0 { busyCommits -= 1; throw JournalFailure.busy }
        commits += 1
        if failAt == commits { throw PowerServiceFailure.journal }
        guard record?.revision == revision else { throw JournalFailure.revisionConflict }
        record = entry
        afterCommit?()
    }
}

final class Fixture {
    let backend = FakeBackend()
    let store = FakeStore()
    let owner = UUID()
    var time = 100.0
    var safetyDelay = 0.0
    var safety =  HelperSafety(onAC: true, batteryPercent: 80, thermal: .nominal, consoleUID: 501,
                              lidClosed: false, externalDisplays: 0)
    /// Set to offer Strict (ADR 0003) with fake kernel calls.
    var clamshell: FakeClamshellCalls?
    lazy var service = makeService()
    func makeService(bootID: String = "boot-a") -> PowerLeaseService {
        PowerLeaseService(backend: backend, store: store, bootID: bootID,
                          clock: { self.time }, safety: {
                              self.time += self.safetyDelay
                              return self.safety
                          },
                          strict: clamshell.map { ClamshellBitMechanism(calls: $0.calls, foreignPolicy: { .clear }) })
    }
    func acquire(seconds: Int = 300) -> PowerReply {
        service.start()
        return service.handle(PowerRequest(operation: .acquire, sequence: 1, sessionSeconds: seconds),
                              owner: owner, uid: 501)
    }
}

@Suite struct PowerServiceTests {
    /// Battery sessions (owner decision 2026-11-01, both mechanisms): only when the client names a floor, and only
    /// while the battery stays at or above it; the helper stops on its own below it.
    @Test func batteryPowerNeedsAFloorAndStopsBelowIt() throws {
        func onBattery(_ percent: Double) -> HelperSafety {
            HelperSafety(onAC: false, batteryPercent: percent, thermal: .nominal, consoleUID: 501, lidClosed: false, externalDisplays: 0)
        }
        let noFloor = Fixture(); noFloor.safety = onBattery(80)
        #expect(noFloor.acquire().reason == "notCharging" && noFloor.backend.writes.isEmpty)

        let f = Fixture(); f.safety = onBattery(80)
        f.service.start()
        let held = f.service.handle(PowerRequest(operation: .acquire, sequence: 1, sessionSeconds: 300, batteryFloorPercent: 20),
                                    owner: f.owner, uid: 501)
        #expect(held.accepted && f.backend.disabled)
        f.time += 10
        #expect(f.service.handle(PowerRequest(operation: .renew, token: held.token, sequence: 2), owner: f.owner, uid: 501).accepted)
        f.safety = onBattery(19)
        f.service.poll()
        #expect(f.service.reason == "batteryFloor" && f.backend.disabled == false)

        let low = Fixture(); low.safety = onBattery(30)
        low.service.start()
        #expect(low.service.handle(PowerRequest(operation: .acquire, sequence: 1, sessionSeconds: 300, batteryFloorPercent: 40),
                                   owner: low.owner, uid: 501).reason == "batteryFloor")
        for floor in [5, 60] {
            let bad = Fixture(); bad.service.start()
            #expect(bad.service.handle(PowerRequest(operation: .acquire, sequence: 1, sessionSeconds: 300, batteryFloorPercent: floor),
                                       owner: bad.owner, uid: 501).reason == "invalidRequest")
        }
    }

    /// A full or read-only disk must not keep the Mac awake: the restore clears the policy even when the journal
    /// cannot record it, and the next start acknowledges the restore it finds.
    @Test func aRestoreWhoseJournalWriteFailsStillClearsTheSetting() throws {
        let f = Fixture()
        let started = f.acquire()
        #expect(f.backend.disabled)
        f.store.failAt = f.store.commits + 1                       // the pending-restore record
        let stopped = f.service.handle(PowerRequest(operation: .release, token: started.token), owner: f.owner, uid: 501)
        #expect(!stopped.accepted && f.service.state == "recoveryRequired")
        #expect(f.backend.disabled == false)
        let restarted = f.makeService()
        restarted.start()
        #expect(restarted.state == "restored")
    }

    /// 2026-10-31 14:29: a release met the recovery job's journal lock (`busy`), failed, and the helper refused every
    /// session until restart although the recovery job restored 45 s later.
    @Test func aBusyJournalIsRetriedNotAFailedRelease() throws {
        let f = Fixture()
        let started = f.acquire()
        f.store.busyCommits = 3
        let stopped = f.service.handle(PowerRequest(operation: .release, token: started.token), owner: f.owner, uid: 501)
        #expect(stopped.accepted && stopped.state == "restored")
        #expect(f.backend.disabled == false)
    }

    @Test func aHelperStuckAfterAFailedRestoreAdoptsTheRecoveryJobsRestore() throws {
        let f = Fixture()
        let started = f.acquire()
        f.store.busyCommits = 100
        let failed = f.service.handle(PowerRequest(operation: .release, token: started.token), owner: f.owner, uid: 501)
        #expect(!failed.accepted && failed.state == "recoveryRequired")
        // The recovery job restores and journals it.
        f.store.busyCommits = 0
        f.backend.disabled = false
        let record = try #require(f.store.record)
        f.store.record = JournalEntry(revision: record.revision + 1, sessionID: record.sessionID,
            ownerIdentity: record.ownerIdentity, bootID: record.bootID, generation: record.generation,
            operationID: UUID().uuidString, intent: .restoreLidPolicy, disposition: .acknowledged,
            continuousDeadlineNanos: record.continuousDeadlineNanos)
        f.service.poll()
        let again = f.acquire()
        #expect(again.accepted && again.state == "active")
    }

    /// Trial 8: a restore with the lid closed must sleep the Mac, whoever caused it; never with an external display,
    /// on shutdown, or when another app owns the override.
    @Test(arguments: [("release", true, 0, true), ("disconnect", true, 0, true), ("release", false, 0, false),
                      ("release", true, 1, false), ("shutdown", true, 0, false)])
    func aClosedLidRestoreSleepsTheMac(_ cause: String, _ closed: Bool, _ displays: Int, _ sleeps: Bool) throws {
        let f = Fixture()
        var requested = 0
        f.service.sleepSystem = { requested += 1 }
        let started = f.acquire()
        f.safety = HelperSafety(onAC: true, batteryPercent: 80, thermal: .nominal, consoleUID: 501,
                                lidClosed: closed, externalDisplays: displays)
        switch cause {
        case "release": _ = f.service.handle(PowerRequest(operation: .release, token: started.token), owner: f.owner, uid: 501)
        case "disconnect": f.service.disconnected(owner: f.owner)
        default: f.service.shutdown()
        }
        #expect(f.backend.disabled == false)
        #expect(requested == (sleeps ? 1 : 0))
    }

    @Test func startsAndRestoresAfterStop() throws {
        let f = Fixture()
        let started = f.acquire()
        #expect(started.accepted && started.state == "active")
        #expect(started.qualifiedClosedLidProtection == false)
        #expect(f.store.record?.disposition == .acknowledged)
        let stopped = f.service.handle(PowerRequest(operation: .release, token: started.token), owner: f.owner, uid: 501)
        #expect(stopped.accepted && stopped.state == "restored")
        #expect(f.backend.writes == [true, false])
        #expect(f.store.record?.intent == .restoreLidPolicy)
    }

    @Test func heartbeatExpiryUsesContinuousDeadline() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.time = 130
        f.service.poll()
        #expect(f.backend.writes == [true, false])
        #expect(f.service.reason == "heartbeatExpired")
    }

    @Test func renewalCannotExtendSessionCapOrReviveExpiredLease() {
        let f = Fixture()
        let lease = f.acquire(seconds: 45)
        f.time = 120
        let renewed = f.service.handle(PowerRequest(operation: .renew, token: lease.token, sequence: 2), owner: f.owner, uid: 501)
        #expect(renewed.leaseRemainingSeconds == 25)
        f.time = 145
        let late = f.service.handle(PowerRequest(operation: .renew, token: lease.token, sequence: 3), owner: f.owner, uid: 501)
        #expect(!late.accepted)
        #expect(f.backend.writes == [true, false])
        #expect(f.service.reason == "sessionExpired")
    }

    @Test func staleOwnerTokenSequenceAndCrossUserRefused() {
        let f = Fixture()
        let lease = f.acquire()
        for (owner, uid, token, sequence) in [
            (UUID(), UInt32(501), lease.token, UInt64(2)),
            (f.owner, UInt32(502), lease.token, UInt64(2)),
            (f.owner, UInt32(501), UUID(), UInt64(2)),
            (f.owner, UInt32(501), lease.token, UInt64(1)),
        ] {
            #expect(!f.service.handle(PowerRequest(operation: .renew, token: token, sequence: sequence), owner: owner, uid: uid).accepted)
        }
        f.service.disconnected(owner: UUID())
        #expect(f.backend.writes == [true])
        f.service.disconnected(owner: f.owner)
        #expect(f.backend.writes == [true, false])
    }

    @Test func preexistingOverrideIsNeverAdoptedOrCleared() {
        let f = Fixture()
        f.backend.disabled = true
        #expect(f.acquire().reason == "preexistingOverride")
        f.service.shutdown()
        #expect(f.backend.writes.isEmpty)
        #expect(f.store.record == nil)
    }

    @Test func invalidRequestsAndUnsafeAdmissionNeverWrite() {
        for seconds in [0, -1, PowerLeaseService.maximumSessionSeconds + 1] {
            let f = Fixture()
            #expect(!f.acquire(seconds: seconds).accepted)
            #expect(f.backend.writes.isEmpty)
        }
        let readings: [(HelperSafety, String)] = [
            (.init(onAC: false, batteryPercent: 80, thermal: .nominal, consoleUID: 501, lidClosed: false, externalDisplays: 0), "notCharging"),
            (.init(onAC: true, batteryPercent: nil, thermal: .nominal, consoleUID: 501, lidClosed: false, externalDisplays: 0), "batteryUnknown"),
            (.init(onAC: true, batteryPercent: .nan, thermal: .nominal, consoleUID: 501, lidClosed: false, externalDisplays: 0), "batteryUnknown"),
            (.init(onAC: true, batteryPercent: 19, thermal: .nominal, consoleUID: 501, lidClosed: false, externalDisplays: 0), "batteryFloor"),
            (.init(onAC: true, batteryPercent: 80, thermal: .critical, consoleUID: 501, lidClosed: false, externalDisplays: 0), "thermalCritical"),
            (.init(onAC: true, batteryPercent: 80, thermal: .nominal, consoleUID: 502, lidClosed: false, externalDisplays: 0), "consoleUserChanged"),
            (.init(onAC: true, batteryPercent: 80, thermal: .nominal, consoleUID: 501, lidClosed: nil, externalDisplays: 0), "lidUnknown"),
            (.init(onAC: true, batteryPercent: 80, thermal: .nominal, consoleUID: 501, lidClosed: true, externalDisplays: 0), "lidClosedAtStart"),
            (.init(onAC: true, batteryPercent: 80, thermal: .nominal, consoleUID: 501, lidClosed: false, externalDisplays: 1), "externalDisplayConnected"),
        ]
        for (reading, expected) in readings {
            let f = Fixture()
            f.safety = reading
            #expect(f.acquire().reason == expected)
            #expect(f.backend.writes.isEmpty)
        }
    }

    @Test func closedLidCanContinueButACLossStops() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.safety = .init(onAC: true, batteryPercent: 80, thermal: .nominal, consoleUID: 501, lidClosed: true, externalDisplays: 0)
        f.service.poll()
        #expect(f.service.state == "active")
        f.safety = .init(onAC: false, batteryPercent: 80, thermal: .nominal, consoleUID: 501, lidClosed: true, externalDisplays: 0)
        f.service.poll()
        #expect(f.backend.writes == [true, false])
        #expect(f.service.reason == "notCharging")
    }

    @Test func journalMustPrecedeEnableAndLateCommitCannotEnable() {
        let f = Fixture()
        f.store.failAt = 1
        #expect(!f.acquire().accepted)
        #expect(f.backend.writes.isEmpty)
        let slow = Fixture()
        slow.store.afterCommit = { slow.time = 131 }
        #expect(!slow.acquire().accepted)
        #expect(slow.backend.writes.isEmpty)
    }

    @Test func knownSuccessfulEnableRollsBackAfterAckFailure() {
        let f = Fixture()
        f.store.failAt = 2
        #expect(!f.acquire().accepted)
        #expect(f.backend.writes == [true, false])
        #expect(f.service.state == "restored")
    }

    @Test func failedEnableAndInterruptedRestoreRemainUncertainOnRestart() {
        let f = Fixture()
        f.backend.writeFails = true
        #expect(!f.acquire().accepted)
        #expect(f.store.record?.disposition == .pending)
        f.backend.writeFails = false
        f.backend.disabled = true
        let replacement = f.makeService()
        replacement.start()
        #expect(replacement.state == "recoveryRequired")
        #expect(f.backend.writes == [true])
    }

    @Test func acknowledgedEnableCanRestoreOnSameBootHelperRestart() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        let replacement = f.makeService()
        replacement.start()
        #expect(replacement.state == "restored")
        #expect(f.backend.writes == [true, false])
    }

    /// S3 Standard (2026-11-03): the helper was killed under a session with the lid closed; its replacement restored
    /// the setting but did not sleep the Mac, which stayed awake in the bag. After a boot there is nothing to sleep.
    @Test(arguments: [("boot-a", 1), ("boot-b", 0)])
    func aRestartedHelperSleepsAClosedMacOnlyInTheSameBoot(_ boot: String, _ sleeps: Int) {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.safety = HelperSafety(onAC: true, batteryPercent: 80, thermal: .nominal, consoleUID: 501,
                                lidClosed: true, externalDisplays: 0)
        var requested = 0
        let replacement = f.makeService(bootID: boot)
        replacement.sleepSystem = { requested += 1 }
        replacement.start()
        #expect(replacement.state == "restored" && f.backend.disabled == false)
        #expect(requested == sleeps)
    }

    @Test func otherBootRestoresAcknowledgedOverrideForPersistentGlobalPolicy() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        let replacement = f.makeService(bootID: "boot-b")
        replacement.start()
        #expect(replacement.state == "restored")
        #expect(f.backend.disabled == false)
        #expect(f.backend.writes == [true, false])
    }

    @Test func otherBootNeverClearsAnUncertainEnable() {
        let f = Fixture()
        f.backend.writeFails = true
        #expect(!f.acquire().accepted)
        f.backend.writeFails = false
        f.backend.disabled = true
        let replacement = f.makeService(bootID: "boot-b")
        replacement.start()
        #expect(replacement.state == "recoveryRequired")
        #expect(f.backend.writes == [true])
    }

    @Test func otherBootWithPolicyAlreadyClearAcknowledgesWithoutWriting() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.backend.disabled = false
        let replacement = f.makeService(bootID: "boot-b")
        replacement.start()
        #expect(replacement.state == "restored")
        #expect(f.backend.writes == [true])
    }

    @Test func restartAfterLeaseExpiryRestoresBeforeAcceptingNewWork() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.time += 3600
        let replacement = f.makeService()
        replacement.start()
        #expect(replacement.state == "restored")
        #expect(f.backend.disabled == false)
    }

    @Test func restoreFailurePreventsNewProtection() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.backend.writeFails = true
        f.service.shutdown()
        #expect(f.service.state == "recoveryRequired")
        #expect(!f.acquire().accepted)
    }

    @Test func uncertainRestoreNeverDispatchesAgainOnDisconnectOrShutdown() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.backend.writeFails = true
        f.service.shutdown()
        f.service.disconnected(owner: f.owner)
        f.service.shutdown()
        #expect(f.backend.writes == [true, false])
        #expect(f.service.state == "recoveryRequired")
    }

    @Test func unsupportedProtocolStillEnforcesAnExpiredLease() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.time = 130
        var request = PowerRequest(operation: .inspect)
        request.version = 2
        let result = f.service.handle(request, owner: f.owner, uid: 501)
        #expect(!result.accepted && result.reason == "unsupportedProtocol")
        #expect(result.state == "restored")
        #expect(f.backend.writes == [true, false])
    }

    @Test func malformedPacketsStillEnforceAnExpiredLease() async {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.time = 130
        let runtime = PowerHelperRuntime(service: f.service)
        runtime.start()
        let response: Data = await withCheckedContinuation { continuation in
            runtime.perform(Data(repeating: 0, count: 5000), owner: f.owner, uid: 501) {
                continuation.resume(returning: $0)
            }
        }
        let result = try? JSONDecoder().decode(PowerReply.self, from: response)
        #expect(result?.accepted == false && result?.reason == "invalidRequest")
        #expect(result?.state == "restored" && result?.mutationAttempted == true)
        #expect(f.backend.writes == [true, false])
        await withCheckedContinuation { continuation in runtime.shutdown { continuation.resume() } }
    }

    @Test func clockRegressionTriggersRestoration() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.time = 99
        f.service.poll()
        #expect(f.backend.writes == [true, false])
        #expect(f.service.reason == "monitorFailed")
    }

    @Test func slowEnableIsRestoredRatherThanAcknowledgedActive() {
        let f = Fixture()
        f.backend.afterWrite = { f.time = 150 }
        #expect(!f.acquire().accepted)
        #expect(f.backend.writes == [true, false])
    }

    @Test func slowSafetyReadCannotAdmitOrExtendAHealthyLease() {
        let f = Fixture()
        f.safetyDelay = 1.1
        #expect(f.acquire().reason == "safetyReadSlow")
        #expect(f.backend.writes.isEmpty)
        let active = Fixture()
        #expect(active.acquire().accepted)
        active.time = 129.5
        active.safetyDelay = 1.1
        active.service.poll()
        #expect(active.backend.writes == [true, false])
        #expect(active.service.reason == "heartbeatExpired")
    }

    @Test func durableJournalReopensAndDrivesSameBootRecovery() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try DurableRecoveryJournal(directory: directory)
        let f = Fixture()
        let original = PowerLeaseService(backend: f.backend, store: store, bootID: "boot-a",
            clock: { f.time }, safety: { f.safety })
        original.start()
        let lease = original.handle(PowerRequest(operation: .acquire, sequence: 1, sessionSeconds: 300), owner: f.owner, uid: 501)
        #expect(lease.accepted)
        let reopened = try DurableRecoveryJournal(directory: directory)
        let replacement = PowerLeaseService(backend: f.backend, store: reopened, bootID: "boot-a",
            clock: { f.time }, safety: { f.safety })
        replacement.start()
        #expect(replacement.state == "restored")
        #expect(try reopened.load()?.intent == .restoreLidPolicy)
        #expect(f.backend.writes == [true, false])
    }

    @Test func externalClearRevokesWithoutReasserting() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.backend.disabled = false
        f.service.poll()
        #expect(f.service.state == "restored")
        #expect(f.service.reason == "overrideChanged")
        // The restore writes the default (0) once and never reasserts 1.
        #expect(f.backend.writes == [true, false])
    }

    @Test func sameValueForeignWriteRemainsIndistinguishable() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        // Counterexample: another writer sets the same bit. No ownership token exists.
        f.backend.disabled = true
        let replacement = f.makeService()
        replacement.start()
        #expect(f.backend.writes == [true, false])
        #expect(!f.backend.disabled)
        // This documents loss of indistinguishable foreign intent, NOT a safety pass.
    }

    @Test func helperFailureDoesNotManufactureOSExpiry() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.time = 500
        // No executing poller: underlying global override remains enabled.
        #expect(f.backend.disabled)
        #expect(f.store.record?.intent == .enableLidOverride)
        #expect(f.backend.writes == [true])
    }
}

@Suite struct PMSetBackendTests {
    @Test func parsesOnlyOneExplicitBinaryGlobalValue() throws {
        #expect(try !PMSetBackend.decodeDisabled(Data("System-wide power settings:\n SleepDisabled\t0\nCurrently in use:\n sleep 1\n".utf8)))
        #expect(try PMSetBackend.decodeDisabled(Data("SleepDisabled 1\n".utf8)))
        for text in ["", "SleepDisabled 2", "SleepDisabled 0 extra", "SleepDisabled 0\nSleepDisabled 1", "SleepDisabled\0 0"] {
            #expect(throws: PMSetFailure.self) { try PMSetBackend.decodeDisabled(Data(text.utf8)) }
        }
        #expect(throws: PMSetFailure.self) { try PMSetBackend.decodeDisabled(Data([0xff])) }
    }

    @Test func nativeAdapterAllowsOnlyFixedCommandsAndChecksExit() throws {
        var commands: [PMSetCommand] = []
        let backend = PMSetBackend { command in
            commands.append(command)
            return PMSetResult(status: 0, output: Data("SleepDisabled 0\n".utf8))
        }
        #expect(try !backend.readDisabled())
        try backend.setDisabled(true)
        try backend.setDisabled(false)
        #expect(commands == [.inspect, .enable, .disable])
        #expect(PMSetCommand.enable.arguments == ["-a", "disablesleep", "1"])
        #expect(PMSetCommand.disable.arguments == ["-a", "disablesleep", "0"])
        let failed = PMSetBackend { _ in PMSetResult(status: 1, output: Data()) }
        #expect(throws: PMSetFailure.exit(1)) { try failed.setDisabled(true) }
    }

    /// Spec 033: the registry is the read-back; `pmset -g` is not run; a lagging registry is waited for, bounded.
    @Test func registryReadBackReplacesPMSetTextAndWaitsForTheWrite() throws {
        var commands: [PMSetCommand] = []
        var registry = false
        var readsUntilApplied = 3
        let backend = PMSetBackend(execute: { command in
            commands.append(command)
            if command == .enable { readsUntilApplied = 3 }
            return PMSetResult(status: 0, output: Data())
        }, read: {
            if readsUntilApplied > 0 { readsUntilApplied -= 1 } else { registry = true }
            return registry
        })
        var waits = 0
        backend.settle = { waits += 1 }
        try backend.setDisabled(true)
        #expect(try backend.readDisabled())
        #expect(commands == [.enable])
        #expect(waits == 3)

        struct Missing: Error {}
        let missing = PMSetBackend(execute: { _ in PMSetResult(status: 0, output: Data()) }, read: { throw Missing() })
        missing.settle = {}
        #expect(throws: Missing.self) { try missing.readDisabled() }
        try missing.setDisabled(true)   // the write succeeds; only the caller's read-back fails, closed

        var never = 0
        let stuck = PMSetBackend(execute: { _ in PMSetResult(status: 0, output: Data()) }, read: { false })
        stuck.settle = { never += 1 }
        try stuck.setDisabled(true)
        #expect(never == PMSetBackend.settleSteps)
        #expect(try !stuck.readDisabled())
    }
}

@Suite struct HelperLaunchModeTests {
    @Test func acceptsOnlyOneExplicitKnownArgument() {
        #expect(HelperLaunchMode(arguments: ["--standard-v1"]) == .standard)
        #expect(HelperLaunchMode(arguments: ["--lid-specific-v1"]) == .lidSpecific)
        #expect(HelperLaunchMode(arguments: ["--lid-specific-best-effort-v1"]) == .bestEffortLid)
        #expect(HelperLaunchMode(arguments: ["--recover-v1"]) == .recovery)
    }

    @Test func refusesMissingUnknownOrExtraArguments() {
        #expect(HelperLaunchMode(arguments: []) == nil)
        #expect(HelperLaunchMode(arguments: ["--standard"]) == nil)
        #expect(HelperLaunchMode(arguments: ["--standard-v1", "--lid-specific-v1"]) == nil)
        #expect(HelperLaunchMode(arguments: ["--version"]) == nil)
    }
}

@Suite struct IndependentRecoveryTests {
    private func acquired() -> Fixture {
        let f = Fixture()
        #expect(f.acquire().accepted)   // lease deadline = 100 + 30
        return f
    }

    @Test func doesNothingWhileTheLeaseIsValidOrWithinGrace() {
        let f = acquired()
        f.time = 120
        #expect(f.makeService().recoverOrphanedPolicy(graceSeconds: 10) == .leaseStillValid)
        f.time = 139
        #expect(f.makeService().recoverOrphanedPolicy(graceSeconds: 10) == .leaseStillValid)
        #expect(f.backend.disabled && f.backend.writes == [true])
    }

    @Test func restoresAfterDeadlinePlusGraceWhileTheHelperIsHung() {
        let f = acquired()
        f.time = 141   // the hung helper never polls; another process recovers
        #expect(f.makeService().recoverOrphanedPolicy(graceSeconds: 10) == .restored)
        #expect(!f.backend.disabled)
        #expect(f.backend.writes == [true, false])
        #expect(f.store.record?.intent == .restoreLidPolicy && f.store.record?.disposition == .acknowledged)
    }

    @Test func restoresARecordFromAnotherBoot() {
        let f = acquired()
        #expect(f.makeService(bootID: "boot-b").recoverOrphanedPolicy(graceSeconds: 10) == .restored)
        #expect(!f.backend.disabled)
    }

    @Test func acknowledgesWithoutWritingWhenThePolicyIsAlreadyClear() {
        let f = acquired()
        f.backend.disabled = false
        f.time = 200
        #expect(f.makeService().recoverOrphanedPolicy(graceSeconds: 10) == .restored)
        #expect(f.backend.writes == [true])
    }

    @Test func leavesUncertainOrAbsentRecordsAlone() {
        let empty = Fixture()
        #expect(empty.makeService().recoverOrphanedPolicy(graceSeconds: 10) == .nothingToRecover)
        let f = Fixture()
        f.backend.writeFails = true
        #expect(!f.acquire().accepted)
        f.backend.writeFails = false
        f.backend.disabled = true
        f.time = 500
        #expect(f.makeService().recoverOrphanedPolicy(graceSeconds: 10) == .nothingToRecover)
        #expect(f.backend.writes == [true])
    }

    @Test func aRacingJournalWriterMakesRecoveryFailInsteadOfOverwriting() {
        let f = acquired()
        f.time = 200
        f.store.failAt = f.store.commits + 1
        let outcome = f.makeService().recoverOrphanedPolicy(graceSeconds: 10)
        guard case .failed = outcome else { Issue.record("expected failure, got \(outcome)"); return }
        #expect(f.store.record?.intent == .enableLidOverride)
    }

    @Test func aSecondRecoveryAfterSuccessIsANoOp() {
        let f = acquired()
        f.time = 200
        #expect(f.makeService().recoverOrphanedPolicy(graceSeconds: 10) == .restored)
        #expect(f.makeService().recoverOrphanedPolicy(graceSeconds: 10) == .nothingToRecover)
        #expect(f.backend.writes == [true, false])
    }
}

@Suite struct SessionIsolationTests {
    @Test func aSecondClientIsRefusedWhileALeaseIsActive() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        let second = f.service.handle(PowerRequest(operation: .acquire, sequence: 1, sessionSeconds: 60),
                                      owner: UUID(), uid: 501)
        #expect(!second.accepted)
        #expect(f.backend.writes == [true])
    }

    @Test func anUnreadableJournalBlocksNewSessionsWithoutWriting() {
        let f = Fixture()
        f.store.loadFails = true
        #expect(!f.acquire().accepted)
        #expect(f.service.state == "recoveryRequired")
        #expect(f.backend.writes.isEmpty)
    }
}

/// G2 trial 7: shutdown interrupted the restore, the journal kept `restoreLidPolicy / pending`, and after boot
/// `SleepDisabled` stayed 1 because the helper treated it as an uncertain mutation.
@Suite struct InterruptedRestoreTests {
    private func interrupted() -> Fixture {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.backend.writeFails = true
        f.service.shutdown()                       // restore journals `pending`, then the write fails
        f.backend.writeFails = false
        #expect(f.store.record?.intent == .restoreLidPolicy && f.store.record?.disposition == .pending)
        #expect(f.backend.disabled)
        return f
    }

    @Test func theNextBootFinishesTheRestore() {
        let f = interrupted()
        let next = f.makeService(bootID: "boot-b")
        next.start()
        #expect(next.state == "restored")
        #expect(!f.backend.disabled)
        #expect(f.store.record?.intent == .restoreLidPolicy && f.store.record?.disposition == .acknowledged)
    }

    @Test func theRecoveryJobFinishesItToo() {
        let f = interrupted()
        #expect(f.makeService(bootID: "boot-b").recoverOrphanedPolicy(graceSeconds: 10) == .restored)
        #expect(!f.backend.disabled)
    }

    @Test func anAlreadyClearPolicyIsOnlyAcknowledged() {
        let f = interrupted()
        f.backend.disabled = false
        let writes = f.backend.writes
        let next = f.makeService(bootID: "boot-b")
        next.start()
        #expect(next.state == "restored" && f.backend.writes == writes)
    }
}

/// A helper and the recovery job can both try to finish the same restore; the one that commits second must take the
/// first one's result instead of reporting a failure (G2 trial 5 resume, and the reinstall after trial 7).
@Suite struct ConcurrentRestoreTests {
    @Test func startAdoptsARestoreTheRecoveryJobFinishedFirst() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.backend.writeFails = true
        f.service.shutdown()                                   // interrupted restore: journal `restoreLidPolicy / pending`
        f.backend.writeFails = false
        let helper = f.makeService(bootID: "boot-b")
        f.store.beforeCommit = { _ = f.makeService(bootID: "boot-b").recoverOrphanedPolicy(graceSeconds: 10) }
        helper.start()
        #expect(helper.state == "restored")
        #expect(!f.backend.disabled)
    }

    @Test func aHelperResumingFromAHangAdoptsTheRecoveryJobsRestore() {
        let f = Fixture()
        #expect(f.acquire().accepted)                          // lease deadline 130
        f.time = 141
        #expect(f.makeService().recoverOrphanedPolicy(graceSeconds: 10) == .restored)
        f.time = 150
        f.service.poll()                                       // the hung helper wakes with a stale journal revision
        #expect(f.service.state == "restored")
        #expect(!f.backend.disabled)
    }

    @Test func aConflictWithoutAFinishedRestoreStillFails() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.store.beforeCommit = { f.store.record = f.store.record.map {
            JournalEntry(revision: $0.revision + 1, sessionID: $0.sessionID, ownerIdentity: $0.ownerIdentity, bootID: $0.bootID,
                         generation: $0.generation, operationID: "other", intent: .enableLidOverride, disposition: .acknowledged,
                         continuousDeadlineNanos: $0.continuousDeadlineNanos)
        } }
        f.service.shutdown()
        #expect(f.service.state == "recoveryRequired")
    }
}

/// G2 trial 7 rerun: `pmset -g` failed during shutdown (`invalidOutput`) and blocked the write, and the next boot's
/// pending restore kept a deadline from the previous boot's clock, so the recovery job waited instead of acting.
@Suite struct ShutdownAndBootRestoreTests {
    @Test func aFailingReadDoesNotStopTheRestoreWrite() {
        let f = Fixture()
        #expect(f.acquire().accepted)
        f.backend.readFails = true
        f.service.shutdown()
        #expect(f.backend.writes == [true, false])
        #expect(!f.backend.disabled)
    }

    @Test func theRecoveryJobFinishesAPendingRestoreWhateverItsCopiedDeadline() {
        let f = Fixture()
        #expect(f.acquire(seconds: 3_600).accepted)            // lease deadline 130
        f.backend.writeFails = true
        f.service.shutdown()                                   // journal: restoreLidPolicy / pending, deadline 130
        f.backend.writeFails = false
        f.time = 101                                           // well before the copied deadline, same boot id
        #expect(f.makeService().recoverOrphanedPolicy(graceSeconds: 10) == .restored)
        #expect(!f.backend.disabled)
    }

    @Test func aFailedStartAsksTheHostToRestart() {
        let f = Fixture()
        f.store.loadFails = true
        let called = DispatchSemaphore(value: 0)
        let runtime = PowerHelperRuntime(service: f.service, onStartupFailure: { called.signal() })
        runtime.start()
        #expect(called.wait(timeout: .now() + 15) == .success)
    }
}
