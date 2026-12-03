import Foundation
import LidRecoveryJournal

/// The battery-profile Low Power Mode (`pmset -b lowpowermode`). Exact values only; the AC profile is never touched.
public protocol LowPowerBackend: AnyObject {
    func readBatteryLowPower() throws -> Bool
    func setBatteryLowPower(_ on: Bool) throws
}

/// Spec 038, ADR 0008: Low Power Mode on while a lease holds a closed Mac on battery, and only when it was off. Which
/// value CamLid wrote lives in a journal of its own, so every end of a lease, the next helper start and the recovery
/// job put back only a value CamLid wrote. In that journal `enableLidOverride` means "CamLid set it to 1" and
/// `restoreLidPolicy` means "put back". Confined to the helper's serial queue, like `PowerLeaseService`.
public final class LowPowerControl {
    /// What the app is told in `PowerReply.lowPower`.
    public enum Report: String, Sendable {
        /// CamLid turned it on and holds it.
        case on
        /// Not on because of CamLid.
        case off
        /// The user had it on already; CamLid leaves it alone.
        case userOn
        /// CamLid turned it on and found it off when putting it back: someone else changed it. Kept for this lease.
        case changedElsewhere
        /// Reading or writing it failed (or this Mac has no such setting); not retried for this lease.
        case unavailable
    }

    private let backend: any LowPowerBackend
    private let store: any PowerIntentStore
    private let bootID: String
    public private(set) var report = Report.off
    public var log: (String) -> Void = { _ in }

    public init(backend: any LowPowerBackend, store: any PowerIntentStore, bootID: String) {
        self.backend = backend
        self.store = store
        self.bootID = bootID
    }

    /// A new lease starts from what the Mac shows, not the last lease's report.
    func begin() { report = .off }

    /// One step while a lease is active. `want`: the client asked for it, the lid is closed and the Mac is on battery.
    func drive(want: Bool) {
        switch (want, report) {
        case (true, .off): apply()
        case (false, .on): putBack()
        case (false, .userOn): report = .off   // the next closing reads it again
        default: break
        }
    }

    /// The lease ended (any reason): put back a value CamLid wrote. The report stays for the final reply.
    func end() {
        if report == .userOn { report = .off }
        putBack()
    }

    /// No lease is live (helper start, recovery job): put back whatever an earlier run left written.
    func recover() {
        do {
            if try restore() == false { log("lowPower recover: found off already") }
        } catch { log("lowPower recover failed: \(error)") }
    }

    private func apply() {
        do {
            if try backend.readBatteryLowPower() { report = .userOn; return }
            try commit(.enableLidOverride, .pending)
            try backend.setBatteryLowPower(true)
            guard try backend.readBatteryLowPower() else { throw PowerServiceFailure.backend }
            try commit(.enableLidOverride, .acknowledged)
            report = .on
            log("lowPower on")
        } catch {
            log("lowPower apply failed: \(error)")
            report = .unavailable
            _ = try? restore()
        }
    }

    private func putBack() {
        do {
            let restored = try restore()
            if report == .on { report = restored ? .off : .changedElsewhere }
            log("lowPower put back restored=\(restored)")
        } catch {
            // The journal still says CamLid wrote it, so the recovery job retries within 15 s.
            log("lowPower put back failed: \(error)")
        }
    }

    /// Writes 0 back if the journal says CamLid wrote 1. Returns false when an acknowledged 1 had already been turned
    /// off by someone else (left alone); true otherwise, including when nothing was owned.
    private func restore() throws -> Bool {
        guard let entry = try store.load(), entry.intent == .enableLidOverride else { return true }
        let on = try backend.readBatteryLowPower()
        if on {
            try backend.setBatteryLowPower(false)
            guard try !backend.readBatteryLowPower() else { throw PowerServiceFailure.backend }
        }
        try commit(.restoreLidPolicy, .acknowledged)
        // A pending entry may never have reached `pmset`, so finding it off is not someone else's change.
        return on || entry.disposition == .pending
    }

    private func commit(_ intent: JournalEntry.Intent, _ disposition: JournalEntry.Disposition) throws {
        var attempt = 0
        while true {
            let current = try store.load()
            let (next, overflow) = (current?.revision ?? 0).addingReportingOverflow(1)
            guard !overflow else { throw PowerServiceFailure.journal }
            let entry = JournalEntry(revision: next, sessionID: "lowPower", ownerIdentity: "lowPower", bootID: bootID,
                                     generation: 1, operationID: UUID().uuidString, intent: intent,
                                     disposition: disposition, continuousDeadlineNanos: 1)
            do { try store.commit(entry, replacing: current?.revision); return }
            catch JournalFailure.busy where attempt < 20 { attempt += 1; usleep(25_000) }
        }
    }
}
