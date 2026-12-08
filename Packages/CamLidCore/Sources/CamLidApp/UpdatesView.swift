import CamKit
import SwiftUI

/// Settings › Updates (specs 021 and 026): the Cam Group Updates view (CamKit) in CamLid's words. Installing asks first
/// while a session runs and ends it only if the user agrees; a recovery or unsaved Settings hold it.
public struct UpdatesView: View {
    private let snapshot: UpdateSnapshot
    private let canInstall: Bool
    private let view: CamUpdatesView

    public init(snapshot: UpdateSnapshot, canCheck: Bool, canInstall: Bool = false, sessionActive: Bool = false,
                installedVersion: String = CamUpdatesView.bundleVersion, onCheck: @escaping () -> Void,
                onInstall: @escaping (Bool) -> Void = { _ in }) {
        self.snapshot = snapshot
        self.canInstall = canInstall
        view = CamUpdatesView(identity: .camLid, snapshot: snapshot, canCheck: canCheck, canInstall: canInstall,
                              needsConsent: sessionActive, consent: Self.consent, installedVersion: installedVersion,
                              describe: Self.describe, checkBlockedHelp: tr("Finish recovery first, then check for updates."),
                              onCheck: onCheck, onInstall: onInstall)
    }

    public var body: some View { view }
    public static var bundleVersion: String { CamUpdatesView.bundleVersion }

    var title: String { view.title }
    var detail: String { view.detail }
    var isWaitingToInstall: Bool { view.isWaitingToInstall }
    var showsUpdateButton: Bool { view.showsUpdateButton }
    var updateButtonEnabled: Bool { canInstall }
    /// The buttons stay up for every state except a running check or install.
    var showsButtons: Bool { ![.checking, .preparing, .installing].contains(snapshot.phase) }

    private static var consent: UpdateConsent {
        UpdateConsent(
            title: tr("Stop the session and install CamLid %@?"),
            message: tr("A session is keeping the Mac awake. CamLid downloads and checks the release first. If that passes, the session stops, CamLid restarts with the new version, and the Mac can then sleep. If a check fails, the session keeps running and nothing is changed."),
            button: tr("Stop Session and Install"),
            note: tr("Installing stops the running session first. You will be asked to confirm."),
            help: tr("Asks first, then ends the running session and restarts CamLid with the new version"))
    }

    /// CamLid's own reasons. CamKit words the rest (network, checksum, signature…).
    private static func describe(_ reason: String, waiting: Bool) -> String? {
        switch reason {
        case "recoveryRequired": waiting ? tr("Installing waits until recovery is finished.") : tr("Finish recovery first, then check for updates.")
        case "unsavedSettings": tr("Installing waits until the pending Settings change is saved.")
        case "quitCancelled": tr("CamLid stayed open, so the update did not start. Finish any pending Settings change, then check for updates and click Update again.")
        case "sessionNotAgreed": tr("A session started while the update was downloading, so CamLid stayed open. Check for updates and click Update again to end that session too.")
        default: nil
        }
    }
}
