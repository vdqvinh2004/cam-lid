import CamKit
import Foundation

/// CamLid's releases (spec 026): `CamLid-<version>-macos-arm64.zip` and its `.sha256` on vdqvinh2004/cam-lid. The folders
/// and preference keys are the ones CamLid used before CamKit (`CamLidAutomaticUpdateChecks`, Caches/CamLid/Update).
extension CamAppIdentity {
    static let camLid = CamAppIdentity(name: "CamLid", bundleName: "CamLid.app", bundleIdentifier: "com.camlid.CamLid",
                                       repository: "vdqvinh2004/cam-lid", assetPrefix: "CamLid", folderName: "CamLid")
}

public struct UpdateSafetyContext: Equatable, Sendable {
    public var sessionActive = false
    public var recoveryRequired = false
    public var unsavedSettings = false
    public init() {}
    /// Spec 026 FR-003: what holds an install. A recovery must finish and unsaved Settings must be saved first. A running
    /// session does not hold it: the user is asked to stop it. Agent activity never holds it.
    public var blockingReason: String? {
        if recoveryRequired { return "recoveryRequired" }
        if unsavedSettings { return "unsavedSettings" }
        return nil
    }
    /// Spec 021: only a recovery holds a check. A session, agent work and unsaved Settings do not: a check changes nothing on
    /// the Mac; it only asks GitHub.
    public var checkBlockingReason: String? {
        if recoveryRequired { return "recoveryRequired" }
        return nil
    }
    /// The same rules in CamKit's terms: a running session is ended only with the user's consent.
    public var updateSafety: UpdateSafety {
        UpdateSafety(checkBlocker: checkBlockingReason, installBlocker: blockingReason, needsConsent: sessionActive)
    }
}

extension UpdateController {
    /// The app's controller: the bundled version, GitHub, and the installer for `home` (the real home, or a QA folder).
    convenience init(home: URL, defaults: any PreferenceStore = UserDefaults.standard,
                     safety: @escaping @MainActor () -> UpdateSafetyContext) {
        self.init(identity: .camLid, home: home, defaults: defaults, safety: { safety().updateSafety })
    }

    /// A controller with a given release source and installer (tests, QA).
    convenience init(safety: @escaping @MainActor () -> UpdateSafetyContext,
                     makeDriver: @escaping @MainActor () -> any UpdateProbeDriver,
                     installer: any UpdateInstalling = NoUpdateInstaller(),
                     defaults: any PreferenceStore = UserDefaults.standard, now: @escaping @MainActor () -> Date = { Date() },
                     currentVersion: String = "0.0.0") {
        self.init(identity: .camLid, safety: { safety().updateSafety }, makeDriver: makeDriver, installer: installer,
                  defaults: defaults, now: now, currentVersion: currentVersion)
    }
}
