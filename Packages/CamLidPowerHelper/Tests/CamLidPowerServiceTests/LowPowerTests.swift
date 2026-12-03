import Foundation
import Testing
import LidRecoveryJournal
@testable import CamLidPowerService

/// Spec 038 SC-001 and the helper half of SC-002: Low Power Mode while closed on battery.
final class FakeLowPower: LowPowerBackend {
    var on = false
    var writes: [Bool] = []
    var writeFails = false
    /// The journal entry at each write, to check the intent is recorded first.
    var journalAtWrite: [JournalEntry?] = []
    let store: FakeStore
    init(store: FakeStore) { self.store = store }
    func readBatteryLowPower() throws -> Bool { on }
    func setBatteryLowPower(_ value: Bool) throws {
        writes.append(value)
        journalAtWrite.append(store.record)
        if writeFails { throw PowerServiceFailure.backend }
        on = value
    }
}

final class LowPowerRig {
    let f = Fixture()
    let journal = FakeStore()
    lazy var backend = FakeLowPower(store: journal)
    var token: UUID?

    init(lidClosed: Bool = false, onAC: Bool = false) {
        f.safety = Self.reading(lidClosed: lidClosed, onAC: onAC)
        f.service.lowPower = LowPowerControl(backend: backend, store: journal, bootID: "boot-a")
    }

    static func reading(lidClosed: Bool, onAC: Bool) -> HelperSafety {
        HelperSafety(onAC: onAC, batteryPercent: 80, thermal: .nominal, consoleUID: 501, lidClosed: lidClosed,
                     externalDisplays: 0)
    }

    /// A battery lease asking for Low Power Mode, started with the lid open (the helper requires that).
    @discardableResult func acquire(lowPower: Bool = true) -> PowerReply {
        f.service.start()
        let reply = f.service.handle(PowerRequest(operation: .acquire, sequence: 1, sessionSeconds: 300,
                                                  batteryFloorPercent: 20, lowPowerWhileClosed: lowPower),
                                     owner: f.owner, uid: 501)
        token = reply.token
        return reply
    }

    func set(lidClosed: Bool, onAC: Bool = false) {
        f.safety = Self.reading(lidClosed: lidClosed, onAC: onAC)
        f.time += 1
        f.service.poll()
    }

    func release() -> PowerReply {
        f.service.handle(PowerRequest(operation: .release, token: token), owner: f.owner, uid: 501)
    }

    var owned: Bool { journal.record?.intent == .enableLidOverride }
}

@Suite struct LowPowerTests {
    static let custom = """
    Battery Power:
     Sleep On Power Button 1
     lowpowermode         0
     displaysleep         10
    AC Power:
     Sleep On Power Button 1
     lowpowermode         1
    """

    @Test func readsOnlyTheBatteryProfile() throws {
        #expect(try PMSetBackend.decodeBatteryLowPower(Data(Self.custom.utf8)) == false)
        let on = Self.custom.replacingOccurrences(of: "lowpowermode         0", with: "lowpowermode         1")
        #expect(try PMSetBackend.decodeBatteryLowPower(Data(on.utf8)) == true)
        // A Mac without the setting, or a value other than 0 and 1, is a failure, never "off".
        let missing = "Battery Power:\n displaysleep 10\nAC Power:\n lowpowermode 0\n"
        #expect(throws: PMSetFailure.invalidOutput) { try PMSetBackend.decodeBatteryLowPower(Data(missing.utf8)) }
        let odd = Self.custom.replacingOccurrences(of: "lowpowermode         0", with: "lowpowermode         2")
        #expect(throws: PMSetFailure.invalidOutput) { try PMSetBackend.decodeBatteryLowPower(Data(odd.utf8)) }
        #expect(PMSetCommand.batteryLowPowerOn.arguments == ["-b", "lowpowermode", "1"])
        #expect(PMSetCommand.batteryLowPowerOff.arguments == ["-b", "lowpowermode", "0"])
    }

    @Test func onWhileClosedOnBatteryOffWhenTheLidOpens() {
        let rig = LowPowerRig()
        #expect(rig.acquire().accepted && rig.backend.writes.isEmpty)   // lid open: nothing yet
        rig.set(lidClosed: true)
        #expect(rig.backend.on && rig.owned && rig.journal.record?.disposition == .acknowledged)
        // Journal before the write: the pending intent was durable when `pmset` ran.
        #expect(rig.backend.journalAtWrite.first??.intent == .enableLidOverride
                && rig.backend.journalAtWrite.first??.disposition == .pending)
        let renewed = rig.f.service.handle(PowerRequest(operation: .renew, token: rig.token, sequence: 2),
                                           owner: rig.f.owner, uid: 501)
        #expect(renewed.lowPower == "on")
        rig.set(lidClosed: false)
        #expect(!rig.backend.on && !rig.owned && rig.backend.writes == [true, false])
        #expect(rig.release().lowPower == "off")
    }

    @Test func theChargerAndTheEndOfTheLeasePutItBack() {
        let charger = LowPowerRig()
        charger.acquire()
        charger.set(lidClosed: true)
        charger.set(lidClosed: true, onAC: true)
        #expect(!charger.backend.on && !charger.owned)

        let released = LowPowerRig()
        released.acquire()
        released.set(lidClosed: true)
        #expect(released.release().lowPower == "off" && !released.backend.on && !released.owned)

        // The client stopped renewing: the lease lapses on the next poll and the value goes back.
        let lapsed = LowPowerRig()
        lapsed.acquire()
        lapsed.set(lidClosed: true)
        lapsed.f.time += PowerLeaseService.leaseSeconds
        lapsed.f.service.poll()
        #expect(lapsed.f.service.state == "restored" && !lapsed.backend.on && !lapsed.owned)
    }

    @Test func theUsersOwnChoiceIsLeftAlone() {
        let rig = LowPowerRig()
        rig.backend.on = true
        rig.acquire()
        rig.set(lidClosed: true)
        #expect(rig.backend.writes.isEmpty && !rig.owned)
        #expect(rig.release().lowPower == "off" && rig.backend.on && rig.backend.writes.isEmpty)
    }

    @Test func notAskedNotOnACAndNeverAStopReason() {
        let unasked = LowPowerRig()
        unasked.acquire(lowPower: false)
        unasked.set(lidClosed: true)
        #expect(unasked.backend.writes.isEmpty && unasked.f.service.state == "active")

        let charging = LowPowerRig(onAC: true)
        charging.acquire()
        charging.set(lidClosed: true, onAC: true)
        #expect(charging.backend.writes.isEmpty)

        // A renewal may turn it on mid-session; a failed write ends nothing.
        unasked.f.service.handle(PowerRequest(operation: .renew, token: unasked.token, sequence: 2, lowPowerWhileClosed: true),
                                 owner: unasked.f.owner, uid: 501)
        unasked.backend.writeFails = true
        unasked.set(lidClosed: true)
        #expect(unasked.f.service.state == "active" && !unasked.backend.on && !unasked.owned)
        unasked.set(lidClosed: true)
        #expect(unasked.backend.writes.filter { $0 }.count == 1)   // not retried every second
        #expect(unasked.release().lowPower == "unavailable")
    }

    @Test func aChangeBySomeoneElseIsLeftAloneAndReported() {
        let rig = LowPowerRig()
        rig.acquire()
        rig.set(lidClosed: true)
        rig.backend.on = false   // the user turned it off in Battery settings
        let reply = rig.release()
        #expect(reply.lowPower == "changedElsewhere" && rig.backend.writes == [true] && !rig.owned)
    }

    @Test func aStartAndTheRecoveryJobPutBackALeftoverValue() {
        // The helper died with Low Power Mode on: its next start puts it back.
        let rig = LowPowerRig()
        rig.acquire()
        rig.set(lidClosed: true)
        let restarted = Fixture()
        restarted.store.record = rig.f.store.record
        restarted.backend.disabled = rig.f.backend.disabled
        restarted.service.lowPower = LowPowerControl(backend: rig.backend, store: rig.journal, bootID: "boot-a")
        restarted.service.start()
        #expect(!rig.backend.on && !rig.owned)

        // The recovery job leaves it while a lease is live, and puts it back once none is.
        let live = LowPowerRig()
        live.acquire()
        live.set(lidClosed: true)
        let job = Fixture()
        job.store.record = live.f.store.record
        job.service.lowPower = LowPowerControl(backend: live.backend, store: live.journal, bootID: "boot-a")
        #expect(job.service.recoverOrphanedPolicy(graceSeconds: 10) == .leaseStillValid && live.backend.on)

        let idle = Fixture()
        idle.service.lowPower = LowPowerControl(backend: live.backend, store: live.journal, bootID: "boot-a")
        #expect(idle.service.recoverOrphanedPolicy(graceSeconds: 10) == .nothingToRecover)
        #expect(!live.backend.on && !live.owned)
    }
}
