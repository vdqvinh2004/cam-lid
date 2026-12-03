import Foundation
import Testing
import CamLidCore
@testable import CamLidApp

/// Spec 035 SC-004: CamLid unmutes only what it muted, and never mutes with an external display or headphones.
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

    @Test func muteOnLidCloseIsOffByDefaultAndStrictlyTyped() throws {
        #expect(try !Configuration().muteOnLidCloseEnabled)
        #expect(try Configuration().applying(ConfigPatch(jsonDictionary: ["muteOnLidClose": true])).muteOnLidCloseEnabled)
        #expect(throws: ConfigError.self) { try ConfigPatch(jsonDictionary: ["muteOnLidClose": "yes"]) }
    }
}
