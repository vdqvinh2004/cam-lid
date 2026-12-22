import Foundation
import Testing
import CamLidCore
@testable import CamLidApp

/// Spec 035 SC-004: CamLid unmutes only what it muted, and never mutes with an external display or headphones. The lock
/// on lid close is checked here too.
@Suite("Lid mute", .serialized)
struct LidMuteTests {
    private let speakers = LidMute.Output(uid: "BuiltInSpeakerDevice", builtInSpeaker: true, muted: false)

    @Test func mutesOnlyTheBuiltInSpeakersWithNoExternalDisplay() {
        func decide(enabled: Bool = true, closedAwake: Bool = true, external: Bool? = false, output: LidMute.Output?) -> LidMute.Action {
            LidMute.decide(enabled: enabled, closedAwake: closedAwake, externalDisplay: external, output: output, owned: nil, ownedStillMuted: nil)
        }
        #expect(decide(output: speakers) == .mute("BuiltInSpeakerDevice"))
        #expect(decide(enabled: false, output: speakers) == .none)
        #expect(decide(closedAwake: false, output: speakers) == .none)
        #expect(decide(external: true, output: speakers) == .none)
        #expect(decide(external: nil, output: speakers) == .none)                 // unknown displays: no guess
        #expect(decide(output: LidMute.Output(uid: "BuiltInHeadphoneOutputDevice", builtInSpeaker: false, muted: false)) == .none)
        #expect(decide(output: LidMute.Output(uid: "BuiltInSpeakerDevice", builtInSpeaker: true, muted: true)) == .none)
        #expect(decide(output: nil) == .none)
    }

    @Test func unmutesOnlyWhatItMutedAndIsStillMuted() {
        func decide(enabled: Bool = true, closedAwake: Bool, stillMuted: Bool?) -> LidMute.Action {
            LidMute.decide(enabled: enabled, closedAwake: closedAwake, externalDisplay: false, output: speakers,
                           owned: "BuiltInSpeakerDevice", ownedStillMuted: stillMuted)
        }
        #expect(decide(closedAwake: true, stillMuted: true) == .none)              // still closed: keep
        #expect(decide(closedAwake: false, stillMuted: true) == .unmute("BuiltInSpeakerDevice"))
        #expect(decide(enabled: false, closedAwake: true, stillMuted: true) == .unmute("BuiltInSpeakerDevice"))
        #expect(decide(closedAwake: false, stillMuted: false) == .release)        // the user unmuted: leave it
        #expect(decide(closedAwake: false, stillMuted: nil) == .release)          // the device is gone
    }

    /// A user's own mute stays; CamLid's mute is journaled, put back on open, and once per closing.
    @Test @MainActor func theCoordinatorJournalsItsMuteAndPutsItBack() throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        var patch = ConfigPatch(); patch.muteOnLidClose = true
        if case .conflict(_, let revision) = app.applySettingsPatch(patch, expectedRevision: 1) {
            _ = app.applySettingsPatch(patch, expectedRevision: revision)
        }
        #expect(app.config.muteOnLidCloseEnabled)
        var muted = false
        var writes: [Bool] = []
        app.lidAudio = LidAudio(output: { LidMute.Output(uid: "spk", builtInSpeaker: true, muted: muted) },
                                isMuted: { _ in muted }, setMuted: { _, value in writes.append(value); muted = value; return true },
                                externalDisplay: { false })

        app.driveLidMute(closedAwake: true)
        #expect(muted && fixture.preferences.string(forKey: LidMute.ownedKey) == "spk")
        app.driveLidMute(closedAwake: true)
        app.driveLidMute(closedAwake: false)
        #expect(!muted && fixture.preferences.string(forKey: LidMute.ownedKey) == nil)
        #expect(writes == [true, false])

        muted = true                                                              // the user mutes before the next closing
        app.driveLidMute(closedAwake: true)
        app.driveLidMute(closedAwake: false)
        #expect(muted && writes == [true, false])

        fixture.preferences.set("spk", forKey: LidMute.ownedKey)                  // a crash left CamLid's mute journaled
        app.driveLidMute(closedAwake: false)
        #expect(!muted && fixture.preferences.string(forKey: LidMute.ownedKey) == nil)
        #expect(writes == [true, false, false])
    }

    /// Spec 035 D2–D3: one lock per closing, checked by read-back; a lock that does not take stops the session.
    @Test @MainActor func theLidLocksOncePerClosingAndAFailedLockStopsTheSession() async throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        var locked = false
        var calls = 0
        var takes = true
        app.lidLock = LidLock(lock: { calls += 1; if takes { locked = true } }, isLocked: { locked })
        app.driveLidLock(closedAwake: true, now: 0)                               // no session: nothing
        #expect(calls == 0)
        var patch = ConfigPatch(); patch.mode = .timed
        guard case .saved = app.applySettingsPatch(patch, expectedRevision: 1) else { Issue.record("not saved"); return }
        await app.startPreviewSession()
        #expect(app.session != nil)

        app.driveLidLock(closedAwake: true, now: 10)
        app.driveLidLock(closedAwake: true, now: 11)
        app.driveLidLock(closedAwake: true, now: 12)
        #expect(calls == 1 && app.lidLockStopReasons.isEmpty)

        locked = false                                                            // opened and unlocked
        app.driveLidLock(closedAwake: false, now: 20)
        locked = true                                                             // locked already when it closes
        app.driveLidLock(closedAwake: true, now: 30)
        #expect(calls == 1)

        locked = false
        takes = false
        app.driveLidLock(closedAwake: false, now: 40)
        app.driveLidLock(closedAwake: true, now: 50)
        app.driveLidLock(closedAwake: true, now: 50 + LidLock.verifySeconds - 0.5)
        #expect(calls == 2 && app.lidLockStopReasons.isEmpty)
        app.driveLidLock(closedAwake: true, now: 50 + LidLock.verifySeconds)
        #expect(app.lidLockStopReasons == ["lidLockFailed"])
        app.refresh()
        #expect(app.session?.effectiveState == .safetyStopped)
        #expect(app.session?.stopReasons.contains("lidLockFailed") == true)
        #expect(AppCoordinator.safetyLabel("lidLockFailed") != nil)
        let reasons = (await app.history.transitions(timeout: 10) ?? []).flatMap(\.reasonCodes).filter { $0.hasPrefix("lidClose") }
        #expect(reasons == ["lidCloseLocked"])
    }

    /// Headphones at closing are left alone; if they disconnect with the lid still closed, the sound moves to the
    /// built-in speakers, which are then muted.
    @Test @MainActor func headphonesThatDisconnectWhileClosedHandOverToMutedSpeakers() throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        var patch = ConfigPatch(); patch.muteOnLidClose = true
        if case .conflict(_, let revision) = app.applySettingsPatch(patch, expectedRevision: 1) {
            _ = app.applySettingsPatch(patch, expectedRevision: revision)
        }
        var device = "headphones"
        var muted: [String: Bool] = [:]
        var reads = 0
        app.lidAudio = LidAudio(output: { reads += 1; return LidMute.Output(uid: device, builtInSpeaker: device == "spk", muted: muted[device] ?? false) },
                                isMuted: { muted[$0] }, setMuted: { muted[$0] = $1; return true }, externalDisplay: { false })
        app.driveLidMute(closedAwake: true)
        app.driveLidMute(closedAwake: true)
        #expect(muted.isEmpty && fixture.preferences.string(forKey: LidMute.ownedKey) == nil)
        device = "spk"                                                            // the headphones disconnect
        app.driveLidMute(closedAwake: true)
        #expect(muted["spk"] == true && fixture.preferences.string(forKey: LidMute.ownedKey) == "spk")
        app.driveLidMute(closedAwake: false)
        #expect(muted["spk"] == false && fixture.preferences.string(forKey: LidMute.ownedKey) == nil)
        #expect(reads == 3)
    }

    @Test func muteOnLidCloseIsOffByDefaultAndStrictlyTyped() throws {
        #expect(try !Configuration().muteOnLidCloseEnabled)
        #expect(try Configuration().applying(ConfigPatch(jsonDictionary: ["muteOnLidClose": true])).muteOnLidCloseEnabled)
        #expect(throws: ConfigError.self) { try ConfigPatch(jsonDictionary: ["muteOnLidClose": "yes"]) }
    }
}
