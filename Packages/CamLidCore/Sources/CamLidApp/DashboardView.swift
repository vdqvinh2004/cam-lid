import SwiftUI
import CamLidCore

/// One enrolled task row. `stateText`/`confidenceText` are preformatted by the
/// caller (e.g. "Working · Exact"); the view never invents telemetry.
public struct DashboardTaskRow: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let provider: String
    public let stateText: String
    public let confidenceText: String

    public init(id: String, provider: String, stateText: String, confidenceText: String) {
        self.id = id
        self.provider = provider
        self.stateText = stateText
        self.confidenceText = confidenceText
    }
}

/// Read-only glance projection. Policy and CLI retain the original precision.
public struct DashboardMetric: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let symbol: String
    public let value: String
    public let detail: String
    public let attention: Bool

    /// The battery glyph follows the real level (it always showed a full battery); the charger shows a plug.
    static func batterySymbol(percent: Double?, onCharger: Bool) -> String {
        if onCharger { return "powerplug" }
        guard let percent else { return "battery.0percent" }
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    public static func from(_ health: HealthSnapshot?, isStale: Bool = false) -> [Self] {
        let h = isStale ? nil : health
        let pressure: String = switch h?.thermalPressure {
        case .nominal: "Normal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        default: "Unknown"
        }
        let lid: String = switch h?.lidState {
        case .open: "Open"
        case .closed: "Closed"
        default: "Unknown"
        }
        // The battery's temperature (spec 034) shares the battery chip: "90% · 31.8°C".
        let batteryHeat = h.flatMap { $0.batteryTemperature.availability == "available" ? $0.batteryTemperature.valueCelsius : nil }
        let heatText = batteryHeat.map { String(format: "%.1f°C", $0) }
        let chipHeat = h.flatMap { $0.temperature.availability == "available" ? $0.temperature.valueCelsius : nil }
        let rows: [Self] = [
            Self(id: "battery", symbol: Self.batterySymbol(percent: h?.batteryPercent, onCharger: h?.powerSource == .ac),
                value: [h?.batteryPercent.map { String(format: "%.0f%%", $0) } ?? "Unknown", heatText].compactMap { $0 }
                    .joined(separator: " · "),
                detail: tr("Battery: ") + (h?.batteryPercent.map { String(format: "%.0f%%", $0) } ?? tr("Unknown")) + ", "
                    + (h?.powerSource == .ac ? tr("on charger") : h?.powerSource == .battery ? tr("on battery") : tr("power source unknown"))
                    + (heatText.map { "; " + tr("Battery temperature: ") + $0 } ?? ""),
                attention: h?.batteryPercent == nil || (batteryHeat ?? 0) >= SafetyPolicy.batteryWarningCelsius),
            Self(id: "cpu", symbol: "cpu", value: h?.cpuPercent.map { String(format: "%.0f%%", $0) } ?? "Unknown",
                detail: tr("CPU: ") + (h?.cpuPercent.map { String(format: "%.1f%%", $0) } ?? tr("Unknown")), attention: h?.cpuPercent == nil),
            // The chip temperature shares the heat chip, as the battery's shares the battery chip. "Normal" is left out
            // beside a temperature ("44.4°C"), which keeps the four chips on one row; any other level is named
            // ("Serious · 88.0°C"), and the help and VoiceOver always name it.
            Self(id: "thermal", symbol: "flame",
                value: [pressure == "Normal" && chipHeat != nil ? nil : pressure, chipHeat.map { String(format: "%.1f°C", $0) }]
                    .compactMap { $0 }.joined(separator: " · "),
                detail: tr("Thermal pressure: ") + tr(pressure)
                    + (chipHeat.map { "; " + tr(h?.temperature.displayName ?? "Temperature") + ": " + String(format: "%.1f°C", $0) } ?? ""),
                attention: pressure == "Serious" || pressure == "Critical" || pressure == "Unknown"),
            Self(id: "lid", symbol: "laptopcomputer", value: lid,
                detail: tr("Lid: ") + tr(lid), attention: lid == "Unknown")
        ]
        return rows
    }
}

/// The fix offered beside the closed-lid readiness line when something can be done about it.
public enum CapabilityAction: String, Codable, Sendable, Equatable {
    case installHelper, reinstallHelper, openClosedLidSettings, enableClosedLid
    public var title: String {
        switch self {
        case .installHelper: tr("Install Helper…")
        case .reinstallHelper: tr("Reinstall Helper…")
        case .openClosedLidSettings: tr("Open Closed Lid Settings…")
        case .enableClosedLid: tr("Turn On")
        }
    }
    var help: String {
        switch self {
        case .installHelper, .reinstallHelper: tr("Asks for an administrator password to install the closed-lid helper")
        case .openClosedLidSettings: tr("Opens Settings › Closed Lid")
        case .enableClosedLid: tr("Turns on keeping the Mac awake with the lid closed")
        }
    }
}

/// One Dashboard badge: a working or waiting agent, or a music source that plays. Both kinds share one A–Z row.
enum DashboardBadge: Identifiable, Equatable {
    case agent(AgentBadgeState)
    case music(MusicSource)

    var id: String {
        switch self {
        case .agent(let agent): "agent." + agent.provider
        case .music(let source): "music." + source.rawValue
        }
    }

    var title: String {
        switch self {
        case .agent(let agent): agent.title
        case .music(let source): source.chipTitle
        }
    }
}

/// Render model for the compact dashboard panel. All values are injected —
/// countdowns come from explicit deadlines, telemetry strings are nil when
/// unknown (rendered as "Unknown", never green). No live engine wiring.
public struct DashboardData: Codable, Sendable, Equatable {
    public enum Banner: String, Codable, Sendable, Equatable, CaseIterable {
        case grace
        case safety
        case recovery
        case unsupported
    }

    public let mode: RequestedMode
    public let state: EffectiveState
    public let reasonText: String
    /// Whether a session exists. Auto with no session reads "Ready"; an armed Auto session reads "Waiting for agents".
    public let sessionRunning: Bool
    /// False (or unverified display sleep) downgrades Protected presentation.
    public let powerActuationAvailable: Bool
    /// Spec 027: the version of a newer release that the last check found. Nil when there is none.
    public let updateVersion: String?
    /// The installed closed-lid helper is older than the one this app ships (an app update brought a newer helper).
    public let helperUpdateAvailable: Bool
    public let leaseVerified: Bool
    public let lidDisplayText: String?
    /// Replaces the fixed preview notice when set (closed-lid readiness on this Mac).
    public let capabilityText: String?
    public let capabilityAction: CapabilityAction?
    public let tasks: [DashboardTaskRow]
    public let taskSummaryText: String
    public let batteryText: String?
    public let thermalText: String?
    public let temperatureText: String?
    public let sensorDetailsText: String?
    public let cpuText: String?
    public let freshnessText: String?
    public let isStale: Bool
    public let graceRemainingSeconds: Double?
    public let capRemainingSeconds: Double?
    public let completionDelayText: String?
    public let banner: Banner?
    public let bannerMessage: String?
    public let lastSessionText: String?
    public let stopEnabled: Bool
    public let startEnabled: Bool
    public let metrics: [DashboardMetric]
    public let agents: [AgentBadgeState]
    /// Music sources playing now (spec 025). The Dashboard shows each one as a badge, like a working agent.
    public let playingMusic: [MusicSource]
    public let timerMinutes: Int?
    /// Largest finite duration the active session can accept. On battery this
    /// is the stable safety cap, not the shrinking remaining time.
    public let timerMaximumMinutes: Int?
    /// False while the battery limit bounds the session: Infinite would still end there, so Timed offers no Infinite.
    public let timerAllowsInfinite: Bool
    /// Auto only: the battery time limit and what is left of it.
    public let batteryLimitText: String?
    public let sleepDelayMinutes: Int?
    /// Lid open, keep-awake verified and the closed-lid lease unverified: the header says so instead of Unknown.
    public let keepingAwakeWithLidOpen: Bool

    public init(
        mode: RequestedMode = .off,
        state: EffectiveState,
        reasonText: String,
        sessionRunning: Bool = false,
        leaseVerified: Bool = false,
        powerActuationAvailable: Bool = false,
        lidDisplayText: String? = nil,
        capabilityText: String? = nil, capabilityAction: CapabilityAction? = nil, updateVersion: String? = nil,
        helperUpdateAvailable: Bool = false,
        tasks: [DashboardTaskRow] = [],
        taskSummaryText: String? = nil,
        batteryText: String? = nil,
        thermalText: String? = nil,
        temperatureText: String? = nil, sensorDetailsText: String? = nil,
        cpuText: String? = nil,
        freshnessText: String? = nil,
        isStale: Bool = false,
        graceRemainingSeconds: Double? = nil,
        capRemainingSeconds: Double? = nil,
        completionDelayText: String? = nil,
        banner: Banner? = nil,
        bannerMessage: String? = nil,
        lastSessionText: String? = nil,
        stopEnabled: Bool = false, startEnabled: Bool = false, metrics: [DashboardMetric] = DashboardMetric.from(nil), agents: [AgentBadgeState] = [],
        timerMinutes: Int? = nil, timerMaximumMinutes: Int? = nil, timerAllowsInfinite: Bool = true, batteryLimitText: String? = nil,
        sleepDelayMinutes: Int? = nil,
        keepingAwakeWithLidOpen: Bool = false,
        playingMusic: [MusicSource] = []
    ) {
        self.mode = mode
        self.state = state
        self.reasonText = reasonText
        self.sessionRunning = sessionRunning
        self.leaseVerified = leaseVerified
        self.powerActuationAvailable = powerActuationAvailable
        self.lidDisplayText = lidDisplayText
        self.capabilityText = capabilityText; self.capabilityAction = capabilityAction; self.updateVersion = updateVersion
        self.helperUpdateAvailable = helperUpdateAvailable
        self.tasks = tasks
        self.taskSummaryText = taskSummaryText ?? tr("No selected agents reporting work")
        self.batteryText = batteryText
        self.thermalText = thermalText
        self.temperatureText = temperatureText; self.sensorDetailsText = sensorDetailsText
        self.cpuText = cpuText
        self.freshnessText = freshnessText
        self.isStale = isStale
        self.graceRemainingSeconds = graceRemainingSeconds
        self.capRemainingSeconds = capRemainingSeconds
        self.completionDelayText = completionDelayText
        self.banner = banner
        self.bannerMessage = bannerMessage
        self.lastSessionText = lastSessionText
        self.stopEnabled = stopEnabled
        self.startEnabled = startEnabled; self.metrics = isStale ? DashboardMetric.from(nil) : metrics
        self.agents = agents
        self.playingMusic = playingMusic
        self.timerMinutes = timerMinutes; self.timerMaximumMinutes = timerMaximumMinutes
        self.timerAllowsInfinite = timerAllowsInfinite; self.batteryLimitText = batteryLimitText
        self.sleepDelayMinutes = sleepDelayMinutes
        self.keepingAwakeWithLidOpen = keepingAwakeWithLidOpen
    }

    /// Honest empty state: unknown telemetry, no fabricated values.
    public static func unknown(reason: String) -> DashboardData {
        DashboardData(state: .unavailable, reasonText: reason, isStale: true, stopEnabled: false)
    }
}

/// Formats an explicit remaining-seconds value. MASTER style: "1h 42m" for
/// hours, "1:42" below. Never called with a fabricated duration.
func formatCountdown(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded()))
    let hours = total / 3_600
    let minutes = (total % 3_600) / 60
    let secs = total % 60
    if hours > 0 { return trf("%lldh %lldm", hours, minutes) }
    return String(format: "%d:%02d", minutes, secs)
}

/// Compact anchored panel (specs/005-native-ux T002, FR-002/FR-014).
/// Content-driven height with fixed insets; overflow scrolls on small screens.
///
/// Keyboard: native menu navigation exposes options; Esc closes the panel via onExitCommand and the
/// host restores focus to the status item (MenuBarController
/// restoreFocusToStatusItem). VoiceOver: header announces state once;
/// countdown text is NOT announced on change (no live-region spam).
public struct DashboardView: View {
    public let data: DashboardData
    public let onOpenLog: () -> Void
    public let onClose: () -> Void
    public let onModeChange: (@MainActor @Sendable (RequestedMode) -> Void)?
    public let onDurationChange: (@MainActor @Sendable (Int) -> Void)?
    public let durationMinutes: Int
    public let maximumDurationMinutes: Int
    public let sleepDelayMinutes: Int
    public let onSleepDelayChange: (@MainActor @Sendable (Int) -> Void)?
    public let onOpenAgents: (() -> Void)?
    public let onCapabilityAction: ((CapabilityAction) -> Void)?
    /// Spec 027: opens the Updates window, where the install button is.
    public let onOpenUpdates: (() -> Void)?

    public init(data: DashboardData,
        onOpenLog: @escaping () -> Void, onClose: @escaping () -> Void,
        onModeChange: (@MainActor @Sendable (RequestedMode) -> Void)? = nil,
        durationMinutes: Int = 120, onDurationChange: (@MainActor @Sendable (Int) -> Void)? = nil,
        maximumDurationMinutes: Int = 480, sleepDelayMinutes: Int = 2,
        onSleepDelayChange: (@MainActor @Sendable (Int) -> Void)? = nil,
        onOpenAgents: (() -> Void)? = nil, onCapabilityAction: ((CapabilityAction) -> Void)? = nil,
        onOpenUpdates: (() -> Void)? = nil) {
        self.data = data
        self.onOpenLog = onOpenLog; self.onClose = onClose; self.onModeChange = onModeChange
        self.durationMinutes = durationMinutes; self.onDurationChange = onDurationChange
        self.maximumDurationMinutes = maximumDurationMinutes; self.sleepDelayMinutes = sleepDelayMinutes
        self.onSleepDelayChange = onSleepDelayChange; self.onOpenAgents = onOpenAgents
        self.onCapabilityAction = onCapabilityAction
        self.onOpenUpdates = onOpenUpdates
    }
    public var body: some View {
        ViewThatFits(in: .vertical) {
            content.fixedSize(horizontal: false, vertical: true)
            ScrollView { content }
        }.onExitCommand(perform: onClose)
    }
    /// An Infinite session under the battery limit ends at that limit, so it shows as the limit.
    private var timerSelection: Int {
        if durationMinutes == 0 { return data.timerAllowsInfinite ? 0 : maximumDurationMinutes }
        return max(0, min(durationMinutes, maximumDurationMinutes))
    }
    /// Top to bottom: header, reason, closed-lid notice, mode (with its hint while Auto needs an agent), its picker, status chips,
    /// agents, then banner. Hidden when empty: reason, notice (ready Mac), hint (agents selected), picker (no session), agents (none working), banner.
    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            updateNotice
            helperUpdateNotice
            if !data.displayedReasonText.isEmpty {
                Text(data.displayedReasonText).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail).help(data.displayedReasonText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(CamLidAccessibility.IDs.reasonText)
            }
            capabilityNotice
            HStack {
                if let onModeChange {
                    ModeBadges(selected: data.stopEnabled ? data.mode : .off, onSelect: onModeChange, activatesSession: true,
                        autoEnabled: data.hasEnabledAgents)
                        .accessibilityIdentifier(CamLidAccessibility.IDs.dashboardMode)
                } else { Text(trf("Mode: %@", data.mode == .manual ? tr("Timed") : tr(data.mode.rawValue.capitalized))) }
            }
            if !data.hasEnabledAgents { autoNeedsAgentHint }
            durationRow
            sleepDelayRow
            DashboardMetrics(metrics: data.metrics)
            agentsSection
            if let message = data.bannerMessage {
                CamLidStatusLabel(message, systemImage: "exclamationmark.triangle",
                                  tone: .warning, help: message)
            }
        }.padding(10).frame(minWidth: 232, maxWidth: .infinity, alignment: .topLeading)
    }

    /// Under the mode buttons, beside the dimmed Auto: Auto has nothing to watch without a selected agent, so say so there.
    private var autoNeedsAgentHint: some View {
        HStack(spacing: 4) {
            Text(tr("Auto needs an agent selected.")).foregroundStyle(.secondary)
            if let onOpenAgents {
                Button(tr("Choose Agents…"), action: onOpenAgents)
                    .buttonStyle(.link)
                    .help(tr("Open Settings → Agents to choose which agents may delay sleep"))
                    .accessibilityIdentifier("camlid.dashboard.chooseAgents")
            }
        }
        .font(.caption)
    }

    /// Dashboard badges in one A–Z row: working or waiting agents and playing music.
    @ViewBuilder private var agentsSection: some View {
        if !data.dashboardBadges.isEmpty {
            BadgeFlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(data.dashboardBadges) { badge in
                    switch badge {
                    case .agent(let agent): DashboardAgentBadge(agent: agent)
                    case .music(let source): DashboardMusicBadge(source: source)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier(CamLidAccessibility.IDs.taskList)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            if let grace = data.graceRemainingSeconds {
                // Waiting to sleep: the countdown is the status. The icon replaces the "Sleep requested in" label.
                HStack(spacing: 8) {
                    Image(systemName: "moon.zzz").font(.title3).foregroundStyle(.secondary)
                    Text(formatCountdown(grace)).font(.headline).monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(data.graceLabel)
                .accessibilityValue(formatCountdown(grace))
                .accessibilityIdentifier("camlid.dashboard.next")
                .help(data.graceLabel)
            } else if data.presentedState != .completionGrace {
                HStack(spacing: 8) {
                    Image(systemName: data.statusSymbol).font(.title3).foregroundStyle(.secondary)
                    // The same word the menu bar reads to VoiceOver ("Stopped" here used to contradict its "Ready").
                    Text(data.statusTitle).font(.headline)
                        .lineLimit(1).truncationMode(.tail)
                }.accessibilityElement(children: .combine)
                    .accessibilityIdentifier(CamLidAccessibility.IDs.statusHeader)
                    .help(data.statusTitle + (data.displayedReasonText.isEmpty ? "" : ": " + data.displayedReasonText))
            }
            Spacer(minLength: 4)
            Button(action: onOpenLog) { Label(tr("Activity"), systemImage: "clock.arrow.circlepath") }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help(tr("Open Activity Log"))
                .accessibilityIdentifier(CamLidAccessibility.IDs.viewLogButton)
        }
    }

    @ViewBuilder private var durationRow: some View {
        if let onDurationChange, data.stopEnabled, data.mode == .timed || data.mode == .manual {
            HStack(spacing: 8) {
                Label(tr("Duration"), systemImage: "timer").foregroundStyle(.secondary)
                    .help(tr("Timed duration; on battery the choices stop at the battery time limit"))
                Picker(tr("Duration"), selection: Binding(get: { timerSelection }, set: onDurationChange)) {
                    if data.timerAllowsInfinite { Text(tr("∞ Infinite")).tag(0) }
                    ForEach(NumericChoice.presets(.timer).filter { $0 > 0 && $0 <= maximumDurationMinutes }, id: \.self) { value in
                        Text(NumericChoice.label(value, field: .runCap)).tag(value)
                    }
                    if timerSelection != 0, !NumericChoice.presets(.timer).contains(timerSelection) {
                        Text(NumericChoice.label(timerSelection, field: .runCap)).tag(timerSelection)
                    }
                }.labelsHidden().accessibilityLabel(tr("Session duration"))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help(tr("Changing the duration restarts the timer now; battery exposure keeps its original deadline"))
                    .disabled(data.state == .safetyStopped || data.state == .expired)
                    .accessibilityIdentifier("camlid.dashboard.timer")
            }
        }
    }

    @ViewBuilder private var sleepDelayRow: some View {
        if let onSleepDelayChange, data.stopEnabled, data.mode == .auto {
            VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Label(tr("Sleep when done"), systemImage: "moon.zzz").foregroundStyle(.secondary)
                    .help(tr("Auto waits after selected work ends; macOS sleep rules apply"))
                Picker(tr("Sleep when done"), selection: Binding(get: { sleepDelayMinutes }, set: onSleepDelayChange)) {
                    ForEach(NumericChoice.presets(.completionDelay), id: \.self) { minutes in
                        Text(minutes == 0 ? tr("Immediately") : trf("After %lld min", minutes)).tag(minutes)
                    }
                    if !NumericChoice.presets(.completionDelay).contains(sleepDelayMinutes) {
                        Text(trf("After %lld min", sleepDelayMinutes)).tag(sleepDelayMinutes)
                    }
                }.labelsHidden().accessibilityLabel(tr("Auto sleep delay"))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help(tr("Wait this long after selected agents finish, then let the Mac sleep"))
                    .disabled(data.state == .safetyStopped || data.state == .expired)
                    .accessibilityIdentifier("camlid.dashboard.sleepDelay")
            }
            // How long Auto keeps the Mac awake depends on the agents, so the battery limit is named here.
            if let limit = data.batteryLimitText {
                Text(limit).font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("camlid.dashboard.batteryLimit")
            }
            }
        }
    }

    /// Spec 027: a newer release the last check found. The link opens Settings › Updates, where the install button is.
    @ViewBuilder private var updateNotice: some View {
        if let version = data.updateVersion, let onOpenUpdates {
            Button { onOpenUpdates() } label: {
                Label(trf("CamLid %@ is available", version), systemImage: "arrow.down.circle.fill").font(.caption)
            }
            .buttonStyle(.link)
            .help(tr("Opens Settings › Updates, where you can install it"))
            .accessibilityIdentifier("camlid.dashboard.updateNotice")
        }
    }

    /// An app update that ships a newer helper: the new helper's features (Low Power Mode while closed) work only after a
    /// reinstall, which asks for an administrator password. Shown until the helper is reinstalled.
    @ViewBuilder private var helperUpdateNotice: some View {
        if data.helperUpdateAvailable, let onCapabilityAction {
            Button { onCapabilityAction(.reinstallHelper) } label: {
                Label(tr("A newer closed-lid helper is ready to install"), systemImage: "arrow.down.circle.fill").font(.caption)
            }
            .buttonStyle(.link)
            .help(CapabilityAction.reinstallHelper.help)
            .accessibilityIdentifier("camlid.dashboard.helperUpdateNotice")
        }
    }

    /// Readiness is shown only when something is missing; a ready Mac is already said by the status icon.
    @ViewBuilder private var capabilityNotice: some View {
        if !data.powerActuationAvailable && data.capabilityText?.hasPrefix(tr("Closed lid ready")) != true {
            VStack(alignment: .leading, spacing: 4) {
                PreviewBuildNotice(text: data.capabilityText, font: .caption)
                if let action = data.capabilityAction, let onCapabilityAction {
                    Button(action.title) { onCapabilityAction(action) }
                        .buttonStyle(.link).font(.caption)
                        .help(action.help)
                        .accessibilityIdentifier("camlid.dashboard.capabilityAction")
                }
            }
        }
    }
}

/// One row of four chips, or two rows of two when it cannot fit (larger text, a narrow screen). Each chip is as wide as
/// its widest likely value, so the layout never flips because a reading changed width (owner report, 2026-12-03).
struct DashboardMetrics: View {
    let metrics: [DashboardMetric]
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { ForEach(metrics) { metric in metricChip(metric) } }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(metrics) { metric in metricChip(metric) }
            }
        }.accessibilityIdentifier(CamLidAccessibility.IDs.healthRows)
    }

    private func metricChip(_ metric: DashboardMetric) -> some View {
        CamLidMetricChip(value: Self.display(metric.value), systemImage: metric.symbol, detail: metric.detail,
                         attention: metric.attention && metric.value != "Unknown", widest: Self.widest(metric))
    }

    /// "Normal · 44.4°C": each part is translated on its own.
    static func display(_ value: String) -> String {
        value.components(separatedBy: " · ").map { tr($0) }.joined(separator: " · ")
    }

    /// The widest value the chip is likely to show for its current words. Digits are monospaced, so eights stand for any
    /// reading. Only a change of words (a heat level, "Unknown") may change a chip's width, never a new reading.
    static func widest(_ metric: DashboardMetric) -> [String] {
        if metric.id == "lid" { return [tr("Open"), tr("Closed")] }
        let parts = metric.value.components(separatedBy: " · ").map { part in
            part.hasSuffix("°C") ? "88.8°C" : part.hasSuffix("%") ? "100%" : tr(part)
        }
        return [parts.joined(separator: " · ")]
    }
}


public extension DashboardData {
    var timerRemainingSeconds: Double? {
        mode == .timed || mode == .manual ? capRemainingSeconds : nil
    }
    /// Running rows: currently working AND enabled in Settings.
    var workingAgents: [AgentBadgeState] {
        agents.filter { $0.detectionEnabled && $0.workingCount > 0 }.sortedForAgentDisplay()
    }
    /// Waiting rows: enabled, waiting for the user, and not also working.
    /// Shown distinctly; waiting never holds power.
    var waitingAgents: [AgentBadgeState] {
        agents.filter { $0.detectionEnabled && $0.workingCount == 0 && $0.waitingCount > 0 }.sortedForAgentDisplay()
    }
    /// The dashboard shows one scan-friendly A–Z list across both states.
    var listedAgents: [AgentBadgeState] {
        (workingAgents + waitingAgents).sortedForAgentDisplay()
    }
    /// Agents and playing music sources in one A–Z list, as the dashboard shows them.
    internal var dashboardBadges: [DashboardBadge] {
        (listedAgents.map(DashboardBadge.agent) + playingMusic.map(DashboardBadge.music)).sorted { lhs, rhs in
            let order = lhs.title.localizedStandardCompare(rhs.title)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }
    /// Whether the user selected any agent for detection. The empty-state hint shows
    /// only in this case; enabled-but-idle shows no agent section at all.
    var hasEnabledAgents: Bool {
        agents.contains { $0.detectionEnabled }
    }

    var displayedReasonText: String {
        reasonText == AppCoordinator.noSessionReason ? "" : reasonText
    }
    var presentedState: EffectiveState {
        state == .protected && (!leaseVerified || !powerActuationAvailable) ? .unavailable : state
    }
    /// The lid-open header applies only while the closed-lid lease is unverified; a verified lease keeps "Protected".
    var showsLidOpenAwake: Bool { keepingAwakeWithLidOpen && state == .protected && !leaseVerified }
    var statusTitle: String {
        if showsLidOpenAwake { return CamLidAccessibility.StatusStyle.keepingAwakeWithLidOpen.text }
        if presentedState == .ready, mode == .auto, sessionRunning { return tr("Waiting for agents") }
        if presentedState == .completionGrace && !powerActuationAvailable { return tr("Waiting after work") }
        return CamLidAccessibility.StatusStyle.style(for: presentedState).text
    }
    var statusSymbol: String {
        showsLidOpenAwake ? CamLidAccessibility.StatusStyle.keepingAwakeWithLidOpen.symbolName
            : CamLidAccessibility.StatusStyle.style(for: presentedState).symbolName
    }
    var graceLabel: String { powerActuationAvailable ? tr("Sleep requested in") : tr("Delay remaining") }
}

extension NSHostingController where Content == DashboardView {
    /// Measure this exact view at its display width, including optional rows and wrapped hints.
    func dashboardContentSize(width: CGFloat, maximumHeight: CGFloat) -> NSSize {
        let measured = sizeThatFits(in: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        return NSSize(width: width, height: min(ceil(measured.height), maximumHeight))
    }
}

#Preview(tr("Unknown telemetry")) {
    DashboardView(data: .unknown(reason: tr("Readings unavailable")), onOpenLog: {}, onClose: {})
        .frame(width: 390, height: 300)
}

#Preview(tr("Sleep when done")) {
    DashboardView(data: DashboardData(mode: .auto, state: .completionGrace,
        reasonText: tr("Preview session"), graceRemainingSeconds: 90, stopEnabled: true),
        onOpenLog: {}, onClose: {})
        .frame(width: 390, height: 360)
}
