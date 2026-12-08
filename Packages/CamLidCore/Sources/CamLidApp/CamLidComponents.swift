import CamKit
import SwiftUI

// The Cam Group components live in CamKit (cam-kit/DESIGN.md), shared with cam-face. CamLid keeps its names for them.
typealias CamLidTone = CamTone
typealias CamLidStatusLabel = CamStatusLabel
typealias CamLidNoticeCard = CamNoticeCard
typealias CamLidMetricChip = CamMetricChip
typealias CamLidEmptyState = CamEmptyState
typealias CamLidPillTone = CamPillTone

extension View {
    func camLidPill(_ tone: CamLidPillTone) -> some View { camPill(tone) }
}

/// The one preview-build message shared by the dashboard and Settings.
struct PreviewBuildNotice: View {
    /// Closed-lid readiness from the app; nil keeps the generic preview line (fixtures, before the first update).
    var text: String? = nil
    var font: Font = .callout

    private var ready: Bool { text?.hasPrefix(tr("Closed lid ready")) == true }

    var body: some View {
        CamLidStatusLabel(
            text ?? tr("Can’t keep your Mac awake"),
            systemImage: ready ? "checkmark.circle" : "info.circle",
            tone: ready ? .success : .info,
            font: font,
            help: ready
                ? tr("Sessions can keep this Mac awake with the lid closed, within the safety limits.")
                : tr("Closed lid isn’t available yet. Settings › Closed Lid shows what is missing.")
        )
    }
}
