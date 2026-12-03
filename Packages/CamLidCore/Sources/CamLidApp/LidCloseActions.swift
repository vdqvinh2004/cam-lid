import CoreAudio
import CoreGraphics
import Darwin
import Foundation

/// Spec 035 D2–D3: lock the screen when the lid closes during a session that keeps the Mac awake. macOS does not
/// (checked 2026-12-03, lock-feasibility.md). Injected so tests use a fake.
struct LidLock {
    var lock: () -> Void
    var isLocked: () -> Bool
    /// The screen must read locked this soon after the call, or the session stops and the Mac sleeps (which locks).
    static let verifySeconds = 2.0

    static var live: LidLock { LidLock(lock: ScreenLock.lockNow, isLocked: PhoneAlerts.screenLocked) }
}

enum ScreenLock {
    /// `SACLockScreenImmediate` in the private login.framework, the call behind the Apple menu's Lock Screen. Its return
    /// value is not documented, so success is judged only by the screen reading locked afterwards.
    static func lockNow() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let symbol = dlsym(handle, "SACLockScreenImmediate") else { return }
        typealias Function = @convention(c) () -> Int32
        _ = unsafeBitCast(symbol, to: Function.self)()
    }
}

/// Spec 035 D4: mute the built-in speakers while the lid is closed during a closed-lid session, and unmute only what
/// CamLid muted. Ownership is kept in preferences, so an unmute after a crash happens at the next launch.
enum LidMute {
    struct Output: Equatable {
        let uid: String
        /// The built-in device playing through its internal speakers (not headphones on the built-in jack).
        let builtInSpeaker: Bool
        let muted: Bool
    }

    enum Action: Equatable {
        case none
        case mute(String)
        /// Unmute the device CamLid muted, then forget it.
        case unmute(String)
        /// Forget the device without touching it: the user unmuted it, or it is gone.
        case release
    }

    static let ownedKey = "lidMuteOwnedDevice"

    /// `closedAwake`: the lid is closed and a session holds the Mac awake. `ownedStillMuted` is the current mute of the
    /// owned device (nil when it cannot be read or is gone).
    static func decide(enabled: Bool, closedAwake: Bool, externalDisplay: Bool?, output: Output?,
                       owned: String?, ownedStillMuted: Bool?) -> Action {
        if let owned {
            if enabled, closedAwake { return .none }
            return ownedStillMuted == true ? .unmute(owned) : .release
        }
        // An unknown display list counts as an external display: muting is never a guess.
        guard enabled, closedAwake, externalDisplay == false, let output, output.builtInSpeaker, !output.muted else { return .none }
        return .mute(output.uid)
    }

    /// Whether a display other than the built-in one is online; nil when the list cannot be read.
    static func externalDisplayConnected() -> Bool? {
        var displays = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(displays.count), &displays, &count) == .success else { return nil }
        return displays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
    }
}

/// What the lid mute reads and writes, injected so tests use a fake.
struct LidAudio {
    var output: () -> LidMute.Output?
    var isMuted: (String) -> Bool?
    var setMuted: (String, Bool) -> Bool
    var externalDisplay: () -> Bool?

    static var live: LidAudio { LidAudio(output: AudioOutputMute.defaultOutput, isMuted: AudioOutputMute.isMuted(uid:),
                               setMuted: { AudioOutputMute.setMuted(uid: $0, $1) }, externalDisplay: LidMute.externalDisplayConnected) }
}

/// The default output device and its mute, through CoreAudio. No permission is needed.
enum AudioOutputMute {
    static func defaultOutput() -> LidMute.Output? {
        guard let device = u32(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice),
              device != kAudioObjectUnknown, let uid = uid(of: device), let muted = isMuted(device) else { return nil }
        // Built-in transport and the internal-speaker data source ('ispk'); headphones on the jack read 'hdpn'.
        let builtIn = u32(device, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn
            && u32(device, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput) == fourCC("ispk")
        return LidMute.Output(uid: uid, builtInSpeaker: builtIn, muted: muted)
    }

    static func isMuted(uid: String) -> Bool? { device(uid: uid).flatMap(isMuted) }

    @discardableResult
    static func setMuted(uid: String, _ muted: Bool) -> Bool {
        guard let device = device(uid: uid) else { return false }
        var address = address(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput)
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
            && isMuted(device) == muted
    }

    private static func isMuted(_ device: AudioObjectID) -> Bool? {
        u32(device, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput).map { $0 != 0 }
    }

    private static func device(uid: String) -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var name = uid as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &name) { qualifier in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), qualifier, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func uid(of device: AudioObjectID) -> String? {
        var address = address(kAudioDevicePropertyDeviceUID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func u32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = address(selector, scope: scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func fourCC(_ text: String) -> UInt32 { text.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
}
