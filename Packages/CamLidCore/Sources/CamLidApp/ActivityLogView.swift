import SwiftUI
import CamLidCore

/// Filter for the activity timeline. Injected alongside the snapshot rows;
/// matching is local and case-insensitive.
public struct ActivityFilter: Sendable, Equatable {
    public var query: String
    public var sessionPseudonym: String?
    public var reasonCode: String?
    public var category: ActivityCategory?

    public init(
        query: String = "",
        sessionPseudonym: String? = nil,
        reasonCode: String? = nil,
        category: ActivityCategory? = nil
    ) {
        self.query = query
        self.sessionPseudonym = sessionPseudonym
        self.reasonCode = reasonCode
        self.category = category
    }

    public var isActive: Bool {
        !query.isEmpty || sessionPseudonym != nil || reasonCode != nil || category != nil
    }

    public func matches(_ record: StoredTransition) -> Bool {
        if let sessionPseudonym, record.sessionID != sessionPseudonym { return false }
        if let reasonCode, !record.reasonCodes.contains(reasonCode) { return false }
        if let category, record.category != category { return false }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }
        let words = [record.sessionID ?? "", record.previousState?.rawValue ?? "",
            record.newState.rawValue, record.category.rawValue, record.providerKind ?? "",
            ActivityPresentation.title(record)] + record.reasonCodes + record.reasonCodes.map(ActivityPresentation.readableReason)
        return words.joined(separator: " ").lowercased().contains(needle)
    }

}

/// Spec 028 FR-005: dates follow the chosen language. Each language keeps one formatter, so a row does not build one.
private func activityDateString(_ date: Date) -> String {
    (Localization.isVietnamese ? activityDateFormatterVietnamese : activityDateFormatterSystem).string(from: date)
}
private let activityDateFormatterSystem = makeActivityDateFormatter(Locale.current)
private let activityDateFormatterVietnamese = makeActivityDateFormatter(Locale(identifier: "vi_VN"))
private func makeActivityDateFormatter(_ locale: Locale) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.dateStyle = .short
    formatter.timeStyle = .medium
    return formatter
}

/// Retains the last readable snapshot while a newer request is pending.
/// Request identity prevents late replies from replacing a newer read.
struct ActivitySnapshot: Sendable {
    private(set) var records: [StoredTransition] = []
    private(set) var error: String?
    private(set) var outcome: String?
    private(set) var isLoading = true
    private var requestID: UUID?

    mutating func beginRead(_ id: UUID) {
        requestID = id; isLoading = true; error = nil
    }
    @discardableResult mutating func completeRead(_ id: UUID, records: [StoredTransition],
                                                  error: String?, outcome: String?) -> Bool {
        guard requestID == id else { return false }
        requestID = nil; isLoading = false
        if error == nil { self.records = records }
        self.error = error; self.outcome = outcome
        return true
    }
}

/// Searchable session/reason timeline (specs/005-native-ux T008, FR-016).
/// Binds to ActivityStore snapshots injected by the host (`transitions` +
/// `filter`); the view owns no storage. Export shows a pseudonymized preview
/// note; delete requires explicit confirmation and reports the tombstone
/// receipt count via `onDeleteResult`.
public struct ActivityLogView: View {
    static func preferredHeight(recordCount: Int, hasError: Bool) -> CGFloat {
        min(480, max(220, 112 + CGFloat(min(6, max(0, recordCount))) * 52 + (hasError ? 64 : 0)))
    }
    public let transitions: [StoredTransition]
    public let storageError: String?
    public let outcome: String?
    public let isLoading: Bool
    public let onRefresh: () -> Void
    public let onExportRedacted: () -> Void
    public let onDeleteSession: (String) -> Void
    public let onDeleteAll: () -> Void
    public let onDeleteResult: (DeletionReceipt) -> Void

    @State private var filter = ActivityFilter()
    @State private var pendingSessionDelete: String?
    @State private var confirmingDeleteAll = false
    @State private var lastReceiptText: String?
    @State private var showsSensorUpdates = false

    public init(
        transitions: [StoredTransition],
        storageError: String? = nil, outcome: String? = nil, isLoading: Bool = false,
        onRefresh: @escaping () -> Void = {},
        onExportRedacted: @escaping () -> Void,
        onDeleteSession: @escaping (String) -> Void,
        onDeleteAll: @escaping () -> Void,
        onDeleteResult: @escaping (DeletionReceipt) -> Void = { _ in }
    ) {
        self.transitions = transitions
        self.storageError = storageError; self.outcome = outcome
        self.isLoading = isLoading; self.onRefresh = onRefresh
        self.onExportRedacted = onExportRedacted
        self.onDeleteSession = onDeleteSession
        self.onDeleteAll = onDeleteAll
        self.onDeleteResult = onDeleteResult
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            filterBar
            if !transitions.isEmpty {
                summaryRow
            }
            if storageError != nil {
                errorBanner
            }
            if isLoading && transitions.isEmpty {
                ProgressView(tr("Loading activity…"))
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("camlid.activity.loading")
            } else if transitions.isEmpty {
                if storageError == nil { emptyState }
            } else if filtered.isEmpty && !isLoading {
                filteredEmptyState
            } else if !filtered.isEmpty {
                List(ActivityPresentation.collapsed(filtered), id: \.record.id) { run in
                    row(run.record, repeats: run.count)
                }
                .listStyle(.plain)
                .frame(minHeight: 120, maxHeight: .infinity)
                .accessibilityIdentifier(CamLidAccessibility.IDs.activityList)
            }
            if let receipt = outcome.map(Localization.display) ?? lastReceiptText {
                Text(receipt).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(minWidth: 560, minHeight: 200, maxHeight: .infinity, alignment: .topLeading)
        .alert(
            tr("Delete this session's history?"),
            isPresented: Binding(
                get: { pendingSessionDelete != nil },
                set: { if !$0 { pendingSessionDelete = nil } }
            )
        ) {
            Button(tr("Cancel"), role: .cancel) { pendingSessionDelete = nil }
            Button(tr("Delete"), role: .destructive) {
                if let session = pendingSessionDelete {
                    onDeleteSession(session)
                    pendingSessionDelete = nil
                }
            }
            .disabled(isLoading || storageError != nil)
        } message: {
            Text(tr("This permanently removes the session’s activity. You cannot undo this action."))
        }
        .alert(tr("Delete all history?"), isPresented: $confirmingDeleteAll) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Delete everything"), role: .destructive) { onDeleteAll() }
                .disabled(isLoading || storageError != nil)
        } message: {
            Text(tr("This permanently removes all local activity. Export a redacted copy first if you want to keep it."))
        }
    }

    private var summaryRow: some View {
        HStack(spacing: 8) {
            Text(countText).font(.caption).foregroundStyle(.secondary)
            if isLoading {
                ProgressView().controlSize(.mini)
                Text(tr("Refreshing…")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if hiddenSensorCount > 0 {
                Button(trf("Show %lld routine updates", hiddenSensorCount)) { showsSensorUpdates = true }
                    .buttonStyle(.link).font(.caption)
                    .help(tr("Sensor availability changes and repeated agent checks are routine and hidden by default"))
            } else if showsSensorUpdates && sensorCount > 0 && !filter.isActive {
                Button(tr("Hide routine updates")) { showsSensorUpdates = false }
                    .buttonStyle(.link).font(.caption)
            }
        }
        .accessibilityIdentifier("camlid.activity.count")
    }

    private var errorBanner: some View {
        CamLidNoticeCard(
            tone: .warning, systemImage: "exclamationmark.triangle.fill",
            title: transitions.isEmpty ? tr("History could not be read.") : tr("History could not be refreshed. Showing previously loaded activity."),
            message: tr("Your saved activity hasn’t changed. Check available storage and try again."),
            actionTitle: tr("Retry"), onAction: onRefresh
        )
        .accessibilityIdentifier("camlid.activity.error")
    }

    private var emptyState: some View {
        CamLidEmptyState(
            systemImage: "clock.arrow.circlepath", title: tr("No activity yet"),
            message: tr("Session, safety and agent changes will appear here."),
            actionTitle: tr("Refresh"), onAction: onRefresh
        )
    }

    private var filteredEmptyState: some View {
        CamLidEmptyState(
            systemImage: "line.3.horizontal.decrease.circle",
            title: hiddenSensorCount > 0 ? tr("Only routine updates are available.") : tr("No events match these filters."),
            actionTitle: hiddenSensorCount > 0 ? tr("Show Sensor Updates") : (filter.isActive ? tr("Clear Filters") : nil),
            onAction: {
                if hiddenSensorCount > 0 { showsSensorUpdates = true }
                else if filter.isActive { filter = ActivityFilter() }
            }
        )
    }

    // MARK: - Filter

    private var filterBar: some View {
        VStack(spacing: 8) {
            HStack {
                TextField(tr("Search activity"), text: $filter.query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(tr("Search activity"))
                    .accessibilityIdentifier(CamLidAccessibility.IDs.activitySearch)
                if filter.isActive { Button(tr("Clear")) { filter = ActivityFilter() } }
            }
            HStack {
                Picker(tr("Type"), selection: $filter.category) {
                    Text(tr("All activity")).tag(nil as ActivityCategory?)
                    ForEach(ActivityCategory.allCases, id: \.self) { category in
                        Text(ActivityPresentation.categoryName(category)).tag(category as ActivityCategory?)
                      }
                  }.frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("camlid.activity.category")
                    .help(tr("Filter activity by event type"))
                Picker(tr("Reason"), selection: $filter.reasonCode) {
                    Text(tr("All reasons")).tag(nil as String?)
                    ForEach(allReasonCodes, id: \.self) { code in
                        Text(ActivityPresentation.readableReason(code)).tag(code as String?)
                      }
                  }
                .frame(maxWidth: .infinity, alignment: .leading).help(tr("Filter activity by reason"))
                Button(tr("Export…"), action: onExportRedacted)
                    .disabled(isLoading || storageError != nil || transitions.isEmpty)
                    .help(tr("Export a copy with pseudonymized identifiers and no prompts, code or transcripts"))
                    .accessibilityIdentifier(CamLidAccessibility.IDs.activityExport)
                Menu {
                    Button(tr("Refresh"), action: onRefresh).disabled(isLoading)
                    Divider()
                    Toggle(tr("Include routine updates"), isOn: $showsSensorUpdates)
                    Divider()
                    Button(tr("Delete all history…"), role: .destructive) { confirmingDeleteAll = true }
                        .disabled(isLoading || storageError != nil || transitions.isEmpty)
                        .accessibilityIdentifier(CamLidAccessibility.IDs.activityDelete)
                  } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel(tr("Activity actions"))
                    .help(tr("Refresh or delete local activity"))
            }
        }
    }


    private var countText: String {
        if filter.isActive || hiddenSensorCount > 0 {
            return trf("%lld of %lld events", filtered.count, transitions.count)
        }
        return transitions.count == 1 ? tr("1 event") : trf("%lld events", transitions.count)
    }

    private func relativeTimestamp(_ date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 60 { return tr("Just now") }
        if seconds < 3_600 { return trf("%lldm ago", seconds / 60) }
        if seconds < 86_400 { return trf("%lldh ago", seconds / 3_600) }
        return trf("%lldd ago", seconds / 86_400)
    }

    private var allReasonCodes: [String] {
        Array(Set(transitions.flatMap(\.reasonCodes))).sorted()
    }

    private var sensorCount: Int {
        transitions.filter(filter.matches).filter(ActivityPresentation.isRoutineSensorUpdate).count
    }

    private var hidesSensorUpdates: Bool {
        !filter.isActive && !showsSensorUpdates && sensorCount > 0
    }

    private var hiddenSensorCount: Int {
        hidesSensorUpdates ? sensorCount : 0
    }

    private var filtered: [StoredTransition] {
        var rows = transitions.filter(filter.matches).sorted { $0.timestamp > $1.timestamp }
        if hidesSensorUpdates {
            rows.removeAll(where: ActivityPresentation.isRoutineSensorUpdate)
        }
        return rows
    }

    private func row(_ record: StoredTransition, repeats: Int = 1) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 4) {
                if [ActivityCategory.configuration, .enrollment].contains(record.category), !record.reasonCodes.isEmpty {
                    Text(record.reasonCodes.map(ActivityPresentation.readableReason).joined(separator: ", "))
                }
                Text(tr("State: ") + CamLidAccessibility.StatusStyle.style(for: record.newState).text)
                if let provider = record.providerKind { Text(tr("Agent: ") + provider.capitalized) }
                if let cleanup = record.cleanupOutcome { Text(tr("Cleanup: ") + cleanup.rawValue) }
                if let session = record.sessionID {
                    HStack {
                        Text(tr("Session: ") + session).textSelection(.enabled)
                        Spacer()
                        Button(tr("Delete session…"), role: .destructive) { pendingSessionDelete = session }
                            .buttonStyle(.link)
                            .disabled(isLoading || storageError != nil)
                    }
                }
                if !record.reasonCodes.isEmpty {
                    Text(tr("Reason codes: ") + record.reasonCodes.joined(separator: ", ")).textSelection(.enabled)
                }
            }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 4)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: ActivityPresentation.symbol(record))
                    .font(.callout)
                    .foregroundStyle(ActivityPresentation.isAttention(record) ? Color.orange : Color.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(ActivityPresentation.title(record)).font(.body)
                        if repeats > 1 {
                            Text("×\(repeats)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                .help(trf("%lld identical events in a row; the newest is shown", repeats))
                                .accessibilityLabel(trf("%lld times", repeats))
                        }
                        Spacer()
                        Text(relativeTimestamp(record.timestamp))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            .help(activityDateString(record.timestamp))
                    }
                    // A second line only when it says something the title doesn't.
                    let detail = record.summary.map(ActivityPresentation.summaryText)
                        ?? record.reasonCodes.map(ActivityPresentation.readableReason).joined(separator: ", ")
                    if ![ActivityCategory.configuration, .enrollment].contains(record.category),
                       ActivityPresentation.agentState(record) == nil, detail != ActivityPresentation.title(record) {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }.disclosureGroupStyle(RowDisclosureStyle()).padding(.vertical, 3)
    }

    /// Hosts feed the returned receipt back here to surface the count.
    public func receiptText(_ receipt: DeletionReceipt) -> String {
        trf("Deleted %lld record(s) (%@) at %@.", receipt.removedCount, receipt.scope.rawValue, activityDateString(receipt.deletedAt))
    }
}

/// Labels are a presentation layer; stored categories, reasons and states stay intact.
enum ActivityPresentation {
    /// Consecutive identical events (same title, state, agent, session and reasons) shown once with a count.
    /// `rows` is newest first; the newest of each run represents it.
    static func collapsed(_ rows: [StoredTransition]) -> [(record: StoredTransition, count: Int)] {
        var runs: [(record: StoredTransition, count: Int)] = []
        for row in rows {
            if let last = runs.last?.record, last.category == row.category, last.newState == row.newState,
               last.providerKind == row.providerKind, last.sessionID == row.sessionID,
               last.reasonCodes == row.reasonCodes, title(last) == title(row) {
                runs[runs.count - 1].count += 1
            } else { runs.append((row, 1)) }
        }
        return runs
    }
    static func categoryName(_ category: ActivityCategory) -> String {
        switch category {
        case .stateTransition: tr("Session state")
        case .safetyStop: tr("Safety stops")
        case .grace: tr("Sleep when done")
        case .capExpiry: tr("Session limit")
        case .recovery: tr("Recovery")
        case .enrollment: tr("Agent activity")
        case .configuration: tr("Settings & sensors")
        case .summary: tr("Session summaries")
        }
    }
    /// Hidden by default: sensor availability flips, and the per-poll agent checks older builds recorded.
    static func isRoutineSensorUpdate(_ record: StoredTransition) -> Bool {
        record.reasonCodes == ["agentObservation"] || record.category == .configuration && record.reasonCodes.contains {
            $0 == "lidAvailabilityChanged" || $0 == "temperatureAvailabilityChanged"
        }
    }
    /// "orca:working" → "Orca: Working".
    static func agentState(_ record: StoredTransition) -> String? {
        guard record.reasonCodes.first == "agentStateChanged", record.reasonCodes.count > 1 else { return nil }
        let parts = record.reasonCodes[1].split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let name = AgentProviderCatalog.info(for: parts[0])?.title ?? parts[0].capitalized
        // Spec 037 FR-005: the signal that decided "working".
        let signal = record.reasonCodes.first { $0.hasPrefix("signal:") }.map { String($0.dropFirst("signal:".count)) }
        let label: String? = switch signal {
        case "cpu": tr("CPU")
        case "gpu": tr("GPU")
        case "files": tr("session files")
        case "ui": tr("chat panel")
        default: nil
        }
        return name + ": " + parts[1].capitalized + (label.map { " (" + $0 + ")" } ?? "")
    }
    static func isAttention(_ record: StoredTransition) -> Bool {
        record.category == .safetyStop || record.category == .capExpiry || record.category == .recovery
    }
    static func symbol(_ record: StoredTransition) -> String {
        if record.reasonCodes.first == "agentStateChanged", record.reasonCodes.count > 1 {
            switch record.reasonCodes[1].split(separator: ":").last?.lowercased() {
            case "working": return "play.circle"
            case "idle": return "pause.circle"
            case "waiting": return "hourglass"
            case "unknown": return "questionmark.circle"
            default: break
            }
        }
        if record.reasonCodes.contains("temperatureAvailabilityChanged") { return "thermometer" }
        if record.reasonCodes.contains("lidAvailabilityChanged") { return "laptopcomputer" }
        switch record.category {
        case .stateTransition: return "arrow.left.arrow.right"
        case .safetyStop: return "exclamationmark.triangle.fill"
        case .grace: return "moon.zzz"
        case .capExpiry: return "timer"
        case .recovery: return "arrow.counterclockwise"
        case .enrollment: return "person.2"
        case .configuration: return "slider.horizontal.3"
        case .summary: return "list.bullet.rectangle"
        }
    }

    /// Spec 040: "Auto · 1h 12m · lid closed 48m · battery 80% → 62% · Claude Code · 1 pause · Stopped".
    static func summaryText(_ summary: SessionSummary) -> String {
        func duration(_ seconds: Int) -> String {
            seconds >= 3_600 ? trf("%lldh %lldm", seconds / 3_600, seconds % 3_600 / 60) : trf("%lld min", seconds / 60)
        }
        var parts = [summary.mode == .manual ? tr("Timed") : tr(summary.mode.rawValue.capitalized), duration(summary.durationSeconds)]
        if summary.lidClosedSeconds >= 60 { parts.append(trf("lid closed %@", duration(summary.lidClosedSeconds))) }
        if let start = summary.batteryStartPercent, let end = summary.batteryEndPercent {
            parts.append(trf("battery %lld%% → %lld%%", start, end))
        }
        if !summary.agents.isEmpty { parts.append(summary.agents.joined(separator: ", ")) }
        if summary.pauses > 0 { parts.append(summary.pauses == 1 ? tr("1 pause") : trf("%lld pauses", summary.pauses)) }
        parts.append(readableReason(summary.endReason))
        return parts.joined(separator: " · ")
    }
    static func title(_ record: StoredTransition) -> String {
        if record.summary != nil { return tr("Session summary") }
        if let agent = agentState(record) { return agent }
        if ![ActivityCategory.configuration, .enrollment].contains(record.category),
            let previous = record.previousState, previous != record.newState {
            return CamLidAccessibility.StatusStyle.style(for: previous).text + " → "
                + CamLidAccessibility.StatusStyle.style(for: record.newState).text
        }
        return record.reasonCodes.first.map(readableReason) ?? record.category.rawValue.capitalized
    }

    static func readableReason(_ code: String) -> String {
        if code.hasPrefix("exitStatus:") { return trf("Command exited with status %@", String(code.dropFirst("exitStatus:".count))) }
        if code.hasPrefix("source:") {
            switch code.dropFirst("source:".count) {
            case "cli": return tr("From the command line")
            case "shortcuts": return tr("From Shortcuts")
            case "url": return tr("From a camlid:// link")
            default: return tr("From CamLid")
            }
        }
        if code.hasPrefix("durationSeconds:") { return trf("Command ran for %@ s", String(code.dropFirst("durationSeconds:".count))) }
        switch code {
        case "agentToolFailed": return tr("Agent tool failed; turn outcome is separate")
        case "backendUnverified": return tr("Closed-lid backend unavailable")
        case "agentEvent": return tr("Agent activity updated")
        case "sleepBlocked": return tr("Sleep request blocked")
        case "configApplied": return tr("Settings updated")
        case "modeChanged": return tr("Mode changed")
        case "appLaunched": return tr("CamLid opened")
        case "appQuitNoOwnedPower": return tr("CamLid quit without a session")
        case "onboardingComplete": return tr("Welcome completed")
        case "sessionStarted": return tr("Session started")
        case "sessionStopped": return tr("Session stopped")
        case "modeOff": return tr("Mode turned off")
        case "agentStateChanged": return tr("Agent state changed")
        case "agentObservation": return tr("Agent checked")
        case "sessionTimerChanged": return tr("Timer changed")
        case "sessionSleepDelayChanged": return tr("Sleep when done changed")
        case "lidAvailabilityChanged": return tr("Lid reading availability changed")
        case "temperatureAvailabilityChanged": return tr("Temperature availability changed")
        case "batteryFloor": return tr("Battery below minimum")
        case "sessionPaused": return tr("Session paused")
        case "sessionResumed": return tr("Session resumed")
        case "phoneAlertDropped": return tr("Phone alert not sent")
        case "phoneAlertsOn": return tr("Phone alerts turned on")
        case "lowPowerOn": return tr("Low Power Mode turned on by CamLid")
        case "lidCloseLocked": return tr("Screen locked by CamLid when the lid closed")
        case "lidCloseMuted": return tr("Speakers muted by CamLid while the lid is closed")
        case "lidOpenUnmuted": return tr("Speakers unmuted by CamLid")
        case "lidMuteFailed": return tr("Speakers couldn’t be muted")
        case "lidUnmuteFailed": return tr("Speakers couldn’t be unmuted; check the volume")
        case "lowPowerOff": return tr("Low Power Mode turned off by CamLid")
        case "lowPowerChangedElsewhere": return tr("Low Power Mode was turned off elsewhere; CamLid left it")
        case "lowPowerUnavailable": return tr("Low Power Mode couldn’t be changed on this Mac")
        case "lowPowerNeedsHelperUpdate": return tr("Reinstall the closed-lid helper to use Low Power Mode while closed")
        case "phoneAlertsOff": return tr("Phone alerts turned off")
        case "phoneAlertsCleared": return tr("Phone alert secrets removed")
        case "warningBatteryFloor": return tr("Warning: battery near the minimum")
        case "warningTimedEnd": return tr("Warning: Timed session ends in 10 minutes")
        case "warningBatteryHeat": return tr("Warning: battery warm")
        case "urlRefused": return tr("camlid:// link refused")
        case "urlInvalid": return tr("The link is not a CamLid link")
        case "urlUnknownAction": return tr("The link asks for an action CamLid does not take")
        case "urlInvalidParameter": return tr("The link has a parameter CamLid does not take")
        case "urlInvalidDuration": return tr("The link's length is not 5 minutes to 8 hours")
        case "urlDurationOverLimit": return tr("The link's length is over the session limit")
        case "paused": return tr("Paused")
        case "resumeRefused": return tr("Resume refused")
        case "pauseEnded": return tr("Pause ended")
        case "sessionSummary": return tr("Session summary")
        case "endedByRecovery": return tr("Ended by recovery at the next launch")
        case "batteryHot": return tr("Battery too hot with the lid closed")
        case "batteryCooling": return tr("Battery still cooling after a heat stop")
        case "batteryTemperatureUnknown": return tr("Battery temperature unavailable")
        case "notCharging": return tr("AC power required")
        case "thermalCritical": return tr("Critical thermal pressure")
        case "cliQuit": return tr("Quit from the command line")
        case "appQuit": return tr("CamLid quit")
        case "releaseComplete": return tr("Sleep setting restored")
        case "graceExpired": return tr("Sleep when done finished")
        case "sleepRequested": return tr("Sleep requested")
        case "capReached": return tr("Time limit reached")
        case "cpuSustained", "cpuStop": return tr("CPU stayed busy")
        case "configWriteFailed": return tr("Settings could not be saved")
        case "configConflict": return tr("Settings changed elsewhere")
        case "configCommitUnconfirmed": return tr("Settings write unconfirmed")
        case "untestedConfigurationAccepted": return tr("Untested Mac allowed")
        case "untestedConfigurationWithdrawn": return tr("Untested Mac no longer allowed")
        case "safetyLatched": return tr("Stopped by safety")
        case "lastTaskStopped": return tr("Last agent task stopped")
        case "gracePending": return tr("Waiting to sleep")
        case "commandStarted": return tr("Command started")
        case "commandFinished": return tr("Command finished")
        default: return code.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).capitalized
        }
    }
}

#Preview(tr("Loading activity")) {
    ActivityLogView(transitions: [], isLoading: true,
                    onExportRedacted: {}, onDeleteSession: { _ in }, onDeleteAll: {})
}

#Preview(tr("Unavailable history")) {
    ActivityLogView(transitions: [], storageError: tr("Read unavailable"),
                    onExportRedacted: {}, onDeleteSession: { _ in }, onDeleteAll: {})
}
