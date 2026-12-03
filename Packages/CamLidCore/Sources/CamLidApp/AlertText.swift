import CamLidCore
import Foundation

/// Spec 036 D2: the text of every notification and phone alert. Built only from fixed templates, agent display names
/// from the provider catalog, reason labels and numbers: never a path, project, window title, session id or prompt.
enum AlertText {
    struct Message: Codable, Sendable, Equatable {
        let title: String
        let body: String
    }

    /// Display names for provider ids. An id the catalog does not know is left out, so nothing a process or an event
    /// reported can reach the text.
    static func agentNames(providers: [String]) -> [String] {
        var names: [String] = []
        for provider in providers {
            if let title = AgentProviderCatalog.info(for: provider)?.title, !names.contains(title) { names.append(title) }
        }
        return names
    }

    /// The working agents a session saw: `SessionTally.agents` holds catalog titles; anything else is dropped.
    static func knownTitles(_ titles: [String]) -> [String] {
        titles.filter { title in AgentProviderCatalog.providers.contains { $0.title == title } }
    }

    private static func title(_ category: NotificationCategory) -> String { tr("CamLid: ") + tr(category.title) }
    private static func list(_ names: [String]) -> String { names.formatted(.list(type: .and)) }

    /// Auto's sleep delay ran out after the work ended.
    static func sessionFinished(agents: [String]) -> Message {
        let names = knownTitles(agents)
        return Message(title: title(.completion), body: names.isEmpty
            ? tr("Work finished. The session ended; the Mac will sleep.")
            : trf("%@ finished. The session ended; the Mac will sleep.", list(names)))
    }

    static func taskFinished(provider: String) -> Message {
        let name = agentNames(providers: [provider]).first
        return Message(title: title(.completion), body: name.map { trf("%@ finished its task.", $0) } ?? tr("An agent finished its task."))
    }

    static func taskFailed(provider: String) -> Message {
        let name = agentNames(providers: [provider]).first
        return Message(title: title(.failure), body: name.map { trf("%@ reported a failure. Check Activity for details.", $0) }
            ?? tr("An agent reported a failure. Check Activity for details."))
    }

    static func safetyStop(reason: String) -> Message {
        Message(title: title(.safety), body: trf("Protection stopped: %@. The Mac sleeps as usual.", ActivityPresentation.readableReason(reason)))
    }

    static func recovery(reason: String) -> Message {
        Message(title: title(.restoration), body: trf("Recovery needs attention: %@. Check Activity before starting another session.",
                                                      ActivityPresentation.readableReason(reason)))
    }

    static func warning(_ warning: SessionWarning, health: HealthSnapshot, floorPercent: Int, minutesLeft: Int?) -> Message {
        let body: String
        switch warning {
        case .batteryFloor:
            body = trf("Battery at %lld%%. The session stops at %lld%%; connect power to keep going.",
                       Int((health.batteryPercent ?? 0).rounded()), floorPercent)
        case .timedEnd:
            body = trf("The Timed session ends in %lld minutes.", minutesLeft ?? 10)
        case .batteryHeat:
            body = trf("The battery is at %lld °C. With the lid closed, the session stops at 45 °C.",
                       Int((health.batteryTemperature.valueCelsius ?? SafetyPolicy.batteryWarningCelsius).rounded()))
        }
        return Message(title: title(.warning), body: body)
    }
}

/// Spec 036 D1: the warnings before a stop. The raw value is the Activity reason code.
enum SessionWarning: String, CaseIterable, Sendable {
    case batteryFloor = "warningBatteryFloor"
    case timedEnd = "warningTimedEnd"
    case batteryHeat = "warningBatteryHeat"
}

/// Gives each warning at most once per session (FR-002). Nothing is given while the session is paused, since a paused
/// session holds nothing and cannot be stopped.
struct SessionWarnings {
    static let batteryMarginPercent = 5
    static let timedEndSeconds = 600.0
    /// Shorter Timed sessions get no end warning: ten minutes would be half of them.
    static let timedMinimumMinutes = 20

    private var sessionID: String?
    private var given: Set<SessionWarning> = []

    mutating func check(sessionID: String, timerMinutes: Int?, secondsLeft: Double?, paused: Bool,
                        health: HealthSnapshot, floorPercent: Int) -> [SessionWarning] {
        if sessionID != self.sessionID { self.sessionID = sessionID; given = [] }
        guard !paused else { return [] }
        var due: [SessionWarning] = []
        if health.powerSource == .battery, let percent = health.batteryPercent,
           percent <= Double(floorPercent + Self.batteryMarginPercent) { due.append(.batteryFloor) }
        if let timerMinutes, timerMinutes > Self.timedMinimumMinutes, let secondsLeft,
           secondsLeft > 0, secondsLeft <= Self.timedEndSeconds { due.append(.timedEnd) }
        if health.batteryTemperature.availability == "available", let celsius = health.batteryTemperature.valueCelsius,
           celsius >= SafetyPolicy.batteryWarningCelsius { due.append(.batteryHeat) }
        due.removeAll { given.contains($0) }
        given.formUnion(due)
        return due
    }
}
