import AppKit
import CamKit

/// The standard macOS About window, the same in every Cam app (CamKit). Icon, name, version and copyright come from the
/// app bundle.
@MainActor
enum AboutPanel {
    static let repositoryURL = CamAppIdentity.camLid.repositoryURL
    static var tagline: String { tr("Keeps a Mac awake with the lid closed while AI coding agents work, then lets it sleep.") }

    static func show() { CamAbout.show(tagline: tagline, link: repositoryURL) }

    static var credits: NSAttributedString { CamAbout.credits(tagline: tagline, link: repositoryURL) }
}
