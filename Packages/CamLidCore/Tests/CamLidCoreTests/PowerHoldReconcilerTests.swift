import Foundation
import Testing
@testable import CamLidCore

@Suite struct PowerHoldReconcilerTests {
    private let token = UUID()
    private func held(at now: Double = 100) -> PowerHoldReconciler {
        var r = PowerHoldReconciler()
        _ = r.next(desired: true, remainingSessionSeconds: 600, now: now)
        r.received(HoldReply(accepted: true, state: "active", reason: "leaseAcquired", token: token), now: now)
        return r
    }

    @Test func nothingDesiredDoesNothing() {
        var r = PowerHoldReconciler()
        #expect(r.next(desired: false, remainingSessionSeconds: 600, now: 0) == nil)
        #expect(r.status == .inactive && r.restoration == .verified)
    }

    @Test func acquireClampsToTheFourHourMaximumAndNeedsEnoughTime() {
        var r = PowerHoldReconciler()
        #expect(r.next(desired: true, remainingSessionSeconds: 2, now: 0) == nil)
        #expect(r.next(desired: true, remainingSessionSeconds: 99 * 3600, now: 0) == .acquire(sessionSeconds: 4 * 3600))
        #expect(r.status == .acquiring && r.restoration == .pending)
    }

    @Test func oneCallAtATime() {
        var r = PowerHoldReconciler()
        _ = r.next(desired: true, remainingSessionSeconds: 600, now: 0)
        #expect(r.next(desired: true, remainingSessionSeconds: 600, now: 1) == nil)
    }

    @Test func heldLeaseRenewsEveryTenSecondsWithIncreasingSequence() {
        var r = held()
        #expect(r.next(desired: true, remainingSessionSeconds: 500, now: 105) == nil)
        #expect(r.next(desired: true, remainingSessionSeconds: 500, now: 110) == .renew(token: token, sequence: 2))
        r.received(HoldReply(accepted: true, state: "active", reason: "leaseRenewed", token: token), now: 110)
        #expect(r.leaseVerified(now: 111))
        #expect(r.next(desired: true, remainingSessionSeconds: 500, now: 120) == .renew(token: token, sequence: 3))
    }

    /// 2026-12-01: Infinite was chosen right after the start, but the helper had been asked for the old, short session, so
    /// the session ended there. A session that now needs longer gets a new lease of the new length.
    @Test func aLongerSessionAfterTheLeaseWasTakenIsMetByANewLease() {
        var r = held(at: 100)   // a 600 s session, ending at 700
        #expect(r.next(desired: true, remainingSessionSeconds: 590, now: 110) == .renew(token: token, sequence: 2))
        r.received(HoldReply(accepted: true, state: "active", reason: "leaseRenewed", token: token), now: 110)
        let longer = 4.0 * 3600
        #expect(r.next(desired: true, remainingSessionSeconds: longer, now: 115) == .release(token: token))
        r.received(HoldReply(accepted: true, state: "restored", reason: "released", token: token), now: 115.2)
        #expect(r.status == .inactive)
        #expect(r.next(desired: true, remainingSessionSeconds: longer, now: 116) == .acquire(sessionSeconds: 4 * 3600))
    }

    /// 2026-12-21: a busy Mac read the helper's safety inputs late once and the whole night's hold ended. A verified
    /// `safetyReadSlow` stop gets one fresh acquire; a second inside a minute stands.
    @Test func aSlowSafetyReadIsRetriedOnceAMinute() {
        var r = held(at: 100)
        _ = r.next(desired: true, remainingSessionSeconds: 590, now: 110)
        r.received(HoldReply(accepted: false, state: "restored", reason: "safetyReadSlow"), now: 110)
        #expect(r.status == .inactive && r.stopReasons.isEmpty)
        #expect(r.next(desired: true, remainingSessionSeconds: 589, now: 111) == .acquire(sessionSeconds: 589))
        r.received(HoldReply(accepted: false, state: "restored", reason: "safetyReadSlow"), now: 111)
        #expect(r.status == .refused("safetyReadSlow") && r.stopReasons == ["helper:safetyReadSlow"])

        var later = held(at: 100)
        _ = later.next(desired: true, remainingSessionSeconds: 590, now: 110)
        later.received(HoldReply(accepted: false, state: "restored", reason: "safetyReadSlow"), now: 110)
        _ = later.next(desired: true, remainingSessionSeconds: 589, now: 111)
        later.received(HoldReply(accepted: true, state: "active", reason: "leaseAcquired", token: token), now: 111)
        #expect(later.next(desired: true, remainingSessionSeconds: 578, now: 121) == .renew(token: token, sequence: 2))
        later.received(HoldReply(accepted: false, state: "restored", reason: "safetyReadSlow"), now: 172)
        #expect(later.status == .inactive)   // more than a minute after the last retry

        var unverified = held(at: 100)
        _ = unverified.next(desired: true, remainingSessionSeconds: 590, now: 110)
        unverified.received(HoldReply(accepted: false, state: "recoveryRequired", reason: "safetyReadSlow"), now: 110)
        #expect(unverified.status == .refused("safetyReadSlow"))
    }

    @Test func aSmallDifferenceOrAClosedLidDoesNotReleaseTheLease() {
        var r = held(at: 100)
        #expect(r.next(desired: true, remainingSessionSeconds: 640, now: 105) == nil)   // within the 60 s slack
        #expect(r.next(desired: true, remainingSessionSeconds: 4.0 * 3600, now: 115, canResize: false)
                == .renew(token: token, sequence: 2))   // closed lid: no release, the Mac must not sleep in between
    }

    @Test func leaseIsVerifiedOnlyWithinTheLeaseWindow() {
        let r = held()
        #expect(r.leaseVerified(now: 129) && !r.leaseVerified(now: 130))
        #expect(!PowerHoldReconciler().leaseVerified(now: 0))
    }

    @Test func silenceForALeaseWindowMarksTheLeaseLostAndNeverRetriesIt() {
        var r = held()
        _ = r.next(desired: true, remainingSessionSeconds: 500, now: 110)
        r.failed(now: 111)
        #expect(r.next(desired: true, remainingSessionSeconds: 500, now: 131) == nil)
        #expect(r.status == .lost && r.restoration == .unknown)
        #expect(r.stopReasons == ["helperLeaseLost"])
        #expect(r.next(desired: true, remainingSessionSeconds: 500, now: 200) == nil)
        #expect(r.next(desired: false, remainingSessionSeconds: nil, now: 201) == nil)
        #expect(r.status == .inactive)
    }

    @Test func aRefusedRenewalIsAStopNotAReasonToRetry() {
        var r = held()
        _ = r.next(desired: true, remainingSessionSeconds: 500, now: 110)
        r.received(HoldReply(accepted: false, state: "restored", reason: "renewalRefused"), now: 110)
        #expect(r.status == .refused("renewalRefused") && r.restoration == .verified)
        #expect(r.stopReasons == ["helper:renewalRefused"])
        #expect(r.next(desired: true, remainingSessionSeconds: 500, now: 120) == nil)
        #expect(r.next(desired: false, remainingSessionSeconds: nil, now: 121) == nil)
        #expect(r.next(desired: true, remainingSessionSeconds: 500, now: 130) != nil)   // fresh episode
    }

    @Test func aForeignPolicyOrFailedRestoreMapsToConflictOrFailure() {
        var a = held()
        _ = a.next(desired: true, remainingSessionSeconds: 500, now: 110)
        a.received(HoldReply(accepted: false, state: "recoveryRequired", reason: "foreignGlobalSleepDisabled"), now: 110)
        #expect(a.restoration == .conflict)
        var b = held()
        _ = b.next(desired: true, remainingSessionSeconds: 500, now: 110)
        b.received(HoldReply(accepted: false, state: "recoveryRequired", reason: "restorationFailed"), now: 110)
        #expect(b.restoration == .failed)
    }

    @Test func refusedAcquireIsNotRetriedUntilTheDesireEnds() {
        var r = PowerHoldReconciler()
        _ = r.next(desired: true, remainingSessionSeconds: 600, now: 0)
        r.received(HoldReply(accepted: false, state: "ready", reason: "safetyRefused"), now: 0)
        #expect(r.status == .refused("safetyRefused") && r.restoration == .verified)
        #expect(r.next(desired: true, remainingSessionSeconds: 600, now: 50) == nil)
    }

    @Test func unreachableHelperAtAcquireRetriesAfterTheInterval() {
        var r = PowerHoldReconciler()
        _ = r.next(desired: true, remainingSessionSeconds: 600, now: 0)
        r.failed(now: 0)
        #expect(r.unavailableReason == "helperUnavailable" && r.status == .inactive)
        #expect(r.next(desired: true, remainingSessionSeconds: 600, now: 5) == nil)
        #expect(r.next(desired: true, remainingSessionSeconds: 600, now: 10) == .acquire(sessionSeconds: 600))
    }

    @Test func releaseRunsWhenTheDesireEndsAndRestoresOnlyOnVerifiedReply() {
        var r = held()
        #expect(r.next(desired: false, remainingSessionSeconds: nil, now: 105) == .release(token: token))
        #expect(r.status == .releasing && r.restoration == .pending)
        r.received(HoldReply(accepted: true, state: "restored", reason: "restorationVerified"), now: 105)
        #expect(r.status == .inactive && r.restoration == .verified)
    }

    @Test func aReleaseAfterTheHelperAlreadyStoppedTheLeaseIsVerified() {
        var r = held()
        _ = r.next(desired: false, remainingSessionSeconds: nil, now: 105)
        r.received(HoldReply(accepted: false, state: "restored", reason: "invalidLease"), now: 105)
        #expect(r.status == .inactive && r.restoration == .verified)
        #expect(r.stopReasons.isEmpty)
        #expect(r.next(desired: false, remainingSessionSeconds: nil, now: 110) == nil)
    }

    @Test func anInvalidLeaseWhileTheHelperIsStillActiveIsStillAFailure() {
        var r = held()
        _ = r.next(desired: false, remainingSessionSeconds: nil, now: 105)
        r.received(HoldReply(accepted: false, state: "active", reason: "invalidLease"), now: 105)
        #expect(r.status == .releaseFailed("invalidLease") && r.restoration == .failed)
    }

    @Test func aFailedReleaseIsRetriedAndNeverReportedRestored() {
        var r = held()
        _ = r.next(desired: false, remainingSessionSeconds: nil, now: 105)
        r.received(HoldReply(accepted: false, state: "recoveryRequired", reason: "restorationFailed"), now: 105)
        #expect(r.status == .releaseFailed("restorationFailed") && r.restoration == .failed)
        #expect(r.stopReasons == ["helperReleaseFailed"])
        #expect(r.next(desired: false, remainingSessionSeconds: nil, now: 107) == nil)
        #expect(r.next(desired: false, remainingSessionSeconds: nil, now: 110) == .release(token: token))
        r.failed(now: 110)
        #expect(r.status == .releaseFailed("helperUnavailable") && r.restoration == .failed)
    }

    @Test func nonFiniteTimeIsIgnored() {
        var r = PowerHoldReconciler()
        #expect(r.next(desired: true, remainingSessionSeconds: 600, now: .nan) == nil)
    }
}
