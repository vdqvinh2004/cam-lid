import AppKit
import CamKit
import CamLidCore
import CamLidCLI
import Darwin

/// Live application coordinator (F01 remediation). Hosts the implemented views
/// with real local state: atomic validated file preferences,
/// a real ActivityStore recording genuine local transitions, and live
/// PolicyEngine/SafetyPolicy evaluation on a 1s tick.
///
/// HONESTY BOUNDARY: host power is actuated only through the closed-lid helper, and only when a qualified
/// support row matches (`QualifiedSupportRows`, empty in shipped code) or the user accepted this untested Mac, the user opted in and
/// the helper is installed. Otherwise there is no backend, telemetry is read-only, every surface carries the
/// preview banner and closed-lid arming is refused.
/// Start creates a *preview* session so grace/safety/cap transitions are
/// observable and recorded — safety immediately latches on unknown sensors,
/// which is the correct unknown-is-not-healthy behavior, not a bug.
enum TerminationDrainDecision {
    enum Choice: Equatable {
        case keepOpen
        case quitWithoutPendingHistory
    }

    static func shouldTerminate(
        editorSettled: Bool,
        settingsInstallSettled: Bool,
        historyDrained: Bool,
        choice: Choice? = nil
    ) -> Bool {
        if choice == .keepOpen { return false }
        let fullyDrained = editorSettled && settingsInstallSettled && historyDrained
        return fullyDrained || choice == .quitWithoutPendingHistory
    }
}

@MainActor
public final class AppCoordinator: NSObject, NSApplicationDelegate, MenuBarActions {
    private let menuBar = MenuBarController()
    private(set) var config: Configuration = (try? Configuration()) ?? uncheckedDefaultConfig()
    let history: AsyncHistoryRecorder
    private let sensors = LiveSensorProvider()
    private let healthReader: (() -> HealthSnapshot)?
    let loginItem: CamLoginItem
    /// True for a QA copy: its folders, helper, login item and shortcut are its own (see `StateLocations`).
    let isQACopy: Bool
    let helper: HelperController
    private var holdReconciler = PowerHoldReconciler()
    private var holdTransport: (any PowerHoldTransport)?
    private let keepAwake = KeepAwakeAssertion()
    /// Spec 023: the display option's assertion, and the setting it reads when a session starts (D2).
    private let displayAwake = KeepAwakeAssertion(system: .live(assertionType: "PreventUserIdleDisplaySleep"),
        reason: KeepAwakeAssertion.displayReason)
    private var displayChoice = DisplaySleepChoice()
    /// Spec 025: the music hold. Its switches are preferences, set from Settings.
    private var musicHold = MusicPlaybackHold()
    private(set) var musicHolding: Set<MusicSource> = []
    /// Whether the general audio hold is holding the Mac awake now (spec 029), as `status` reports it.
    private(set) var audioHoldingNow = false
    /// Spec 029: the "Any audio" rule, and the display names of the processes it holds for (empty while it does not hold).
    private var anyAudio = AudioOutputHold()
    private var anyAudioNames: [String] = []
    /// Wall-clock budget for one settings write (spec 024). The app keeps 0.7 s; the test fixtures raise it, because a
    /// budget that short fails under CPU load and the tests then report a save that did not happen.
    var settingsWriteBudget: Double = 0.7
    /// The same for one history read, export or delete behind `camlid logs`.
    var historyBudget: Double = 0.7
    /// Wall-clock budget for a control reply, which waits on the main actor. The app keeps 0.8 s; the control tests raise
    /// it, because other main-actor work under load can exceed it and the test then reports the service as unavailable.
    var controlAllowance: Double = 0.8
    static func musicKey(_ source: MusicSource) -> String { "CamLidMusicHold." + source.rawValue }
    /// Spec 029: the "Any audio" chip. Off by default.
    static let anyAudioKey = "CamLidAnyAudioHold"
    /// Spec 028: the language choice, System by default.
    static let languageKey = "CamLidLanguage"
    var language: CamLanguageChoice { CamLanguageChoice(rawValue: preferences.string(forKey: Self.languageKey) ?? "") ?? .system }
    private let shortcut = GlobalHotKey()
    private var commandAdmissions = CommandAdmissions()
    /// Identifies this app instance in admissions: a relaunch makes older receipts stale.
    private let instanceID = UUID().uuidString
    private let instanceGeneration: UInt64 = 1
    private let makeHoldTransport: () -> any PowerHoldTransport
    /// Support row that qualifies closed-lid actuation on this Mac and OS build, or nil. `QualifiedSupportRows`
    /// is empty today, so the helper is never asked to hold power in a shipped build.
    private let closedLidSupportRow: () -> String?
    private let systemIdentity: () -> (model: String?, osBuild: String?)
    private static let untestedAcknowledgementKey = "CamLidUntestedClosedLidAcknowledgement"
    let outcomeNotifications: OutcomeNotifications
    /// Spec 036: opt-in ntfy and Telegram alerts, fed by the notifications CamLid admits.
    let phoneAlerts: PhoneAlerts
    private let permissions: AppPermissions
    private(set) var latestHealth: HealthSnapshot?
    private var latestReason: String?
    /// Set by each policy evaluation: the last decision had unclear agent state, which the countdown reason line names.
    private var graceUnclear = false
    private var sensorAvailability: [String: String] = [:]
    private var omittedHistoryRecords = 0
    private var lastReportedEvidenceRejection: String?
    private var terminationHistorySealed = false
    private var terminationConfirmed = false
    private var terminationDeferredHistory: [StoredTransition] = []

    /// Set only here and in `AppCoordinator+SessionSummary.swift`.
    var session: ProtectionSession? {
        didSet { if oldValue?.id != session?.id { sessionReplaced(old: oldValue) } }
    }
    /// Spec 040: the running session's totals, and why it ends when the code that ends it knows better than its state.
    var sessionTally: SessionTally?
    var sessionEndReason: String?
    /// Where the running session was started from (spec 039 FR-005).
    var sessionSource: SessionSource = .ui
    /// Spec 036: the warnings each session has had.
    var sessionWarnings = SessionWarnings()
    /// The refusal of the last phone-alert change from Settings, shown under the section until the next change.
    var phoneAlertsNotice: String?
    /// Spec 038: the helper's last Low Power Mode report, and the session already told its helper needs an update.
    var helperLowPower: String?
    var lowPowerUpdateNotedSession: String?
    var lastTallySave = -Double.infinity
    private var sessionBatteryDeadline: Double?
    private var sessionTimerMinutes: Int?
    private var sessionSleepDelayMinutes: Int?
    private var agents = RuntimeAgentStore()
    private let controlServer: LocalControlServer
    let preferences: any PreferenceStore
    private let configURL: URL
    private let settingsWriter: @Sendable (Data, URL) throws -> Void
    private let settingsInstaller: @Sendable (URL, URL) throws -> Void
    private let settingsInstallTimeout: PreferenceWritePreparer.TimeoutScheduler
    private lazy var settingsPreparer = PreferenceWritePreparer(writer: settingsWriter, installer: settingsInstaller,
        scheduleInstallTimeout: settingsInstallTimeout)
    private var settingsInstallToken: UUID?
    private var settingsPreparationCount = 0
    var hasPendingSettingsInstallation: Bool { settingsInstallToken != nil }
    var hasPendingSettingsWork: Bool { settingsPreparationCount > 0 || hasPendingSettingsInstallation }
    private(set) var revision = 1
    private var safety = SafetyPolicy()
    private var cpu = CPUObserver()
    private var lastReportedState: EffectiveState = .off
    private var timer: Timer?
    private var thermalObserver: NSObjectProtocol?
    private var orcaUIIssue: String? = "accessibilityObservationRemoved"
    private var orcaUIReadDiagnostics = OrcaUIReadDiagnostics()
    private var orcaMetadataTracker = OrcaUITracker()
    private var orcaMetadataPolling = false
    private var lastOrcaMetadataPoll = -Double.infinity
    private var lastOrcaMetadataSuccess = -Double.infinity
    private var orcaMetadataIssue = "orcaMetadataNotObserved"
    /// Orca's last `status` reply and when it was read; reused for a minute (`orcaStatusReuseSeconds`).
    private var orcaStatusCache: (bytes: Data, readAt: Double)?
    static let orcaStatusReuseSeconds = 60.0
    private var orcaMetadataEpoch = UUID()
    /// Orca is queried twice per poll, each query a CLI spawn of about 0.11 s of CPU. A poll runs every 15 s while Orca is
    /// open and never while it is closed. The state is stale only after three polls without a good reply, the same window
    /// the snapshot resolver uses.
    static let orcaMetadataPollSeconds = OrcaHostResolver.pollSeconds
    static let orcaMetadataStaleSeconds = OrcaHostResolver.staleSeconds
    static let orcaBundleIdentifier = "com.stablyai.orca"
    /// Whether a poll is due: Orca open, and the last poll at least one poll interval ago.
    static func orcaPollDue(orcaRunning: Bool, sinceLastPoll: Double) -> Bool {
        orcaRunning && sinceLastPoll >= orcaMetadataPollSeconds
    }
    /// Whether Orca is open. Listing every running app on each refresh cost about 0.1 s of main-thread time a minute
    /// (sampled 2026-12-01), so the answer is kept and updated when macOS says an app launched or quit.
    private var orcaAppRunningCache: Bool?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var orcaAppRunning: Bool {
        if let orcaAppRunningCache { return orcaAppRunningCache }
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.orcaBundleIdentifier).isEmpty
        orcaAppRunningCache = running
        return running
    }
    private var lastOrcaReportedProviders: Set<String> = []
    private var processPolling = false
    private var lastProcessPoll = -Double.infinity
    private var lastProcessSuccess = -Double.infinity
    private var lastProcessObservation = -Double.infinity
    private var processCandidates: [ProcessCandidate] = []
    /// Agent processes found running inside Orca, whatever their provider: their presence counts under Orca.
    private var orcaRunAgentCount = 0
    /// Agent processes that belong to an editor (no terminal, under its helper), per editor provider.
    private var ideRunAgentCounts: [String: Int] = [:]
    /// Editors whose own CPU is sampled (VS Code, Cursor, Zed…): the editor itself is the running process to show.
    private var editorProcessCounts: [String: Int] = [:]
    /// Spec 015: outside-observed working/idle tasks for directly run agents, by provider.
    private var activityTasks: [String: [AgentTask]] = [:]
    private var activityMemory: [String: AgentActivityMemory] = [:]
    /// Spec 037 FR-005: which signal last decided "working" for each provider (cpu, gpu, files, ui).
    private(set) var activitySignals: [String: String] = [:]
    /// Spec 035: the lid mute's CoreAudio access (a fake in tests), and whether this closing was already decided.
    var lidAudio = LidAudio.live
    /// The output device already judged in this closing ("" when none could be read). Judged again when it changes, so
    /// headphones that disconnect with the lid closed do not hand the sound to unmuted speakers.
    private var lidMuteJudgedOutput: String?
    /// Spec 035 D2: the lock on lid close (a fake in tests), its read-back deadline, and the session it failed in.
    var lidLock = LidLock.live
    private var lidLockDoneThisClosing = false
    private var lidLockDeadline: Double?
    private var lidLockFailedSession: String?
    private let sampleActivityNow: @Sendable (_ reportedOrcaProviders: Set<String>?) -> (processes: [AgentActivityProcess], at: Double)
    private var installationSnapshot: AgentInstallationSnapshot?
    /// Installed CLIs and apps change rarely, so they are checked at most every five minutes, not on every process scan.
    private var installationCheckedAt = -Double.infinity
    private var lifetimeTracker = LifetimeRuleTracker()
    private var lifetimeProcessSnapshot: LifetimeProcessSnapshot?
    private var exactTaskEpoch: String?
    private var latestLifetimeState: LifetimePolicyState?

    private(set) var utilityUI: UtilityUIProcess?
    private var activityOutcome: String?
    /// Start time of the session the user agreed to end for an install (spec 026). Nil when there is no agreement.
    var agreedSessionStart: Double?
    lazy var updates: UpdateController = {
        let controller = UpdateController(home: self.agentSkillHome, defaults: self.preferences, safety: { [weak self] in
            guard let self else { var state = UpdateSafetyContext(); state.recoveryRequired = true; return state }
            return self.updateSafetyContext()
        })
        // Spec 026: after the swap script starts, a session the user agreed to end is ended, then the app quits.
        controller.onInstallLaunched = { [weak self] in self?.endAgreedSessionAndQuit() }
        return controller
    }()
    /// Spec 022: the folder the skill file goes under. A QA run uses its own folder, never the real home.
    private let agentSkillHome: URL
    lazy var agentSkill = AgentSkillInstaller(home: agentSkillHome, defaults: preferences, bundled: {
        Bundle.main.url(forResource: "SKILL", withExtension: "md").flatMap { try? Data(contentsOf: $0) }
    })
    var refusalNotice: String?
    /// The battery start notice this coordinator showed; a charge that lifts the refusal clears it in `refresh()`.
    private var batteryNotice: String?
    private(set) var authorityUnavailable = false
    private(set) var terminationFlowActive = false

    static let onboardedKey = "CamLidOnboarded"
    private static let configKey = "CamLidConfigurationV1"

    public override convenience init() {
        let locations = StateLocations.forApp(bundle: Bundle.main.bundleURL, arguments: ProcessInfo.processInfo.arguments)
        // A QA copy keeps its preferences in a suite of its own, never in the owner's domain.
        let preferences: any PreferenceStore = locations.qaRoot.flatMap { UserDefaults(suiteName: "CamLidQA." + $0.lastPathComponent) } ?? .standard
        self.init(locations: locations, preferences: preferences)
    }

    init(locations: StateLocations, preferences: any PreferenceStore,
         settingsWriter: (@Sendable (Data, URL) throws -> Void)? = nil,
         settingsInstaller: (@Sendable (URL, URL) throws -> Void)? = nil,
         settingsInstallTimeout: @escaping PreferenceWritePreparer.TimeoutScheduler = PreferenceWritePreparer.scheduleTimeout,
         outcomeNotifications: OutcomeNotifications? = nil, permissions: AppPermissions? = nil,
         phoneAlerts: PhoneAlerts? = nil,
         healthReader: (() -> HealthSnapshot)? = nil,
         helperController: HelperController? = nil,
         holdTransportFactory: (() -> any PowerHoldTransport)? = nil,
         closedLidSupportRow: (() -> String?)? = nil,
         systemIdentity: (() -> (model: String?, osBuild: String?))? = nil,
         activitySampler: (@Sendable (_ reportedOrcaProviders: Set<String>?) -> (processes: [AgentActivityProcess], at: Double))? = nil) {
        self.sampleActivityNow = activitySampler ?? { AppCoordinator.sampleActivity(NativeProcessList(), reportedOrcaProviders: $0) }
        self.healthReader = healthReader
        // A QA copy never changes the shared helper, never reaches it, never registers a login item, never takes the shortcut.
        self.isQACopy = locations.isQA
        let refuseChanges: (@Sendable (String) -> HelperOperationResult)? = locations.isQA ? HelperController.refuseAdministratorCommand : nil
        self.helper = helperController ?? HelperController(runAdmin: refuseChanges)
        let transport: () -> any PowerHoldTransport = locations.isQA ? { UnreachableHoldTransport() } : { XPCPowerHoldTransport() }
        self.makeHoldTransport = holdTransportFactory ?? transport
        let refuseLogin: (() throws -> Void)? = locations.isQA ? { throw QACopyRefusal() } : nil
        self.loginItem = CamLoginItem(register: refuseLogin)
        self.systemIdentity = systemIdentity ?? { QualifiedSupportRows.currentSystem() }
        self.closedLidSupportRow = closedLidSupportRow ?? {
            let system = QualifiedSupportRows.currentSystem()
            return QualifiedSupportRows.matching(model: system.model, osBuild: system.osBuild)
        }
        self.preferences = preferences
        self.agentSkillHome = locations.home
        self.outcomeNotifications = outcomeNotifications ?? OutcomeNotifications()
        // Only an app bundle uses the Keychain; a QA copy has a service of its own, so it never sees the owner's secrets.
        let secrets: SecretStore = Bundle.main.bundleURL.pathExtension == "app"
            ? KeychainSecretStore(service: "com.camlid.CamLid.alerts" + (locations.qaRoot.map { ".qa." + $0.lastPathComponent } ?? ""))
            : MemorySecretStore()
        self.phoneAlerts = phoneAlerts ?? PhoneAlerts(preferences: preferences, secrets: secrets)
        self.permissions = permissions ?? AppPermissions()
        self.configURL = locations.settingsURL
        self.settingsInstallTimeout = settingsInstallTimeout
        self.settingsInstaller = settingsInstaller ?? { source, destination in
            guard Darwin.rename(source.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        self.settingsWriter = settingsWriter ?? { data, url in
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let temporary = url.deletingLastPathComponent().appendingPathComponent(".preferences-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try data.write(to: temporary, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            guard rename(temporary.path, url.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        controlServer = LocalControlServer(directory: locations.control)
        let storage = FileHistoryStorage(directory: locations.history)
        history = AsyncHistoryRecorder(store: ActivityStore(storage: storage), diagnostic: { storage.lastOperationError() })
        super.init()
        loadPersistedConfig()
    }

    // MARK: - Lifecycle

    public func applicationDidFinishLaunching(_ notification: Notification) {
        Localization.isVietnamese = Localization.resolve(language)
        start()
        if !isQACopy { _ = shortcut.register { [weak self] in self?.toggleAutoFromShortcut() } }
    }

    /// Opening CamLid again (Finder, Spotlight) while it runs shows Settings, at Updates while an update waits, as every
    /// Cam app does (cam-kit DESIGN.md › App structure).
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if updates.snapshot.phase == .available { menuBarOpenUpdates() } else { showSettings() }
        return false
    }

    public func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        shortcut.unregister()
        // Closing the connection makes the helper restore at once; a crash does the same.
        holdTransport?.close()
        controlServer.stop()
        if let thermalObserver { NotificationCenter.default.removeObserver(thermalObserver) }
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        utilityUI?.close(); utilityUI = nil
        menuBar.remove()
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let helper = utilityUI, helper.isRunning {
            Task { @MainActor in
                guard await helper.prepareToQuit() else { self.updates.installQuitWasCancelled(); sender.reply(toApplicationShouldTerminate: false); return }
                self.utilityUI = nil
                let reply = self.applicationShouldTerminate(sender)
                if reply != .terminateLater { sender.reply(toApplicationShouldTerminate: reply == .terminateNow) }
            }
            return .terminateLater
        }

        guard beginTerminationFlow() else { return .terminateCancel }

        func reply(_ shouldTerminate: Bool) {
            if !shouldTerminate { cancelTerminationFlow() }
            else { terminationConfirmed = true }
            sender.reply(toApplicationShouldTerminate: shouldTerminate)
        }

        func present(_ alert: NSAlert) async -> NSApplication.ModalResponse { alert.runModal() }

        func finishAfterDraining(editorSettled: Bool) async {
            let settingsInstallSettled = await settleSettingsInstallation(timeout: 2)
            // Admission is closed before the ordered barrier. Timer/sensor
            // callbacks cannot append a transition after a successful drain.
            sealTerminationHistory()
            let historyBarrierPassed = await history.flush(timeout: 2)
            let historyDrained = historyBarrierPassed && history.lastError == nil && omittedHistoryRecords == 0 && terminationDeferredHistory.isEmpty
            guard !TerminationDrainDecision.shouldTerminate(
                editorSettled: editorSettled,
                settingsInstallSettled: settingsInstallSettled,
                historyDrained: historyDrained
            ) else {
                reply(true)
                return
            }

            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = tr("Pending changes could not be confirmed")
            alert.informativeText = tr("CamLid could not confirm every settings and activity-history write before the quit deadline. An in-flight settings install may still apply after CamLid quits, and pending history may be lost. Keep CamLid open to let pending work finish, or quit with those changes unconfirmed.")
            alert.addButton(withTitle: tr("Keep Open"))
            alert.addButton(withTitle: tr("Quit Without Pending History"))
            let response = await present(alert)
            let choice: TerminationDrainDecision.Choice = response == .alertSecondButtonReturn
                ? .quitWithoutPendingHistory : .keepOpen
            reply(TerminationDrainDecision.shouldTerminate(
                editorSettled: editorSettled,
                settingsInstallSettled: settingsInstallSettled,
                historyDrained: historyDrained,
                choice: choice
            ))
        }

        Task { @MainActor in await finishAfterDraining(editorSettled: true) }
        return .terminateLater
    }

    /// Admission closes before awaiting any quit work; cancelling quit restores
    /// it. These state changes perform no UI, storage, process or power action.
    @discardableResult func beginTerminationFlow() -> Bool {
        guard !terminationFlowActive else { return false }
        terminationFlowActive = true; return true
    }
    func sealTerminationHistory() { terminationHistorySealed = true; history.sealMutations() }
    func cancelTerminationFlow() {
        updates.installQuitWasCancelled()
        terminationHistorySealed = false; terminationFlowActive = false; terminationConfirmed = false; history.resumeMutations()
        let deferred = terminationDeferredHistory; terminationDeferredHistory.removeAll(keepingCapacity: true)
        for transition in deferred {
            if !history.record(transition), omittedHistoryRecords < Int.max { omittedHistoryRecords += 1 }
        }
    }

    func start() {
        startControlService()
        loginItem.refresh()
        helper.observe { [weak self] in
            guard let self else { return }
            self.utilityUI?.send(.update(self.utilityUIState()))
            self.refresh()
        }
        helper.refresh()
        outcomeNotifications.configure(categories: config.notificationCategories ?? [])
        outcomeNotifications.onPermissionChanged = { [weak self] in
            guard let self, self.utilityUI?.isRunning == true else { return }
            self.utilityUI?.send(.update(self.utilityUIState()))
        }
        Task { await outcomeNotifications.refresh() }
        wirePhoneAlerts()
        menuBar.actions = self
        menuBar.onToggleDashboard = { [weak self] in self?.toggleDashboard() }
        menuBar.onOpenOptions = { [weak self] in self?.utilityUI?.send(.closeDashboard) }
        menuBar.dashboardOpen = { [weak self] in self?.utilityUI?.dashboardVisible == true }
        menuBar.install()
        record(category: .configuration, newState: .ready, reasons: ["appLaunched"])
        recoverSessionSummary()
        refresh()
        workspaceObservers = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification].map {
            NSWorkspace.shared.notificationCenter.addObserver(forName: $0, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == Self.orcaBundleIdentifier else { return }
                Task { @MainActor in self?.orcaAppRunningCache = nil }   // asked again on the next refresh
            }
        }
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.refresh() } }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer?.tolerance = 0.2   // lets macOS group this wakeup with others
        if !preferences.bool(forKey: Self.onboardedKey) {
            showOnboarding()
        }
    }

    // MARK: - MenuBarActions (preview sessions; never power actuation)

    public func menuBarStartProtection() { Task { await activateDashboardMode(.auto, expectedRevision: revision) } }
    /// The Timed item: the same path as the Dashboard's Timed button, so the timer is the Settings default duration.
    public func menuBarStartTimedProtection() { Task { await activateDashboardMode(.timed, expectedRevision: revision) } }

    func activateDashboardMode(_ mode: RequestedMode, expectedRevision: Int) async {
        guard !authorityUnavailable, !terminationFlowActive, !hasPendingSettingsWork else { return }
        guard revision == expectedRevision else {
            refusalNotice = "Settings changed. Retry the mode selection."; refresh(); return
        }
        if mode == .off || session?.requestedMode == mode {
            menuBarStopProtection()
            return
        }
        var patch = ConfigPatch(); patch.mode = mode
        if config.mode == .manual, config.timerMinutes == nil { patch.timerMinutes = 0 }
        guard case .saved = await applySettingsPatchAsync(patch, expectedRevision: expectedRevision) else {
            refusalNotice = "Mode not started. Settings could not be confirmed; retry."; refresh(); return
        }
        // A running session of another mode is switched, as `camlid start --replace` does. If the new one cannot start, the
        // running session keeps going, and the notice says why.
        if session != nil {
            if let block = startBlock(for: mode, health: currentHealth(), endingCurrentSession: true) {
                showStartBlock(block); return
            }
            menuBarStopProtection()
        }
        await startPreviewSession()
    }

    func startPreviewSession(mode requested: RequestedMode? = nil, source: SessionSource = .ui) async {
        guard !authorityUnavailable, !terminationFlowActive else { return }
        refusalNotice = nil
        let mode = requested ?? config.mode
        let health = currentHealth()
        if let block = startBlock(for: mode, health: health) {
            showStartBlock(block)
            return
        }
        helper.refresh()
        let now = uptime()
        sessionBatteryDeadline = health.powerSource == .battery
            ? now + Double(min(config.runCapMinutes, config.batteryCapMinutes)) * 60 : nil
        guard let created = try? ProtectionSession(
            id: UUID().uuidString, requestedMode: mode, armedClosedLid: false,
            startedAtMonotonic: now,
            capDeadlineMonotonic: config.sessionDurationMinutes(for: mode, powerSource: health.powerSource).map { now + Double($0) * 60 }
        ) else { return }
        session = created
        let startTimerMaximum = sessionBatteryDeadline.map { max(0, Int(($0 - now) / 60)) }
            ?? (health.powerSource == .ac ? config.runCapMinutes : min(config.runCapMinutes, config.batteryCapMinutes))
        sessionTimerMinutes = config.timedDurationMinutes == 0 ? 0 : min(config.timedDurationMinutes, startTimerMaximum)
        sessionSleepDelayMinutes = config.completionDelayMinutes
        sessionSource = source
        record(category: .enrollment, newState: created.effectiveState, reasons: ["sessionStarted", "source:" + source.rawValue])
        refresh()
    }

    /// ⌃⌥⌘K: starts Auto when nothing is running, and stops the running session otherwise (spec 018 FR-009).
    func toggleAutoFromShortcut() {
        if session != nil {
            menuBarStopProtection()
        } else {
            Task { await startPreviewSession(mode: .auto) }
        }
    }

    /// Why a session of `mode` cannot start now, or nil when it can. `endingCurrentSession` asks about the start that follows
    /// the running session's end, so a switch is refused before anything stops.
    func startBlock(for mode: RequestedMode, health: HealthSnapshot, endingCurrentSession: Bool = false) -> StartBlock? {
        if authorityUnavailable { return .appUnavailable }
        if terminationFlowActive { return .applicationTerminating }
        if mode == .off { return .modeOff }
        if config.closedLidOptIn, !closedLidAllowed { return .closedLidNotPermitted }
        if session != nil, !endingCurrentSession { return .alreadyRunning }
        if let reason = config.batteryEntryRefusal(health: health) { return .battery(reason) }
        return nil
    }

    /// Shows why a start was refused, as the Dashboard does. A block without a notice leaves the Dashboard as it is.
    private func showStartBlock(_ block: StartBlock) {
        guard let notice = block.notice else { return }
        refusalNotice = notice
        if case .battery = block { batteryNotice = notice }
        if let reason = block.recordedReason {
            record(category: .configuration, newState: sessionStateForRecord(), reasons: [reason])
        }
        refresh()
        toggleDashboard(show: true)
    }

    /// Whether the running session already is what `request` asks for: its mode, and for Timed its timer after the safety cap.
    private func runningSessionMatches(_ request: StartRequest) -> Bool {
        guard let running = session, running.requestedMode == request.mode else { return false }
        guard request.mode == .timed else { return true }
        let asked = request.minutes ?? 0
        let target = asked == 0 ? 0 : min(asked, timerMaximumMinutes(now: uptime()))
        return target == sessionTimerMinutes
    }

    public func menuBarStopProtection() {
        guard session != nil, !terminationFlowActive else { return }
        record(category: .stateTransition, newState: .ready, reasons: ["sessionStopped"])
        sessionEndReason = "sessionStopped"
        session = nil
        refresh()
    }

    public func menuBarShowWelcome() { showOnboarding() }
    public func menuBarOpenSettings() { showSettings() }
    public func menuBarOpenSleepDiagnostics() { showUtility(.sleepDiagnostics) }
    public func menuBarOpenActivityLog() { showActivityLog() }
    /// Ends the session the user agreed to end for the install, then quits. If a session started after the agreement, nothing
    /// is ended and the install is cancelled, because the user did not agree to that one.
    private func endAgreedSessionAndQuit() {
        let consented = agreedSessionStart
        agreedSessionStart = nil
        guard Self.restartMayProceed(consented: consented, current: session?.startedAtMonotonic) else {
            updates.installQuitWasCancelled(reason: "sessionNotAgreed"); return
        }
        if session != nil { menuBarStopProtection() }
        // The install is refused while Settings are pending, so this only happens if such work started during the download.
        guard !hasPendingSettingsWork, utilityUI?.settingsDirty != true else { updates.installQuitWasCancelled(); return }
        // AppKit's terminate stalled here: the swap waited for this process, and the Updates window never got the quit command.
        // The install therefore exits directly, after its records are flushed.
        utilityUI?.killForInstall()
        utilityUI = nil
        record(category: .configuration, newState: .off, reasons: ["appQuit", releaseHoldForQuit()])
        Task { @MainActor in
            _ = await history.flush(timeout: 2)
            exit(0)
        }
    }
    /// The restart may go ahead when no session is running, or when the running one is the session the user agreed to end.
    /// Without an agreement, or for a session that started later, it may not.
    static func restartMayProceed(consented: Double?, current: Double?) -> Bool {
        guard let current else { return true }
        return consented == current
    }
    public func menuBarQuit() {
        // Without a qualified row no power state is owned. With one, closing the helper connection below makes
        // the helper restore at once, so an immediate terminate is still safe.
        record(category: .configuration, newState: .off, reasons: ["appQuit", releaseHoldForQuit()])
        NSApp.terminate(nil)
    }

    /// Drops the helper connection before quitting. The helper restores the sleep setting as soon as its client
    /// disconnects (G2 trial 3), so quitting with a held lease is safe; the outcome names what happened.
    @discardableResult
    func releaseHoldForQuit() -> String {
        if session != nil { writeSessionSummary(endReason: sessionEndReason ?? "appQuit") }
        let held = holdReconciler.status == .held || holdReconciler.status == .acquiring
        holdTransport?.close()
        keepAwake.release()
        displayAwake.release()
        return held ? "helperRestoresOnDisconnect" : "noPowerResourcesOwned"
    }

    public var menuBarCanStart: Bool { !authorityUnavailable && !terminationFlowActive && !hasPendingSettingsWork }
    /// Auto specifically needs at least one detection-enabled agent.
    public var menuBarAutoAvailable: Bool { !config.adapterEnrollment.isEmpty }
    public var menuBarCanStop: Bool { session != nil }
    public var menuBarActiveMode: RequestedMode? { session?.requestedMode }

    /// The Dashboard's timer choice. A refusal shows a notice here; the CLI calls `adjustTimer` and reports the reason instead.
    @discardableResult
    func changeTimerDuration(_ minutes: Int, expectedRevision: Int) -> Bool {
        guard case .failure(let failure) = adjustTimer(minutes, expectedRevision: expectedRevision) else { return true }
        refusalNotice = failure == .noTimedSession ? "Timer not changed. Retry in a running Timed session."
            : "Timer not changed. Retry the change."
        refresh()
        return false
    }

    /// Restarts the running Timed session's timer at `minutes` (0 is Infinite), within the safety limits. Asking for the
    /// duration the session already runs changes nothing, and does not restart its countdown.
    func adjustTimer(_ minutes: Int, expectedRevision: Int) -> Result<TimerAdjust, SessionAdjustFailure> {
        guard !authorityUnavailable else { return .failure(.appUnavailable) }
        guard !terminationFlowActive else { return .failure(.applicationTerminating) }
        guard !hasPendingSettingsWork else { return .failure(.settingsPending) }
        guard revision == expectedRevision else { return .failure(.revisionConflict) }
        guard TimerRules.isTimer(minutes) else { return .failure(.invalidDuration) }
        let now = uptime()
        guard var updated = session,
              let applied = updated.restartTimer(minutes: minutes, maximumMinutes: timerMaximumMinutes(now: now), now: now) else {
            return .failure(.noTimedSession)
        }
        let capApplied = minutes > 0 && applied < minutes
        let batteryLimited = sessionBatteryDeadline != nil || latestHealth?.powerSource != .ac
        let batteryRemaining = sessionBatteryDeadline.map { max(0, Int(($0 - now) / 60)) }
        let notice: String?
        if minutes > 0, let batteryRemaining, batteryRemaining < applied {
            notice = String(format: "Timer capped at %lld min remaining by the battery safety limit. Connect power for a longer timer.", batteryRemaining)
        } else if capApplied {
            notice = batteryLimited
                ? String(format: "Timer capped at %lld min by the battery safety limit. Connect power for a longer timer.", applied)
                : String(format: "Timer capped at %lld min by the session limit.", applied)
        } else {
            notice = nil
        }
        let changed = applied != sessionTimerMinutes
        if changed {
            sessionTimerMinutes = applied
            session = updated
            record(category: .configuration, newState: updated.effectiveState, reasons: ["sessionTimerChanged"])
        }
        refusalNotice = notice
        refresh()
        return .success(TimerAdjust(minutes: applied, changed: changed, capApplied: capApplied, notice: notice))
    }

    /// Longest finite timer the active session can accept without extending
    /// the latched battery deadline. This is the stable safety cap, not the
    /// shrinking remaining time, so the picker always has a valid selection.
    /// Unknown power is treated conservatively as battery.
    private func timerMaximumMinutes(now: Double) -> Int {
        batteryLimited ? min(config.runCapMinutes, config.batteryCapMinutes) : config.runCapMinutes
    }

    /// Battery exposure (or unknown power) bounds the session by the battery time limit.
    private var batteryLimited: Bool { sessionBatteryDeadline != nil || latestHealth?.powerSource != .ac }

    /// Auto only: how long Auto may still keep the Mac awake depends on the agents, so the battery limit is shown there.
    /// Timed needs no line: its choices already stop at that limit.
    private func batteryLimitText(now: Double) -> String? {
        guard session?.requestedMode == .auto else { return nil }
        let maximum = timerMaximumMinutes(now: now)
        guard let deadline = sessionBatteryDeadline else {
            guard latestHealth?.powerSource != .ac, maximum < config.runCapMinutes else { return nil }
            return trf("Battery safety limit: %lld min. Connect power to keep the Mac awake longer.", maximum)
        }
        let remaining = max(0, Int((deadline - now) / 60))
        if remaining <= 0 { return tr("Battery safety limit reached. Connect power to keep the Mac awake.") }
        return trf("Battery safety limit: %lld min · %lld min remaining.", maximum, remaining)
    }

    /// The Dashboard's sleep-delay choice. A refusal shows a notice here; the CLI calls `adjustSleepDelay` and reports the reason.
    @discardableResult
    func changeSleepDelay(_ minutes: Int, expectedRevision: Int) -> Bool {
        guard case .failure(let failure) = adjustSleepDelay(minutes, expectedRevision: expectedRevision) else { return true }
        refusalNotice = failure == .revisionConflict ? "Settings changed. Retry the sleep delay."
            : "Sleep delay not changed. Retry in a running Auto session."
        refresh()
        return false
    }

    /// Sets the running Auto session's delay after work ends, measured from completion. Asking for the delay it has changes nothing.
    func adjustSleepDelay(_ minutes: Int, expectedRevision: Int) -> Result<SleepAdjust, SessionAdjustFailure> {
        guard !authorityUnavailable else { return .failure(.appUnavailable) }
        guard !terminationFlowActive else { return .failure(.applicationTerminating) }
        guard !hasPendingSettingsWork else { return .failure(.settingsPending) }
        guard revision == expectedRevision else { return .failure(.revisionConflict) }
        guard TimerRules.sleepDelay.contains(minutes) else { return .failure(.invalidDuration) }
        let previous = sessionSleepDelayMinutes ?? config.completionDelayMinutes
        guard var active = session, active.requestedMode == .auto,
              active.changeSleepDelay(minutes: minutes, previousMinutes: previous) else {
            return .failure(.noAutoSession)
        }
        guard minutes != previous else { return .success(SleepAdjust(minutes: minutes, changed: false)) }
        sessionSleepDelayMinutes = minutes
        session = active
        refusalNotice = nil
        record(category: .configuration, newState: active.effectiveState, reasons: ["sessionSleepDelayChanged"])
        refresh()
        return .success(SleepAdjust(minutes: minutes, changed: true))
    }

    // MARK: - Live evaluation

    func uptime() -> Double { ContinuousTime.now }

    func currentHealth() -> HealthSnapshot {
        if let healthReader { return healthReader() }
        // Live read-only sensors where they exist (battery/thermal/display);
        // lid has a separate timestamp and CPU a separate interval sampler.
        let readings = sensors.read()
        return HealthMonitor().snapshot(from: readings, now: uptime()).snapshot
    }

    func sessionStateForRecord() -> EffectiveState {
        session?.effectiveState ?? (config.mode == .off ? .off : .ready)
    }

    /// The Strict row for this Mac (ADR 0003). Strict has no untested acceptance: no row, no Strict.
    var strictRow: String? {
        let system = systemIdentity()
        return QualifiedSupportRows.matching(model: system.model, osBuild: system.osBuild, in: QualifiedSupportRows.strictRows)
    }

    /// Whether the chosen closed-lid mode may act on this Mac: Standard follows its permit, Strict its own row.
    var closedLidAllowed: Bool {
        config.powerMode == .strict ? strictRow != nil : closedLidPermit().allowsActuation
    }

    /// Refuses a mode change while a session or hold exists, or to Strict on a Mac without a Strict row.
    private func powerModeRefusal(_ patch: ConfigPatch) -> String? {
        guard let target = patch.powerMode else { return nil }
        let decision = PowerModeSwitch.decide(from: config.powerMode, to: target,
            leaseActive: session != nil || holdReconciler.status != .inactive, journalUnresolved: false,
            targetAvailable: target == .standard || strictRow != nil)
        return switch decision {
        case .allowed: nil
        case .refused(reason: "modeUnavailable"): "Strict isn’t tested on this Mac, so it can’t be chosen."
        case .refused: "Stop the session before changing the closed-lid mode."
        }
    }

    func closedLidPermit() -> ClosedLidPermit {
        if let row = closedLidSupportRow() { return .qualified(rowID: row) }
        let system = systemIdentity()
        let stored = preferences.data(forKey: Self.untestedAcknowledgementKey)
            .flatMap { try? JSONDecoder().decode(UntestedAcknowledgement.self, from: $0) }
        return ClosedLidPermit.decide(model: system.model, osBuild: system.osBuild, rows: [], acknowledgement: stored)
    }

    /// Whether the untested-Mac acknowledgement is recorded for this Mac and macOS build.
    var untestedAcknowledgementStored: Bool { preferences.data(forKey: Self.untestedAcknowledgementKey) != nil }

    /// Records or withdraws the user's acceptance of closed lid on this untested model and macOS build (FR-017).
    /// Only reachable from the confirmed Settings action.
    func setUntestedAcknowledgement(_ accepted: Bool) {
        let system = systemIdentity()
        if accepted, let model = system.model, let osBuild = system.osBuild,
           let data = try? JSONEncoder().encode(UntestedAcknowledgement(model: model, osBuild: osBuild, acceptedAt: Date())) {
            preferences.set(data, forKey: Self.untestedAcknowledgementKey)
        } else {
            preferences.removeObject(forKey: Self.untestedAcknowledgementKey)
        }
        record(category: .configuration, newState: sessionStateForRecord(),
               reasons: [accepted ? "untestedConfigurationAccepted" : "untestedConfigurationWithdrawn"])
        refresh()
    }

    /// One line shown in the Dashboard and Settings in place of the old fixed preview notice.
    var closedLidCapabilityText: String {
        let permit = closedLidPermit()
        if config.powerMode == .strict {
            if strictRow == nil { return tr("Can’t keep your Mac awake · Strict isn’t tested on this Mac") }
        } else if !permit.allowsActuation { return tr("Can’t keep your Mac awake · this Mac isn’t tested") }
        switch helper.state {
        case "installed": break
        case "notInstalled": return tr("Can’t keep your Mac awake · helper not installed")
        case "needsReauthorization": return tr("Can’t keep your Mac awake · reinstall the helper after this update")
        case "needsHelperUpdate": return tr("Can’t keep your Mac awake · the helper has an update to install")
        case "installedNotLoaded": return tr("Can’t keep your Mac awake · the helper is installed but not running")
        default: return tr("Can’t keep your Mac awake · the helper needs attention in Settings › Closed Lid")
        }
        if !config.closedLidOptIn { return tr("Keep awake with the lid closed is off · the helper is ready") }
        if config.powerMode == .strict { return tr("Closed lid ready · Strict (experimental)") }
        if case .qualified = permit { return tr("Closed lid ready · tested Mac") }
        return tr("Closed lid ready · untested Mac")
    }

    /// The Dashboard's Turn On: the same validated settings write as the Settings toggle, at the revision the Dashboard showed.
    private func enableClosedLid(expectedRevision: Int) {
        var patch = ConfigPatch(); patch.closedLidOptIn = true
        Task { @MainActor in
            let result = await self.applySettingsPatchAsync(patch, expectedRevision: expectedRevision)
            if case .failed(let message) = result { self.refusalNotice = message }
            self.refresh()
        }
    }

    /// The fix for whatever `closedLidCapabilityText` says is missing, offered right on the Dashboard.
    var closedLidCapabilityAction: CapabilityAction? {
        guard !helper.busy else { return nil }
        let tested = config.powerMode == .strict ? strictRow != nil : closedLidPermit().allowsActuation
        switch ClosedLidOffer.offer(helperState: helper.state, optionOn: config.closedLidOptIn, macAllowed: tested) {
        case .none: return nil
        case .installHelper: return .installHelper
        case .reinstallHelper: return .reinstallHelper
        case .turnOn: return .enableClosedLid
        case .openSettings: return .openClosedLidSettings
        }
    }

    /// A refused or lost closed-lid lease ends a session only when the lid is closed. With the lid open the session
    /// carries on with the lid-open keep-awake, and closed-lid protection is reported as unavailable instead.
    static func holdSafetyReasons(lidState: LidState?, holdStops: [String]) -> [String] {
        lidState == .closed ? holdStops : []
    }

    /// Lid-open keep-awake: a working session keeps the Mac awake while the lid is not closed. A closed lid is the
    /// helper's job (`holdDesired`); without the helper, closing the lid sleeps the Mac.
    private var keepAwakeDesired: Bool {
        guard let state = session?.effectiveState, state == .protected || state == .completionGrace else { return false }
        return latestHealth?.lidState != .closed
    }

    private var holdDesired: Bool {
        guard closedLidAllowed, config.closedLidOptIn, helper.state == "installed",
              let state = session?.effectiveState else { return false }
        return state == .protected || state == .completionGrace
    }

    /// Reconciles the helper lease with the policy state after each evaluation. Never called with a held
    /// lease and no session: `desired` turns false, which releases it.
    private func driveHold(now: Double) {
        let remaining = session.map {
            min($0.capDeadlineMonotonic.map { $0 - now } ?? .infinity, Double(PowerHoldReconciler.maximumSessionSeconds))
        }
        guard let action = holdReconciler.next(desired: holdDesired, remainingSessionSeconds: remaining, now: now,
                                               strict: config.powerMode == .strict,
                                               // Battery sessions allowed in Settings › Closed Lid: the helper may hold on
                                               // battery down to the stop level, and stops itself below it.
                                               batteryFloor: config.chargingOnly || !config.batteryModeAllowed
                                                   ? nil : config.batteryFloorPercent,
                                               canResize: latestHealth?.lidState != .closed) else { return }
        let transport = holdTransport ?? makeHoldTransport()
        holdTransport = transport
        Task { @MainActor [weak self] in
            let reply = await transport.send(action, lowPowerWhileClosed: self?.config.lowPowerWhileClosedEnabled ?? false)
            guard let self else { return }
            let finished = self.uptime()
            if let reply {
                self.holdReconciler.received(reply, now: finished)
                self.observeLowPower(reply)
                if case .acquire(let seconds, _, _) = action, reply.accepted, var active = self.session,
                   seconds >= PowerHoldReconciler.maximumSessionSeconds {
                    // The helper's own four-hour maximum bounds the lease; the policy cap must not outlive it. A shorter
                    // bound was sized from the cap itself, and a timer changed since is met by a new lease, not by a
                    // shorter session (an Infinite chosen right after the start used to end at the old bound).
                    let limit = finished + Double(seconds)
                    active.capDeadlineMonotonic = min(active.capDeadlineMonotonic ?? limit, limit)
                    self.session = active
                }
            } else {
                self.holdReconciler.failed(now: finished)
            }
            self.refresh()
        }
    }

    private func closedLidMessage() -> String? {
        guard config.closedLidOptIn, let session else { return nil }
        let permit = closedLidPermit()
        let system = systemIdentity()
        let identity = "\(system.model ?? tr("unknown Mac")), macOS \(system.osBuild ?? tr("unknown build"))"
        if config.powerMode == .strict, strictRow == nil {
            return trf("Strict isn’t tested on this Mac (%@). Choose Standard in Settings › Closed Lid.", identity)
        }
        if config.powerMode == .standard, !permit.allowsActuation {
            return trf("Closed lid is off on this untested Mac (%@). To allow it, see Settings › Closed Lid.", identity)
        }
        if helper.state != "installed" { return tr("Closing the lid will sleep this Mac until the closed-lid helper is installed. Install it in Settings › Closed Lid.") }
        // The helper's refusal explains closed lid while the session runs, even when the lid is open and it does not
        // stop the session. A stopped session keeps the reason it latched.
        if let stop = (session.stopReasons + holdReconciler.stopReasons).first(where: { $0.hasPrefix("helper") }) {
            return Self.helperStopText(stop)
        }
        if helper.keepAwakeApps.contains(where: \.resetsSleepSetting) {
            return tr("Another keep-awake app resets the sleep setting, so closed lid will be interrupted. Quit it or remove its helper.")
        }
        if helper.keepAwakeApps.contains(where: { !$0.resetsSleepSetting }) {
            return tr("Another keep-awake app is running. It won’t stop closed lid, but your Mac may stay awake after CamLid finishes.")
        }
        if permit == .untestedAcknowledged { return trf("Untested configuration: %@.", identity) }
        switch holdReconciler.status {
        case .refused(let reason): return Self.helperReasonText(reason)
        case .lost: return tr("Closed lid lost contact with the helper; sleep will be restored automatically.")
        case .releaseFailed: return tr("The sleep setting could not be restored yet. CamLid is retrying.")
        default: return holdReconciler.unavailableReason == nil ? nil : tr("Closed lid can’t reach the helper. Retrying.")
        }
    }

    /// The closed-lid sentence for a helper stop: "helperLeaseLost", "helperReleaseFailed" or "helper:<refusal>".
    static func helperStopText(_ stop: String) -> String {
        switch stop {
        case "helperLeaseLost": return tr("Closed lid lost contact with the helper; sleep was restored automatically.")
        case "helperReleaseFailed": return tr("The sleep setting could not be restored yet. CamLid is retrying.")
        default: return helperReasonText(String(stop.dropFirst("helper:".count)))
        }
    }

    /// The reason line while music keeps an Auto session awake, naming each source as its Settings chip does.
    static func musicReasonText(_ sources: Set<MusicSource>) -> String {
        let names = MusicSource.allCases.filter { sources.contains($0) }.map(\.name)
        return trf("Music is playing in %@.", names.joined(separator: tr(" and ")))
    }

    /// Spec 029: the reason line while another app's audio keeps an Auto session awake, naming the apps as Activity does.
    static func audioReasonText(_ names: [String]) -> String {
        trf("Audio is playing in %@.", names.joined(separator: ", "))
    }

    /// The reason line for a stop: one phrase per code. A helper stop uses the closed-lid wording without its final period.
    static func safetyReasonText(_ reasons: [String]) -> String {
        reasons.map { reason -> String in
            if reason.hasPrefix("helper") {
                return helperStopText(reason).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            }
            return safetyLabel(reason) ?? tr("Safety condition requires attention")
        }.joined(separator: "; ")
    }

    /// The phrase for one stop code. The app's safety policy and the helper's guards use the same codes, so a thermal or
    /// battery stop reads the same whichever side made it.
    static func safetyLabel(_ code: String) -> String? {
        ["thermalCritical": tr("Critical thermal pressure"), "thermalSerious": tr("Sustained serious thermal pressure"),
         "thermalUnknown": tr("Thermal reading unavailable"), "lidUnknown": tr("Lid reading unavailable"),
         "powerUnknown": tr("Power source unavailable"), "notCharging": tr("AC power required"),
         "batteryFloor": tr("Battery below safety floor"), "batteryUnknown": tr("Battery reading unavailable"),
         "batteryHot": tr("Battery too hot with the lid closed"), "batteryCooling": tr("Battery still cooling after a heat stop"),
         "batteryTemperatureUnknown": tr("Battery temperature unavailable"),
         "cpuStop": tr("Sustained CPU load exceeded limit"),
         "lidClosedAtStart": tr("Closed lid starts only with the lid open"),
         "consoleUserChanged": tr("The signed-in user changed"),
         "externalDisplayConnected": tr("An external display is connected"),
         "externalDisplayUnknown": tr("External display state is unavailable"),
         "safetyReadSlow": tr("A safety reading was too slow to trust"),
         "lidLockFailed": tr("The screen couldn’t be locked with the lid closed")][code]
    }

    static func helperReasonText(_ reason: String) -> String {
        switch reason {
        case "systemSleptWhileHeld": tr("The Mac slept during a Strict session (macOS can end Strict, for example when a display changes). Start a new session to continue.")
        case "mechanismUnavailable": tr("The installed helper doesn’t offer Strict yet. Reinstall it in Settings › Closed Lid.")
        case "safetyRefused": tr("Closed lid can only start with the lid open, a temperature below critical, no external display, on the charger (or on battery above the stop level when battery sessions are allowed).")
        case "preexistingOverride", "foreignGlobalSleepDisabled": tr("Another app already disables sleep, so CamLid left it alone.")
        case "overrideChanged": tr("Another app changed the sleep setting, so closed lid stopped.")
        case "recoveryRequired", "restorationFailed", "startupInspectionFailed":
            tr("The helper needs recovery before it can hold the Mac awake. Restart the Mac or reinstall the helper in Settings › Closed Lid.")
        case "notReady": tr("The helper isn’t ready. Reinstall it in Settings › Closed Lid or restart the Mac.")
        case "safetyStop": tr("Stopped for safety: check power, battery, temperature and external displays.")
        case "sessionExpired": tr("The closed-lid time limit was reached.")
        case "invalidLease", "renewalRefused", "renewalExpiredDuringCommit", "heartbeatExpired", "clientDisconnected",
             "monitorFailed", "helperStopping", "helperRestart", "operationFailed", "operationFailedCleanup":
            tr("Closed lid lost its hold, and the sleep setting was restored. Start again to continue.")
        // Unknown codes stay in the log and `camlid status`, never in the interface.
        default: safetyLabel(reason) ?? tr("Closed lid stopped.")
        }
    }

    private var helperSummary: String {
        switch helper.state {
        case "installed": "helper installed"
        case "notInstalled": tr("helper not installed")
        case "unknown": tr("helper not checked")
        default: tr("helper needs attention")
        }
    }

    /// With no session, no CamLid window open and the helper settled, nothing is held, so one refresh every
    /// `idleRefreshTicks` seconds is enough (the process scan runs every five seconds anyway). Otherwise every second.
    static let idleRefreshTicks = 5
    private var idleTicks = 0
    static func refreshDue(busy: Bool, idleTicks: Int) -> Bool { busy || idleTicks % idleRefreshTicks == 0 }

    private func tick() {
        let busy = session != nil || utilityUI?.dashboardVisible == true || utilityUI?.settingsVisible == true
            || holdReconciler.status != .inactive
        idleTicks = busy ? 0 : idleTicks + 1
        if Self.refreshDue(busy: busy, idleTicks: idleTicks) { refresh() }
    }

    func refresh() {
        guard !terminationConfirmed else { return }
        permissions.accessibilityNeeded = { [weak self] in !(self?.editorChatProviders.isEmpty ?? true) }
        permissions.refresh()
        agents.configure(waitRetentionSeconds: Double(config.waitRetentionMinutes) * 60)
        pollProcesses()
        pollOrcaMetadata()
        let now = uptime()
        if config.orcaMetadataAllowed, lastOrcaMetadataSuccess.isFinite, now - lastOrcaMetadataSuccess > Self.orcaMetadataStaleSeconds {
            invalidateOrcaMetadata(issue: "orcaMetadataStale")
        }
        // Orca closed: its state goes at once. The stale window is for a reply that is late, not for a quit app.
        if config.orcaMetadataAllowed, lastOrcaMetadataSuccess.isFinite, !orcaAppRunning {
            invalidateOrcaMetadata(issue: "orcaMetadataUnavailable")
        }
        // Computed once per tick: the completion check and the working count below both read it.
        let badges = badgeStates()
        let health = currentHealth()
        // The die temperature is only shown, so it is read only while a session runs or the Dashboard or Settings is open.
        let temperatureWanted = session != nil || utilityUI?.dashboardVisible == true || utilityUI?.settingsVisible == true
        if temperatureWanted != (temperatureWantedSince != nil) {
            temperatureWantedSince = temperatureWanted ? now : nil
            sensors.setTemperatureWanted(temperatureWanted)
        }
        latestHealth = health
        // A charge that lifts the refusal clears the battery notice; a newer notice that replaced it is left alone.
        if let shown = batteryNotice, refusalNotice == shown, config.batteryEntryRefusal(health: health) == nil {
            refusalNotice = nil
            batteryNotice = nil
        }
        recordSensorAvailability(health)
        if agents.lastRejection != lastReportedEvidenceRejection {
            lastReportedEvidenceRejection = agents.lastRejection
            record(category: .configuration, newState: sessionStateForRecord(),
                reasons: agents.lastRejection.map { ["agentEvidenceRejected", $0] } ?? ["agentEvidenceRecovered"])
        }
        let cpuEvaluation = cpu.evaluate(cpuPercent: health.cpuPercent, cpuStopEnabled: config.cpuStopEnabled, now: now)
        let baseSignal = safety.evaluate(
            health: health, config: config, cpuStop: cpuEvaluation.stop, now: now)
        // The helper's refusal or stop ends a closed-lid session; the app never works around it.
        let signal = SafetySignal(reasons: baseSignal.reasons + Self.holdSafetyReasons(
            lidState: latestHealth?.lidState, holdStops: holdReconciler.stopReasons) + lidLockStopReasons)
        let lifetime = updateLifetimePolicy(now: now)
        // Music is read while a source is watched, with or without a session, so the Dashboard can show it as it plays.
        let music = musicHoldReason(now: now)
        if var active = session {
            // Battery exposure latches a cap from session start; AC return and timer edits cannot extend it.
            if health.powerSource != .ac || sessionBatteryDeadline != nil {
                let deadline = active.startedAtMonotonic + Double(min(config.runCapMinutes, config.batteryCapMinutes)) * 60
                sessionBatteryDeadline = min(sessionBatteryDeadline ?? deadline, deadline)
                if let batteryDeadline = sessionBatteryDeadline {
                    active.capDeadlineMonotonic = min(active.capDeadlineMonotonic ?? batteryDeadline, batteryDeadline)
                    if sessionTimerMinutes ?? 0 > 0 {
                        sessionTimerMinutes = min(sessionTimerMinutes ?? 0,
                                                   min(config.runCapMinutes, config.batteryCapMinutes))
                    }
                }
            }
            var policyConfig = config
            policyConfig.completionDelayMinutes = sessionSleepDelayMinutes ?? config.completionDelayMinutes
            let decision = PolicyEngine.evaluate(
                session: active, tasks: sleepRelevantTasks(now: now), health: health, config: policyConfig,
                armed: true, safety: signal, recoveryConflict: false,
                completionUncertain: agentCompletionUncertain(badges)
                    || (!config.adapterEnrollment.isEmpty && now - lastProcessSuccess > 15),
                lifetimeHoldReason: commandHoldReason(now: now) ?? lifetime?.holdReason ?? music
                    ?? (hasLifetimeRules ? "lifetimeRuleUnknown" : nil),
                lifetimeCompletionSuppressed: lifetime?.suppressesAutoCompletion ?? hasLifetimeRules,
                nowMonotonic: now)
            let changed = decision.state != active.effectiveState
            graceUnclear = decision.reasons.contains("workUncertain")
            active = decision.session
            session = active
            if changed {
                record(
                    category: decision.state == .safetyStopped ? .safetyStop
                        : decision.state == .completionGrace ? .grace
                        : decision.state == .expired ? .capExpiry : .stateTransition,
                    newState: decision.state, reasons: decision.reasons)
            }
            observeSessionTally(health: health, badges: badges, now: now)
            if session != nil { giveWarnings(active, health: health, now: now) }
        }
        driveHold(now: now)
        let closedAwake = health.lidState == .closed && session != nil && holdReconciler.status == .held
        driveLidLock(closedAwake: closedAwake, now: now)
        driveLidMute(closedAwake: closedAwake)
        displayChoice.observe(sessionActive: session != nil, displaySleepAllowed: config.displaySleepAllowed)
        keepAwake.reconcile(wanted: keepAwakeDesired, now: now)
        displayAwake.reconcile(wanted: keepAwakeDesired && displayChoice.keepsDisplayOn, now: now)
        let shown = session?.effectiveState ?? (config.mode == .off ? .off : .ready)
        if shown != lastReportedState {
            lastReportedState = shown
        }
        latestReason = statusReason(signal: signal)
        let activeMode = session?.requestedMode
        let agentWorking = badges.contains { $0.detectionEnabled && $0.workingCount > 0 }
        let activityHolding = Self.isHoldingForActivity(mode: activeMode, agentWorking: agentWorking, musicHolding: musicHolding,
                                                        audioHolding: !anyAudioNames.isEmpty)
        let timerRemaining: Double? = if activeMode == .timed || activeMode == .manual {
            session?.capDeadlineMonotonic.map { max(0, $0 - now) }
        } else {
            nil
        }
        menuBar.update(status: MenuBarStatus(
            state: shown, reasonText: latestReason, leaseVerified: holdReconciler.leaseVerified(now: now),
            activityHolding: activityHolding, timerRemainingSeconds: timerRemaining,
            keepingAwakeWithLidOpen: shown == .protected && !holdReconciler.leaseVerified(now: now)
                && keepAwake.verified && health.lidState == .open))
        updates.refreshSafety()
        if utilityUI?.isRunning == true { utilityUI?.send(.update(utilityUIState())) }
    }

    private func sensorDetails(_ health: HealthSnapshot, now: Double) -> String {
        let lidAge = health.lid?.sampledAtMonotonic.map { String(format: tr("%.1f s old"), max(0, now - $0)) } ?? tr("no fresh sample")
        let lidSource = health.lid?.source ?? "IOPMrootDomain.AppleClamshellState"
        return trf("Lid source: %@ · %@.\nTemperature: %@.\nPressure is a macOS thermal state, not degrees.", lidSource, lidAge, health.temperature.displayText)
            + "\n" + Self.heatProtectionText(health.batteryTemperature)
    }

    /// Spec 034 D4: which source protects a closed lid from heat on this Mac.
    static func heatProtectionText(_ reading: TemperatureObservation) -> String {
        switch reading.availability {
        case "available":
            trf("Heat protection: battery temperature %@ (%@).", String(format: "%.1f°C", reading.valueCelsius ?? 0), reading.source ?? "")
        case "unsupported":
            tr("Heat protection: macOS thermal state only (this Mac has no battery sensor CamLid can read).")
        default:
            trf("Heat protection: battery temperature unavailable (%@).", reading.reasonCode ?? reading.availability)
        }
    }

    /// Since when the temperature has been read again (nil while paused); a reading older than that is stale only because
    /// of the pause, which is not a change of the sensor worth recording.
    private var temperatureWantedSince: Double? = 0
    static func recordsTemperatureAvailability(wantedSince: Double?, availability: String, sampledAt: Double?) -> Bool {
        guard let wantedSince else { return false }
        return availability != "stale" || (sampledAt ?? -.infinity) >= wantedSince
    }

    private func recordSensorAvailability(_ health: HealthSnapshot) {
        let current = ["lid": health.lid?.availability ?? "error", "temperature": health.temperature.availability]
        let temperatureCounts = Self.recordsTemperatureAvailability(wantedSince: temperatureWantedSince,
            availability: health.temperature.availability, sampledAt: health.temperature.sampledAtMonotonic)
        for key in temperatureCounts ? ["lid", "temperature"] : ["lid"] {
            guard let availability = current[key], sensorAvailability[key] != availability else { continue }
            sensorAvailability[key] = availability
            // Only bounded machine codes, never raw system/provider errors.
            record(category: .configuration, newState: sessionStateForRecord(), reasons: [key + "AvailabilityChanged", key + availability.capitalized])
        }
    }

    private func protectionReadiness() -> ProtectionReadiness {
        let now = uptime()
        let permit = closedLidPermit()
        let row: String? = if case .qualified(let id) = permit { id } else { nil }
        let installed = helper.state == "installed"
        let leaseVerified = holdReconciler.leaseVerified(now: now)
        let ownership: ProtectionOwnershipEvidence = switch (holdReconciler.restoration, leaseVerified, installed) {
        case (.conflict, _, _): .conflict
        case (_, true, _): .verifiedCamLidOwnership
        case (_, _, true): .noExternalOverride
        default: .unknown
        }
        return ProtectionReadiness(facts: ProtectionReadinessFacts(buildKind: .current,
            supportRowID: row, supportRowQualified: row != nil, helperTrusted: installed,
            helperAvailable: installed, recoveryRequired: holdReconciler.restoration == .failed,
            recoveryJournalReady: installed, ownershipEvidence: ownership, matchingGlobalOverrideObserved: false,
            backendVerified: installed && holdReconciler.status != .lost, leaseVerified: leaseVerified,
            // Without a lease only leaseNotVerified applies; this code is for a helper that refused or lost it.
            safetyQualifying: holdReconciler.stopReasons.isEmpty,
            requestedClosedLidIntent: config.closedLidOptIn))
    }

    func badgeStates() -> [AgentBadgeState] {
        // One clock read and one task projection per call, not one per provider.
        let now = uptime()
        let tasks = agents.tasksByProvider(now: now)
        let receipts = agents.lastReceiptsByProvider()
        let processesFresh = now - lastProcessObservation <= 15
        let candidateProviders = processCandidates.map(\.provider)
        let ideRunAgents = ideRunAgentCounts.merging(editorProcessCounts, uniquingKeysWith: +)
        let processKnown = now - lastProcessSuccess <= 15
        let orcaMetadataFresh = config.orcaMetadataAllowed && now - lastOrcaMetadataSuccess <= Self.orcaMetadataStaleSeconds
        return AgentBadgeState.providers.map { provider in
            AgentBadgeState(provider: provider, enabled: config.adapterEnrollment.contains(provider),
                tasks: (tasks[provider] ?? []) + (activityTasks[provider] ?? []),
                evidenceAgeSeconds: receipts[provider].map { max(0, now - $0) },
                processCount: processesFresh ? AppCoordinator.processCount(for: provider, candidateProviders: candidateProviders,
                    orcaRunAgents: orcaRunAgentCount, ideRunAgents: ideRunAgents) : 0,
                cliDetected: installationSnapshot?.cliDetected.contains(provider),
                appDetected: installationSnapshot?.appDetected.contains(provider) ?? false,
                observationKnown: processKnown || (provider == "orca" && orcaMetadataFresh))
        }
    }

    private func agentCompletionUncertain(_ badges: [AgentBadgeState]) -> Bool {
        // Owner decision (trial 8, option A): Orca's idle report counts as completion while its metadata is fresh;
        // without metadata consent or with stale metadata, completion stays uncertain.
        (config.adapterEnrollment.contains("orca")
            && !(config.orcaMetadataAllowed && uptime() - lastOrcaMetadataSuccess <= Self.orcaMetadataStaleSeconds))
            || Self.badgesLeaveCompletionUnproven(badges) { activityClassified($0) }
    }

    /// An enabled agent with nothing running has nothing to finish (trial 8: idle Codex and OpenCode read "Unknown" and
    /// blocked every completion). A failed scan (nil count) stays uncertain. Orca is decided by the metadata rule in
    /// `agentCompletionUncertain`: its app process runs whenever Orca is open, so "Unknown" (a process with no task
    /// reported) would otherwise block every completion, even with fresh metadata.
    nonisolated static func badgesLeaveCompletionUnproven(_ badges: [AgentBadgeState],
                                                          activityClassified: (String) -> Bool) -> Bool {
        badges.contains {
            guard $0.provider != "orca", $0.detectionEnabled, ($0.processCount ?? 1) > 0 else { return false }
            return $0.observedState == "Unknown"
                || ((activityProviders.contains($0.provider) || AgentProviderCatalog.ideHostProviderIDs.contains($0.provider))
                    && !activityClassified($0.provider))
        }
    }

    /// Processes shown for one provider. Anything running under Orca counts under "orca" only, never under its own provider.
    nonisolated static func processCount(for provider: String, candidateProviders: [String], orcaRunAgents: Int,
                                         ideRunAgents: [String: Int] = [:]) -> Int {
        candidateProviders.filter { $0 == provider }.count + (provider == "orca" ? orcaRunAgents : 0)
            + (ideRunAgents[provider] ?? 0)
    }

    /// External observations stay visible independently of sleep selection.
    func sleepRelevantTasks(now: Double) -> [AgentTask] {
        agents.tasks(now: now).filter { task in
            guard let provider = agents.provider(for: task.id) else { return false }
            return config.adapterEnrollment.contains(provider)
        } + activityTasks.filter { config.adapterEnrollment.contains($0.key) }.values.flatMap { $0 }
    }

    private var hasLifetimeRules: Bool {
        (config.lifetimeRules ?? []).contains(where: \.enabled)
    }

    /// Spec 025: while a watched music source plays, an Auto session stays working. Nothing is read when no source is watched.
    /// Spec 029: with "Any audio" on, an Auto session also stays working while another process plays. Nothing is read when off.
    private func musicHoldReason(now: Double) -> String? {
        let watched = watchedMusicSources()
        let anyAudioOn = preferences.bool(forKey: Self.anyAudioKey) && session?.requestedMode == .auto
        guard !watched.isEmpty || anyAudioOn else {
            musicHold = MusicPlaybackHold()
            musicHolding = []
            anyAudio = AudioOutputHold()
            anyAudioNames = []
            return nil
        }
        musicHolding = watched.isEmpty ? [] : musicHold.observe(now: now) {
            MusicOutput.reading(in: MusicOutput.processes(), watched: watched, holders: PlaybackAssertion.holders)
        }.intersection(watched)
        // A process that a watched source counts is left to that source, so it is not counted twice.
        let counted = anyAudioOn ? AudioOutputHold.countedNames(in: MusicOutput.processes(), watched: watched) : []
        let wasHolding = anyAudio.holding
        let audioHolding = anyAudioOn ? anyAudio.observe(now: now, outputting: !counted.isEmpty) : false
        audioHoldingNow = audioHolding
        if !anyAudioOn { anyAudio = AudioOutputHold() }
        if audioHolding != wasHolding {
            record(category: .stateTransition, newState: sessionStateForRecord(),
                   reasons: audioHolding ? ["audioHoldStarted"] + counted : ["audioHoldEnded"])
        }
        anyAudioNames = audioHolding ? counted : []
        if !musicHolding.isEmpty { return "musicPlayback" }
        return audioHolding ? "audioPlayback" : nil
    }

    /// Spec 028: the language takes effect at once: the Localization state redraws the windows, and the menus are rebuilt.
    func setLanguage(_ choice: CamLanguageChoice) {
        preferences.set(choice.rawValue, forKey: Self.languageKey)
        Localization.isVietnamese = Localization.resolve(choice)
        menuBar.installApplicationMenu()
        refresh()
    }

    /// Spec 025: the music sources the user turned on, from the preferences.
    private func watchedMusicSources() -> Set<MusicSource> {
        Set(MusicSource.allCases.filter { preferences.bool(forKey: Self.musicKey($0)) })
    }

    private func updateLifetimePolicy(now: Double) -> LifetimePolicyState? {
        let state = try? lifetimeTracker.update(
            rules: config.lifetimeRules ?? [], snapshot: lifetimeProcessSnapshot, now: now,
            sessionID: session?.id, exactTaskEpoch: exactTaskEpoch,
            waitRetentionSeconds: Double(config.waitRetentionMinutes) * 60)
        latestLifetimeState = state
        return state
    }

    private func statusReason(signal: SafetySignal) -> String? {
        if session == nil && config.mode == .off { return nil }
        if agents.lastRejection == "enrollmentFull" { return tr("Agent capacity reached: 20 holding tasks are already tracked.") }
        if agents.lastRejection == "retirementHistoryFull" { return tr("Detection history full; new agent evidence is unavailable.") }
        if session == nil { return Self.noSessionReason }
        if !signal.reasons.isEmpty { return Self.safetyReasonText(signal.reasons) }
        if session?.requestedMode == .auto, !musicHolding.isEmpty { return Self.musicReasonText(musicHolding) }
        if session?.requestedMode == .auto, !anyAudioNames.isEmpty { return Self.audioReasonText(anyAudioNames) }
        // Owner decision (2026-11-11): the countdown runs even when agent state is unclear. Say so while it runs.
        if session?.effectiveState == .completionGrace, graceUnclear {
            return tr("Agent state is unclear, so the Mac sleeps after the countdown.")
        }
        if session?.requestedMode == .auto {
            guard let lifetime = latestLifetimeState else {
                if hasLifetimeRules { return tr("Watched program status is unavailable.") }
                return nil
            }
            if lifetime.hasActiveRule, let label = lifetime.statuses.first(where: { $0.presence == .present })?.label {
                return trf("Watched program is running: %@.", label)
            }
            if lifetime.hasUnknownHold, let label = lifetime.statuses.first(where: { $0.presence == .unknown })?.label {
                return trf("Watched program status is uncertain: %@.", label)
            }
            if lifetime.suppressesAutoCompletion {
                return tr("Watched program lifetime does not confirm AI task completion.")
            }
        }
        return nil
    }

    /// Shown with "Ready" while no session runs (the menu bar label reads "CamLid: Ready, No session · …").
    nonisolated static var noSessionReason: String { tr("No session · choose Auto or Timed") }

    func changeMode(_ mode: RequestedMode) {
        var patch = ConfigPatch(); patch.mode = mode
        guard let next = try? config.applying(patch) else { return }
        guard persistConfig(next) else { return }
        record(category: .configuration, newState: sessionStateForRecord(), reasons: ["modeChanged"])
        refresh()
    }

    // MARK: - Dashboard panel

    func toggleDashboard(show: Bool? = nil) {
        let shouldShow = show ?? !(utilityUI?.dashboardVisible ?? false)
        if shouldShow { showUtility(.dashboard) } else { utilityUI?.send(.closeDashboard); menuBar.restoreFocusToStatusItem() }
    }

    func utilityUIState() -> UtilityUIState {
        permissions.refresh()
        let anchor = menuBar.anchorButton
        let frame = anchor.flatMap { button in button.window?.convertToScreen(button.convert(button.bounds, to: nil)) } ?? .zero
        return UtilityUIState(dashboard: dashboardData(), configuration: config, revision: revision,
            protection: protectionReadiness(), settingsSection: SettingsSection(rawValue: preferences.string(forKey: "CamLidSettingsSection") ?? "") ?? .agents,
            anchorFrame: frame, installationPending: hasPendingSettingsWork,
            observationReady: uptime() - lastProcessSuccess <= 15,
            updates: updates.snapshot, canCheckUpdates: updates.canCheck, canInstallUpdates: updates.canInstall,
            updatesSessionActive: session != nil,
            loginState: loginItem.state.rawValue,
            notificationPermission: outcomeNotifications.permissionState,
            accessibilityPermission: permissions.accessibility, permissionSettingsError: permissions.settingsError,
            helperState: helper.state, helperMessage: helper.message, helperBusy: helper.busy, helperOutdated: helper.outdated,
            closedLidPermit: closedLidPermit().statusCode, strictTested: strictRow != nil,
            systemModel: systemIdentity().model ?? "unknown", systemBuild: systemIdentity().osBuild ?? "unknown",
            keepAwakeApps: helper.keepAwakeApps, capabilityText: closedLidCapabilityText,
            automaticUpdateChecks: updates.automaticChecks, agentSkillPath: agentSkill.installedPath,
            watchedMusic: watchedMusicSources(), anyAudioHold: preferences.bool(forKey: Self.anyAudioKey), language: language,
            phoneAlerts: phoneAlertsState())
    }
    private func showUtility(_ surface: UtilitySurface) {
        if surface == .settings { loginItem.refresh(); Task { await outcomeNotifications.refresh() } }
        // Other keep-awake apps come and go; look again so a quit app's notice does not linger.
        if surface == .dashboard { helper.refresh() }
        guard !terminationFlowActive else { return }
        if utilityUI?.isRunning != true {
            do {
                utilityUI = try UtilityUIProcess(event: { [weak self] in self?.receiveUtilityEvent($0) }, exited: { [weak self] pid in
                    if self?.utilityUI?.pid == pid { self?.utilityUI = nil }
                })
            } catch { refusalNotice = "Couldn’t open CamLid UI. Retry from the menu."; refresh(); return }
        }
        // macOS 14+ activation is cooperative: this process got the menu-bar click and must hand activation to the
        // UI process, or its windows open behind the frontmost app.
        if let pid = utilityUI?.pid, let app = NSRunningApplication(processIdentifier: pid) {
            NSApp.yieldActivation(to: app)
        } else if let identifier = Bundle.main.bundleIdentifier {
            NSApp.yieldActivation(toApplicationWithBundleIdentifier: identifier)
        }
        utilityUI?.send(.show(surface, utilityUIState()))
    }
    func diagnosticSnapshot() async -> DiagnosticSnapshot {
        var snapshot = await SleepDiagnosticReader.shared.snapshot()
        snapshot.configuredMode = config.mode; snapshot.activeSessionMode = session?.requestedMode
        snapshot.protection = holdReconciler.leaseVerified(now: uptime()) ? .verified : .notRequested; snapshot.restoration = "noPowerResourcesOwned"
        return snapshot
    }
    func receiveUtilityEvent(_ event: UtilityUIEvent) {
        switch event {
        case .commit(let id, let patch, let revision):
            let recipient = utilityUI
            Task { @MainActor in
                let result = await self.applySettingsPatchAsync(patch, expectedRevision: revision)
                recipient?.send(.commitResult(id, result))
                if case .saved = result, !(patch.notificationCategories ?? []).isEmpty {
                    await self.outcomeNotifications.authorizeFromUserAction()
                }
            }
        case .authorizeAccessibility:
            permissions.requestAccessibility(); refresh()
        case .openPermissionSettings(let permission):
            permissions.open(permission); refresh()
        case .refreshPermissions:
            permissions.refresh(); refresh()
            Task { await outcomeNotifications.refresh() }
        case .authorizeNotifications:
            Task { await outcomeNotifications.authorizeFromUserAction() }
        case .visibility(_, let settings):
            if settings {
                permissions.refresh()
                loginItem.refresh()
                helper.refresh()
                utilityUI?.send(.update(utilityUIState()))
                Task { await outcomeNotifications.refresh() }
            }
        case .applyLoginPreference: loginItem.set(config.launchAtLogin); refresh()
        case .installHelper: helper.install()
        case .setUntestedAcknowledgement(let accepted): setUntestedAcknowledgement(accepted)
        case .uninstallHelper: helper.uninstall()
        case .readDiagnostics(let id):
            let recipient = utilityUI
            Task { @MainActor in recipient?.send(.diagnostics(id, await self.diagnosticSnapshot())) }
        case .start: menuBarStartProtection()
        case .activateMode(let mode, let revision):
            Task { await activateDashboardMode(mode, expectedRevision: revision) }
        case .timerDuration(let minutes, let revision): changeTimerDuration(minutes, expectedRevision: revision)
        case .sleepDelay(let minutes, let revision): changeSleepDelay(minutes, expectedRevision: revision)
        case .stop: menuBarStopProtection()
        case .openURL(let text): Task { await openURL(text) }
        case .sleepDiagnostics: menuBarOpenSleepDiagnostics()
        case .activity: showActivityLog()
        case .reloadHistory: showActivityLog(show: false)
        case .onboarding: showOnboarding()
        case .updates: menuBarOpenUpdates()
        case .checkUpdates: updates.check(); refresh()
        case .installUpdate(let endingSession):
            // The user agreed in the sheet to end this session. It is ended only when the restart starts.
            agreedSessionStart = endingSession ? session?.startedAtMonotonic : nil
            updates.installAvailable(consented: endingSession); refresh()
        case .enableClosedLid(let revision): enableClosedLid(expectedRevision: revision)
        case .setAutomaticUpdateChecks(let on): updates.setAutomaticChecks(on); refresh()
        case .setMusicSource(let source, let on): setMusicSource(source, on)
        case .setAnyAudioHold(let on): setAnyAudioHold(on)
        case .phoneAlerts(let change):
            if let refusal = changePhoneAlerts(change) { phoneAlertsNotice = refusal }
            utilityUI?.send(.update(utilityUIState()))
        case .setLanguage(let choice): setLanguage(choice)
        case .agentSkill(let request):
            utilityUI?.send(.agentSkillResult(agentSkill.perform(request)))
            refresh()
        case .notice(let message): refusalNotice = message; refresh()
        case .restoreStatusFocus: menuBar.restoreFocusToStatusItem()
        case .quit:
            // Leave the pipe's main-queue callback before AppKit's terminateLater loop.
            NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0.2)
        case .section(let section):
            preferences.set(section.rawValue, forKey: "CamLidSettingsSection")
            if section == .notifications { refresh() }   // the ntfy topic is read only for this pane
        case .settings(let section):
            preferences.set(section.rawValue, forKey: "CamLidSettingsSection"); showSettings()
        case .activityOutcome(let outcome): activityOutcome = outcome; showActivityLog(show: false)
        case .exportHistory: exportLog()
        case .deleteHistory(let id): deleteHistory(sessionID: id)
        case .finishOnboarding(let id):
            let recipient = utilityUI
            recipient?.send(.onboardingResult(id, finishOnboarding()))
        case .cancelOnboarding: preferences.set(true, forKey: Self.onboardedKey)
        case .quitDecision, .editorState: break
        }
    }

    func dashboardData() -> DashboardData {
        let now = uptime()
        let active = session
        let state = active?.effectiveState ?? (config.mode == .off ? .off : .ready)
        let graceRemaining = active?.graceDeadlineMonotonic.map { max(0, $0 - now) }
        let capRemaining = active?.capDeadlineMonotonic.map { max(0, $0 - now) }
        var notices: [String] = []
        if let notice = refusalNotice { notices.append(Localization.display(notice)) }
        if let notice = closedLidMessage() { notices.append(notice) }
        if active != nil, !config.closedLidOptIn {
            notices.append(tr("Closing the lid sleeps this Mac. Turn on Keep awake with the lid closed in Settings › Closed Lid."))
        }
        if active?.effectiveState == .ready, latestHealth?.lidState == .closed,
           sleepRelevantTasks(now: now).contains(where: { PolicyEngine.holdsSession($0, now: now) }) {
            notices.append(tr("Agent work is waiting until the lid opens."))
        }
        // Infinite Timed has no time limit on the charger (with the helper its lease still ends at four hours, so the
        // session may carry a deadline of that length), so it can run past the session limit that stops every other session. Say so on the Dashboard, with the figures, instead of leaving the Mac awake without a word.
        if let running = active, running.requestedMode == .timed || running.requestedMode == .manual,
           sessionTimerMinutes == 0, state == .protected,
           now - running.startedAtMonotonic >= Double(config.runCapMinutes) * 60 {
            notices.append(trf("This Timed session has kept the Mac awake for %lld min, longer than the session time limit of %lld min. Infinite has no time limit on the charger. Choose Timed again to stop it.",
                               Int((now - running.startedAtMonotonic) / 60), config.runCapMinutes))
        }
        let health = latestHealth
        let summary = health.map(HealthSummary.from) ?? .unknown
        if let failure = history.lastError { notices.append(trf("History unavailable: %@.", failure)) }
        if omittedHistoryRecords > 0 { notices.append(trf("History omitted %lld transitions while storage was busy.", omittedHistoryRecords)) }
        let badges = badgeStates()
        let working = AgentBadgeState.workingSummary(badges)
        let waiting = AgentBadgeState.waitingSummary(badges)
        let summaryParts = [working, waiting].filter { !$0.hasPrefix("No ") }
        let taskSummary = summaryParts.isEmpty ? tr("No selected agents reporting work") : summaryParts.joined(separator: " · ")
        let data = DashboardData(
            mode: active?.requestedMode ?? config.mode, state: state,
            reasonText: latestReason ?? "", sessionRunning: active != nil,
            leaseVerified: holdReconciler.leaseVerified(now: now),
            powerActuationAvailable: holdReconciler.leaseVerified(now: now) || keepAwake.verified,
            lidDisplayText: summary.lidDisplay,
            capabilityText: closedLidCapabilityText, capabilityAction: closedLidCapabilityAction,
            updateVersion: updates.snapshot.phase == .available ? updates.snapshot.version : nil,
            helperUpdateAvailable: helper.outdated,
            tasks: allObservedTasks(now: now).map {
                DashboardTaskRow(id: $0.id, provider: agents.provider(for: $0.id) ?? activityProvider(for: $0.id) ?? "agent",
                    stateText: $0.state.rawValue, confidenceText: $0.confidence.rawValue)
            },
            taskSummaryText: taskSummary,
            batteryText: summary.battery, thermalText: summary.thermal,
            temperatureText: health.map { tr($0.temperature.displayText) },
            sensorDetailsText: health.map { sensorDetails($0, now: now) },
            cpuText: health?.cpuPercent.map { String(format: "%.1f%%", $0) },
            freshnessText: trf("Read-only telemetry · backend unverified · Closed lid: %@, %@", tr(PowerMode.standard.title), helperSummary),
            isStale: health == nil,
            graceRemainingSeconds: graceRemaining,
            capRemainingSeconds: capRemaining,
            completionDelayText: trf("Sleep when done: %lld min", sessionSleepDelayMinutes ?? config.completionDelayMinutes),
            banner: .unsupported, bannerMessage: notices.isEmpty ? nil : notices.joined(separator: "\n"),
            lastSessionText: active.map { trf("Session %@ rev %@", String($0.id.prefix(8)), "\($0.stateRevision)") },
            stopEnabled: active != nil, startEnabled: menuBarCanStart && menuBarAutoAvailable, metrics: DashboardMetric.from(health), agents: badges,
            timerMinutes: active == nil ? nil : sessionTimerMinutes,
            timerMaximumMinutes: active == nil ? nil : timerMaximumMinutes(now: now),
            timerAllowsInfinite: active == nil || !batteryLimited,
            batteryLimitText: active == nil ? nil : batteryLimitText(now: now),
            sleepDelayMinutes: active == nil ? nil : sessionSleepDelayMinutes,
            keepingAwakeWithLidOpen: state == .protected && !holdReconciler.leaseVerified(now: now)
                && keepAwake.verified && health?.lidState == .open,
            playingMusic: MusicSource.allCases.filter { musicHolding.contains($0) })
        return data
    }

    // MARK: - Settings / log / onboarding windows

    func applySettings(_ candidate: Configuration, expectedRevision: Int) -> SettingsCommitResult {
        guard revision == expectedRevision else {
            return .conflict(configuration: config, revision: revision)
        }
        do { try candidate.validate() } catch { return .failed("Settings failed validation. Nothing was saved.") }
        guard persistConfig(candidate) else { return .failed("Couldn’t save settings. Check storage and retry.") }
        record(category: .configuration, newState: sessionStateForRecord(), reasons: ["configApplied"])
        refresh()
        return .saved(revision: revision)
    }

    /// Why a patch was refused. A stop level at or above the start level is the one refusal a user can cause from a
    /// menu (the stop menu offers up to 50 percent), so it names the other setting instead of a generic message.
    func settingsRefusal(for patch: ConfigPatch) -> String {
        do { _ = try config.applying(patch) } catch ConfigError.outOfRange(let field, _, _) where field == "batteryEntryPercent" {
            return "Not applied — the stop level must stay below “Start on battery at or above” (Advanced). Raise that first."
        } catch {}
        return "Invalid setting. Last applied value retained."
    }

    func applySettingsPatch(_ patch: ConfigPatch, expectedRevision: Int) -> SettingsCommitResult {
        guard revision == expectedRevision else {
            return .conflict(configuration: config, revision: revision)
        }
        if let refusal = powerModeRefusal(patch) { return .failed(refusal) }
        guard let candidate = try? config.applying(patch) else { return .failed(settingsRefusal(for: patch)) }
        return applySettings(candidate, expectedRevision: expectedRevision)
    }

    /// Runtime UI/RPC writes prepare away from the main thread. Revision and
    /// cancellation are checked again before installing the prepared inode.
    func applySettingsPatchAsync(_ patch: ConfigPatch, expectedRevision: Int,
                                 deadline: Double? = nil) async -> SettingsCommitResult {
        guard !authorityUnavailable, !terminationFlowActive else { return .failed("Not applied — the local authority is unavailable, quitting, or another CamLid instance owns it.") }
        guard !hasPendingSettingsInstallation else { return .unconfirmed("Outcome unconfirmed — a previous settings write is still finishing. Wait for confirmation before retrying.") }
        guard revision == expectedRevision else {
            record(category: .configuration, newState: sessionStateForRecord(), reasons: ["configConflict"])
            return .conflict(configuration: config, revision: revision)
        }
        if let refusal = powerModeRefusal(patch) { return .failed(refusal) }
        guard revision < Int.max, let candidate = try? config.applying(patch),
              let data = try? JSONEncoder().encode(PersistedSettings(
                  schemaVersion: PersistedSettings.currentSchemaVersion, revision: revision + 1, configuration: candidate)) else {
            return .failed(settingsRefusal(for: patch))
        }
        let expires = min(deadline ?? (uptime() + settingsWriteBudget), uptime() + settingsWriteBudget)
        settingsPreparationCount += 1
        defer { settingsPreparationCount -= 1 }
        guard let prepared = await settingsPreparer.prepare(data, beside: configURL, deadline: expires) else {
            record(category: .configuration, newState: sessionStateForRecord(), reasons: ["configWriteFailed"])
            return .failed("Not applied — storage is busy or unavailable. Retry the edit.")
        }
        defer { settingsPreparer.discard(prepared) }
        guard !Task.isCancelled, uptime() < expires, !terminationFlowActive, !authorityUnavailable else {
            record(category: .configuration, newState: sessionStateForRecord(), reasons: ["configWriteFailed"])
            return .failed("Not applied — the write expired, was cancelled, or the authority is quitting. Retry when available.")
        }
        guard revision == expectedRevision, !hasPendingSettingsInstallation else {
            record(category: .configuration, newState: sessionStateForRecord(), reasons: ["configConflict"])
            return .conflict(configuration: config, revision: revision)
        }
        let token = UUID()
        settingsInstallToken = token
        let outcome = await settingsPreparer.install(prepared, at: configURL, deadline: expires) { [weak self] success in
            Task { @MainActor in self?.finishSettingsInstallation(token: token, candidate: candidate, nextRevision: expectedRevision + 1, success: success) }
        }
        switch outcome {
        case .installed:
            finishSettingsInstallation(token: token, candidate: candidate, nextRevision: expectedRevision + 1, success: true)
            return .saved(revision: expectedRevision + 1)
        case .failed:
            finishSettingsInstallation(token: token, candidate: candidate, nextRevision: expectedRevision + 1, success: false)
            return .failed("Not applied — storage is unavailable. Retry the edit.")
        case .unconfirmed:
            record(category: .configuration, newState: sessionStateForRecord(), reasons: ["configCommitUnconfirmed"])
            return .unconfirmed("Outcome unconfirmed — storage is still finishing the write. It may apply later; wait for confirmation before retrying.")
        }
    }

    private func finishSettingsInstallation(token: UUID, candidate: Configuration, nextRevision: Int, success: Bool) {
        guard settingsInstallToken == token else { return }
        settingsInstallToken = nil
        if success {
            acceptPersistedConfig(candidate, nextRevision: nextRevision)
            record(category: .configuration, newState: sessionStateForRecord(), reasons: ["configApplied"])
        } else {
            record(category: .configuration, newState: sessionStateForRecord(), reasons: ["configWriteFailed"])
        }
        refresh()
    }

    func settleSettingsInstallation(timeout: Double = 2) async -> Bool {
        let end = uptime() + max(0, min(timeout, 2))
        while hasPendingSettingsWork, uptime() < end {
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }
        }
        return !hasPendingSettingsWork
    }

    /// The update check and install live in Settings › Updates (owner, 2026-12-03: no separate window).
    public func menuBarOpenUpdates() {
        showSettingsPane(.updates)
    }

    public func menuBarCheckForUpdates() {
        menuBarOpenUpdates()
        updates.check()
    }

    public var menuBarAvailableUpdate: String? { updates.snapshot.phase == .available ? updates.snapshot.version : nil }

    private func updateSafetyContext() -> UpdateSafetyContext {
        var context = UpdateSafetyContext()
        context.sessionActive = session != nil
        context.recoveryRequired = session?.effectiveState == .recoveryRequired
        context.unsavedSettings = hasPendingSettingsWork || utilityUI?.settingsDirty == true
        return context
    }

    func showSettings() { showUtility(.settings) }

    /// Opens Settings on one pane, as the Settings menu item and the Dashboard's links do.
    func showSettingsPane(_ section: SettingsSection) {
        preferences.set(section.rawValue, forKey: "CamLidSettingsSection")
        showSettings()
    }

    func showActivityLog(show: Bool = true) {
        if show { showUtility(.activity) }
        let recipient = utilityUI
        let requestID = UUID()
        recipient?.send(.historyLoading(requestID))
        Task { [weak self] in
            guard let self else { return }
            let records = await self.history.transitions()
            guard recipient === self.utilityUI else { return }
            recipient?.send(.history(requestID, records ?? [],
                error: records == nil ? (self.history.lastError ?? "History read timed out. Retry to confirm current records.") : self.history.lastError,
                outcome: self.activityOutcome))
        }
    }

    private func deleteHistory(sessionID: String?) {
        guard !authorityUnavailable, !terminationFlowActive else {
            activityOutcome = "History changes unavailable: CamLid is quitting or another instance owns the authority."; showActivityLog(show: false); return
        }
        Task { [weak self] in
            guard let self else { return }
            guard !self.terminationFlowActive else { return }
            let receipt = await self.history.delete(sessionID: sessionID)
            if let receipt, self.history.lastError == nil {
                self.activityOutcome = String(format: "Deleted %lld records.", receipt.removedCount)
            } else {
                self.activityOutcome = "Deletion unconfirmed. Refresh history before retrying; a started operation may finish after its deadline."
            }
            self.showActivityLog(show: false)
        }
    }

    private func exportLog() {
        Task { [weak self] in
            guard let self, !self.terminationFlowActive else { return }
            guard let data = await self.history.exportRedactedJSON(salt: UUID().uuidString), self.history.lastError == nil else {
                self.activityOutcome = "Export unavailable: history could not be read."; self.showActivityLog(show: false); return
            }
            guard !self.terminationFlowActive else { return }
            self.utilityUI?.send(.exportData(data))
        }
    }

    /// Only the tests wait on this; 0.7 s fails under CPU load.
    func flushHistory(timeout: Double = 10) async -> Bool { await history.flush(timeout: timeout) }

    func showOnboarding() { showUtility(.onboarding) }

    @discardableResult func finishOnboarding() -> Bool {
        guard !authorityUnavailable, !terminationFlowActive else { return false }
        guard !preferences.bool(forKey: Self.onboardedKey) else { return true }
        preferences.set(true, forKey: Self.onboardedKey)
        record(category: .configuration, newState: sessionStateForRecord(), reasons: ["onboardingComplete"])
        refresh(); return true
    }

    /// Selected editors that read their chat through Accessibility. The permission is asked for only while one is selected.
    private var editorChatProviders: Set<String> {
        Set(config.adapterEnrollment).intersection(AgentProviderCatalog.stopButtonProviderIDs)
    }

    private func pollProcesses() {
        guard !processPolling, uptime() - lastProcessPoll >= 5 else { return }
        processPolling = true
        let started = uptime()
        lastProcessPoll = started
        let scanLifetimeRules = hasLifetimeRules && session?.requestedMode == .auto
        let lifetimeNames = NativeProcessList.kernelNames(of: config.lifetimeRules ?? [])
        let sampleActivity = sampleActivityNow
        let reportedOrcaProviders = orcaReportedProviders()
        // Selected editors whose chat is read through Accessibility, once the user has allowed it.
        let editorChat = permissions.accessibilityGranted ? editorChatProviders : []
        let checkInstallation = started - installationCheckedAt >= 300
        Task { [weak self] in
            let (candidates, complete, installation, lifetime, activity, orcaRunning, ideRunning) = await Task.detached(priority: .utility) {
                let installation = checkInstallation ? AgentCLIInstallation.snapshot() : nil
                let processList = NativeProcessList()
                let snapshot = processList.agentSnapshot()
                let candidates = ProcessDiscovery(provider: InMemoryProcessList(records: snapshot.records),
                    patterns: AgentProviderCatalog.processPatterns, maxFallbackEntries: NativeProcessList.maximumAgentProcesses).discover()
                let lifetime = scanLifetimeRules ? processList.lifetimeSnapshot(ruleNames: lifetimeNames) : nil
                // Anything running inside Orca is Orca's, whichever agent it is, so its presence is not its own provider's.
                let orcaRunning = candidates.filter { $0.provider != "orca" && NativeProcessList.runsUnderOrca($0.identity.pid) }
                // An editor's own agent (no terminal, under its helper) is the editor's, not its own provider's: the chip of the
                // agent would otherwise read "Unknown" for as long as the editor is open, and Auto could not complete.
                let orcaPIDs = Set(orcaRunning.map { $0.identity.pid })
                let ideRunning: [(pid: Int32, editor: String)] = candidates.compactMap { candidate in
                    guard !orcaPIDs.contains(candidate.identity.pid),
                          let editor = NativeProcessList.ideHostedProvider(candidate.identity.pid) else { return nil }
                    return (candidate.identity.pid, editor)
                }
                let activity = NativeProcessList.readingEditorChat(sampleActivity(reportedOrcaProviders), providers: editorChat)
                return (candidates, snapshot.complete, installation, lifetime, activity, orcaRunning, ideRunning)
            }.value
            guard let self else { return }
            self.processPolling = false
            if let installation {
                self.installationSnapshot = installation
                self.installationCheckedAt = started
            }
            self.lifetimeProcessSnapshot = lifetime
            let orcaRunPIDs = Set(orcaRunning.map { $0.identity.pid })
            self.orcaRunAgentCount = orcaRunning.count
            let ideRunPIDs = Set(ideRunning.map(\.pid))
            self.ideRunAgentCounts = Dictionary(ideRunning.map { ($0.editor, 1) }, uniquingKeysWith: +)
            self.receiveProcessSnapshot(candidates.filter { !orcaRunPIDs.contains($0.identity.pid) && !ideRunPIDs.contains($0.identity.pid) },
                                        complete: complete, observedAt: started)
            self.receiveActivity(activity.processes, at: activity.at)
            // Presence never fabricates working/idle/completion or an Auto hold.
        }
    }

    /// Providers Orca named an agent of in its last successful query, while that query is fresh and Orca observation is on.
    private func orcaReportedProviders() -> Set<String>? {
        guard config.orcaMetadataAllowed, uptime() - lastOrcaMetadataSuccess <= Self.orcaMetadataStaleSeconds else { return nil }
        return lastOrcaReportedProviders
    }

    private func pollOrcaMetadata() {
        guard config.orcaMetadataAllowed, Bundle.main.bundleURL.pathExtension == "app", !orcaMetadataPolling,
              Self.orcaPollDue(orcaRunning: orcaAppRunning, sinceLastPoll: uptime() - lastOrcaMetadataPoll) else { return }
        lastOrcaMetadataPoll = uptime(); orcaMetadataPolling = true
        let epoch = orcaMetadataEpoch
        let reusable = orcaStatusCache.flatMap { uptime() - $0.readAt < Self.orcaStatusReuseSeconds ? $0.bytes : nil }
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                Result { try OrcaPoller().snapshot(consent: true, reusingStatus: reusable) }
            }.value
            guard let self else { return }
            self.orcaMetadataPolling = false
            guard !self.terminationFlowActive, self.config.orcaMetadataAllowed, self.orcaMetadataEpoch == epoch else { return }
            switch result {
            case .success(let snapshot):
                if snapshot.statusRead { self.orcaStatusCache = (snapshot.status, snapshot.receivedAt) }
                self.receiveOrcaMetadataSnapshot(snapshot)
            case .failure(let error):
                self.orcaStatusCache = nil   // read `status` again next time
                // One failed poll keeps the last good state; `refresh` drops it once nothing good arrived for the stale window.
                self.orcaMetadataIssue = error is OrcaPollError ? "orcaMetadataUnavailable" : "orcaMetadataInvalid"
            }
        }
    }

    func receiveOrcaMetadataSnapshot(_ snapshot: OrcaMetadataSnapshot) {
        guard config.orcaMetadataAllowed else { return }
        let now = uptime(), duration = snapshot.receivedAt - snapshot.queryStartedAt
        let age = now - snapshot.receivedAt
        guard duration.isFinite, duration >= 0, duration <= 4.5, age.isFinite, age >= 0, age <= 1 else {
            orcaMetadataIssue = "orcaMetadataStale"; return   // a late reply is skipped, not trusted and not a reset
        }
        let events: [NormalizedEvent]
        do {
            events = try orcaMetadataTracker.consume(OrcaUISnapshot(statuses: snapshot.statuses,
                complete: true, observedAt: snapshot.receivedAt), now: now)
        } catch {
            // A snapshot the tracker refused changed nothing, so its numbering stays as it is.
            invalidateOrcaMetadata(issue: "orcaMetadataRejected")
            return
        }
        for event in events {
            do { _ = try receiveObservation(event) }
            catch {
                // The store refused an event the tracker had already numbered, which leaves a gap the store never closes.
                orcaMetadataTracker.restart()
                invalidateOrcaMetadata(issue: "orcaMetadataRejected")
                return
            }
        }
        lastOrcaMetadataSuccess = snapshot.receivedAt
        lastOrcaReportedProviders = snapshot.reportedProviders
        orcaMetadataIssue = "none"
    }

    private func invalidateOrcaMetadata(issue: String) {
        orcaMetadataIssue = issue
        lastOrcaMetadataSuccess = -Double.infinity
        let now = uptime()
        if let events = try? orcaMetadataTracker.consume(OrcaUISnapshot(statuses: [], complete: false, observedAt: now), now: now) {
            for event in events {
                do { try receiveObservation(event) } catch { orcaMetadataTracker.restart(); break }
            }
        }
    }

    /// Agents observed for activity: the terminal agents (spec 015). IDE-hosted agents (Cursor) are recognised by their
    /// app process, whose own CPU would read as work, so they stay presence-only. Antigravity is observed through its
    /// `agy` CLI process, which is the only process it counts.
    /// Idle levels measured 2026-11-01, all under the 0.03-core threshold: Claude Code 0.004–0.020, Codex 0–0.003,
    /// OpenCode 0.006–0.018, Freebuff 0.004–0.024, Pi 0.002–0.020.
    /// Working levels measured on 2026-11-28 with real tasks (read-only prompt, 15–110 s): Claude Code 0.10 (6 of 8
    /// five-second windows over 0.03), Antigravity agy 0.07 (37 of 40), Pi 0.06 on a short run (a long run stalled on its
    /// API), Codex 0.27 (all over 0.01), OpenCode 0.15 in the process of the open session, Copilot CLI 0.024 (own threshold),
    /// Kiro CLI 0.038 (37 of 41 windows over 0.03, 90 s task, `kiro-cli` seen under that name), Freebuff 0.08 while it
    /// answered (6 of 14 windows over 0.03; the terminal text could not be read to confirm the answer).
    /// shortcut: the working level of the others is not measured (Qwen, Droid, Crush, Cursor CLI…); they use
    /// the shared 0.03-core threshold, to be measured on a live session. Idle levels of the
    /// npm agents were measured on 2026-11-28 at their login screens (not signed in): Auggie, Continue, Copilot, Gemini
    /// and Qwen 0–0.001, Kilo 0.006–0.034, Cline 0.014–0.025, Codebuff 0.07–0.09 (over the threshold: an idle,
    /// signed-out Codebuff may read as work; Freebuff, the same program, measured 0.004–0.024 signed in).
    nonisolated static let activityProviders: Set<String> = AgentProviderCatalog.activityProviderIDs

    nonisolated static let activityProviderByName: [String: String] = {
        var byName: [String: String] = [:]
        for info in AgentProviderCatalog.providers where activityProviders.contains(info.id) {
            for name in info.processNames { byName[name] = info.id }
        }
        return byName
    }()

    nonisolated static func sampleActivity(_ list: NativeProcessList, reportedOrcaProviders: Set<String>?) -> (processes: [AgentActivityProcess], at: Double) {
        let sample = (list.activityProcesses(providerByName: activityProviderByName, ideHosts: AgentProviderCatalog.ideHosts,
                                             editors: AgentProviderCatalog.editorCPUHosts,
                                             localModels: AgentProviderCatalog.localModelProviderIDs,
                                             gpu: GPUUsageReader.secondsByProcess)
                    .applyingOrcaReports(reportedProviders: reportedOrcaProviders), ContinuousTime.now)
        return NativeProcessList.readingSessionFiles(sample)
    }

    /// Classifies each observed agent process and keeps the result as `activity` tasks. A process that is gone has
    /// finished; its task is dropped, so the policy sees no holding work and runs its normal completion grace.
    func receiveActivity(_ processes: [AgentActivityProcess], at: Double) {
        var tasks: [String: [AgentTask]] = [:]
        var memory: [String: AgentActivityMemory] = [:]
        var signals: [String: String] = [:]
        let previous = Dictionary(activityTasks.values.flatMap { $0 }.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        for process in processes where !process.orcaHosted {
            let key = "activity-\(process.reportedProvider)-\(process.pid)-\(String(process.startTime.bitPattern, radix: 16))"
            var state = activityMemory[key] ?? AgentActivityMemory()
            var result = AgentActivityClassifier.step(&state, AgentActivitySample(at: at, alive: true, cpuSeconds: process.cpuSeconds,
                processAgeSeconds: Date().timeIntervalSince1970 - process.startTime,
                readsGPU: process.readsGPU, gpuSeconds: process.gpuSeconds),
                threshold: process.threshold ?? AgentActivityClassifier.busyThreshold(for: process.provider))
            // The editor's chat shows its Cancel button: an answer is being written, whatever the CPU says (it can be waiting
            // on the network). The usual quiet window then keeps the state after the button goes.
            if process.uiBusy { state.noteWork(at: at); result = (.working, "ui") }
            // Spec 037 D2: a step of the turn was just written to the agent's own session file (either signal is enough).
            // Not while starting: a launch writes its session file without any work.
            if process.filesBusy, result.reason != "starting" {
                state.noteWork(at: at)
                if result.state != .working { result = (.working, "files") }
            }
            memory[key] = state
            guard let task = try? AgentTask(id: key, sessionID: "activity-\(process.reportedProvider)", runID: key,
                state: result.state, evidenceKind: .activity, confidence: .inferred,
                unknownUntilMonotonic: result.state == .unknown ? AgentActivityClassifier.unknownHoldDeadline(state) : nil) else { continue }
            tasks[process.reportedProvider, default: []].append(task)
            // History keeps the start and end of work only (sampling noise between idle and unknown is not news). The start
            // names the signal that decided it (spec 037 FR-005): cpu, gpu, files or ui.
            if (previous[key] == .working) != (result.state == .working) {
                record(category: .stateTransition, newState: sessionStateForRecord(),
                       reasons: ["agentStateChanged", "\(process.reportedProvider):\(result.state.rawValue)"]
                        + (result.state == .working && result.reason != "recent" ? ["signal:" + result.reason] : []))
            }
            if result.state == .working, result.reason != "recent" { signals[process.reportedProvider] = result.reason }
        }
        activityMemory = memory
        activityTasks = tasks
        // The last deciding signal of each provider still working (`camlid status`); a provider no longer working drops it.
        activitySignals = Dictionary(uniqueKeysWithValues: tasks.keys.compactMap { provider in
            guard tasks[provider]?.contains(where: { $0.state == .working }) == true,
                  let signal = signals[provider] ?? activitySignals[provider] else { return nil }
            return (provider, signal)
        })
        editorProcessCounts = Dictionary(processes.filter { $0.threshold != nil }.map { ($0.reportedProvider, 1) }, uniquingKeysWith: +)
    }

    /// Reported tasks plus outside-observed activity tasks for one provider.
    func sleepRelevantTasksForTesting(provider: String) -> [AgentTask] { activityTasks[provider] ?? [] }
    func setSessionForTesting(_ session: ProtectionSession?, timerMinutes: Int? = nil) {
        self.session = session; sessionTimerMinutes = timerMinutes
    }

    /// True when outside activity classifies this provider's running processes (none unknown).
    private func activityClassified(_ provider: String) -> Bool {
        guard let tasks = activityTasks[provider], !tasks.isEmpty else { return false }
        return !tasks.contains { $0.state == .unknown }
    }

    private func activityProvider(for id: String) -> String? {
        activityTasks.first { $0.value.contains { $0.id == id } }?.key
    }

    private func allObservedTasks(now: Double) -> [AgentTask] {
        agents.tasks(now: now) + activityTasks.values.flatMap { $0 }
    }

    func receiveProcessSnapshot(_ candidates: [ProcessCandidate], complete: Bool, observedAt: Double) {
        let age = uptime() - observedAt
        // A late or incomplete scan is skipped; completion turns uncertain only after 15 s without a good scan.
        guard age.isFinite, age >= 0, age <= 0.2 else { return }
        processCandidates = candidates
        lastProcessObservation = observedAt
        if complete { lastProcessSuccess = observedAt }
    }

    // MARK: - Same-user preview control

    func startControlService() {
        do {
            let standardAllowance = controlAllowance
            try controlServer.start(replyTimeout: max(3, standardAllowance + 1)) { [weak self] command, payload in
                let allowance = command == .diagnose ? 5.5 : standardAllowance
                let box = ControlReplyBox(timeout: allowance + 0.1)
                let deadline = ContinuousTime.now + allowance
                Task { @MainActor in
                    guard let self, ContinuousTime.now < deadline else {
                        box.finish(.failure(IPCError.unavailable)); return
                    }
                    do { box.finish(.success(try await self.handleControlAsync(command, payload: payload, deadline: deadline))) }
                    catch { box.finish(.failure(error)) }
                }
                return try box.wait()
            }
        } catch {
            authorityUnavailable = true
            if case IPCError.policyDenied(let reason) = error {
                refusalNotice = String(format: "Local control unavailable: %@", reason)
            } else { refusalNotice = "Local control couldn’t start; another copy of CamLid may be running." }
        }
    }

    func handleControlAsync(_ command: AllowlistedCommand, payload: Data, deadline: Double) async throws -> Data {
        try requireControlAdmission(command)
        if command == .admitCommand { return try await admitCommandRun(payload) }
        if command == .diagnose {
            _ = try BoundedPayload(payload)
            guard payload.isEmpty else { throw IPCError.invalidInput("diagnoseTakesNoPayload") }
            let snapshot = await diagnosticSnapshot()
            let bytes = try snapshot.boundedJSON()
            return try JSONEncoder().encode(CLIResult(json: String(decoding: bytes, as: UTF8.self), exitCode: snapshot.hasCoverage ? 0 : 4))
        }
        if command == .logsExport {
            _ = try BoundedPayload(payload)
            guard let data = await history.exportRedactedJSON(salt: UUID().uuidString,
                timeout: max(0, min(historyBudget, deadline - uptime()))) else { throw IPCError.unavailable }
            return data
        }
        if command == .operate { return try JSONEncoder().encode(await operate(payload)) }
        if command == .start { return try JSONEncoder().encode(await startFromControl(payload)) }
        guard command == .configSet else { return try handleControl(command, payload: payload) }
        _ = try BoundedPayload(payload)
        let options = try JSONDecoder().decode(CLIOptions.self, from: payload)
        guard let raw = options.flags["patchJSON"] else { throw IPCError.invalidInput("missingPatch") }
        var context = CommandContext(historyStore: nil)
        context.config = config; context.revision = revision; context.session = session
        context.files["remote-patch"] = raw
        var sanitized = options; sanitized.flags["file"] = "remote-patch"
        let result = Commands.dispatch("config set", options: sanitized, context: &context)
        // Only a patch that changes something is applied: an unchanged one answers at once, with the revision it stands at.
        guard result.exitCode == 0, options.flags["dry-run"] == nil, Self.replyChanged(result) else {
            return try JSONEncoder().encode(result)
        }
        guard let dictionary = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { throw IPCError.invalidInput("invalidPatch") }
        let patch = try ConfigPatch(jsonDictionary: dictionary)
        switch await applySettingsPatchAsync(patch, expectedRevision: revision, deadline: deadline) {
        case .saved: return try JSONEncoder().encode(result)
        case .conflict:
            return try JSONEncoder().encode(CLIReply.refused("configSet", reason: "revisionConflict", extra: ["currentRevision": revision]))
        case .failed: throw IPCError.unavailable
        case .unconfirmed:
            return try JSONEncoder().encode(CLIReply.refused("configSet", reason: "commitUnconfirmed",
                extra: ["mayApplyLater": true, "readBackRequired": true]))
        }
    }

    /// The menu-bar spinner runs while activity keeps an Auto session awake: a working agent, or music (spec 025).
    static func isHoldingForActivity(mode: RequestedMode?, agentWorking: Bool, musicHolding: Set<MusicSource>,
                                     audioHolding: Bool = false) -> Bool {
        mode == .auto && (agentWorking || !musicHolding.isEmpty || audioHolding)
    }

    /// Whether a state change belongs in Activity history: a change that starts or ends work, waiting, completion or
    /// failure. Idle and unknown flicker is not news, so it does not write a record.
    static func isNewsForHistory(from before: TaskState?, to after: TaskState) -> Bool {
        func significant(_ state: TaskState?) -> Bool {
            switch state {
            case .working, .waiting, .completed, .failed: true
            case .idle, .unknown, nil: false
            }
        }
        return before != after && (significant(before) || significant(after))
    }

    /// In-process observer metadata only; no provider/IPC producer can call this path.
    @discardableResult
    func receiveObservation(_ event: NormalizedEvent) throws -> String {
        guard AgentBadgeState.providers.contains(event.provider) else {
            throw IPCError.policyDenied("unsupportedObservedProvider")
        }
        let now = uptime()
        func matching() -> AgentTask? {
            agents.tasks(now: now).first {
                $0.sessionID == event.sessionID && $0.runID == event.runID && agents.provider(for: $0.id) == event.provider
            }
        }
        let stateBefore = matching()?.state
        let result = try agents.ingest(JSONEncoder().encode(event), now: now)
        if result == "applied", let task = agents.tasks(now: now).first(where: {
            $0.sessionID == event.sessionID && $0.runID == event.runID && agents.provider(for: $0.id) == event.provider
        }) {
            // A gap fill may apply a buffered terminal observation.
            let identity = EvidenceNormalizer.runKey(provider: event.provider,
                sessionID: event.sessionID, runID: event.runID) + "\0" + String(event.epoch)
            if task.evidenceKind != .process && (task.state == .working || task.state == .waiting) {
                exactTaskEpoch = identity
            }
            if task.evidenceKind != .process,
               task.state == .failed || (task.state == .completed && session?.requestedMode != .auto) {
                outcomeNotifications.emit(category: task.state == .failed ? .failure : .completion,
                    session: session?.id ?? "app", event: identity,
                    reason: "terminalEvidence", now: now,
                    message: task.state == .failed ? AlertText.taskFailed(provider: event.provider)
                        : AlertText.taskFinished(provider: event.provider))
            }
        }
        refresh()
        // Only news is history: work, waiting, completion or failure starting or ending. An unchanged state re-reported on
        // every poll flooded Activity (20 521 of 21 489), and idle/unknown flicker does too (Orca: 600–1,300 flips a day).
        if let stateAfter = matching()?.state, Self.isNewsForHistory(from: stateBefore, to: stateAfter) {
            record(category: .stateTransition, newState: sessionStateForRecord(),
                   reasons: ["agentStateChanged", "\(event.provider):\(stateAfter.rawValue)"])
        }
        return result
    }

    func handleControl(_ command: AllowlistedCommand, payload: Data) throws -> Data {
        try requireControlAdmission(command)
        // Renewal and finish carry their own payloads, not CLIOptions, so they are handled before the options decode.
        if command == .renewCommand { return try JSONEncoder().encode(try renewCommandRun(payload)) }
        if command == .finishCommand { return try JSONEncoder().encode(try finishCommandRun(payload)) }
        _ = try BoundedPayload(payload)
        if command == .logsExport {
            // Real transport uses the ordered off-main read path above.
            throw IPCError.unavailable
        }
        let options = payload.isEmpty ? CLIOptions() : try JSONDecoder().decode(CLIOptions.self, from: payload)
        var context = CommandContext(historyStore: nil)
        context.config = config; context.revision = revision; context.session = session
        context.health = latestHealth; context.nowMonotonic = uptime()
        var result: CLIResult
        switch command {
        case .agentsList:
            result = agentsListReply()
        case .status, .doctor:
            latestHealth = currentHealth()
            let readiness = protectionReadiness()
            var object: [String: Any] = ["schemaVersion": 1, "available": true,
                "powerActuation": holdReconciler.leaseVerified(now: uptime()),
                "leaseVerified": holdReconciler.leaseVerified(now: uptime()),
                "backendVerified": holdReconciler.leaseVerified(now: uptime()),
                "configuredMode": config.mode.rawValue, "activeSessionMode": session?.requestedMode.rawValue as Any? ?? NSNull(),
                "closedLidPermit": closedLidPermit().statusCode,
                "keepAwakeApps": helper.keepAwakeApps.map { ["name": $0.name, "resetsSleepSetting": $0.resetsSleepSetting] },
                "restoration": holdReconciler.status == .inactive && holdReconciler.restoration == .verified
                    ? "noPowerResourcesOwned" : "\(holdReconciler.restoration)",
                // While a session runs, its state is what the Mac is doing (the Dashboard and `start` report it too);
                // readiness only describes whether a session could start.
                "mode": config.mode.rawValue, "effectiveState": session?.effectiveState.rawValue ?? readiness.state.rawValue, "policyState": sessionStateForRecord().rawValue,
                "revision": revision, "reasonCodes": readiness.blockerCodes,
                "settingsCommitPending": hasPendingSettingsWork,
                "historyError": history.lastError as Any? ?? NSNull(),
                "omittedHistoryRecords": omittedHistoryRecords,
                "deferredHistoryRecords": terminationDeferredHistory.count,
                "toolDiagnostic": NSNull()]
            updates.refreshSafety()
            object["batteryModeActive"] = session != nil && config.batteryModeAllowed && !config.chargingOnly && latestHealth?.powerSource == .battery
            object["lowPowerByCamLid"] = helperLowPower == "on"
            object["agentSourceLimitations"] = ["observation": "externalOSMetadataAndReadOnlyOrcaMetadata", "setupRequired": false,
                "providerConnections": config.orcaMetadataAllowed, "providerEventsAccepted": false,
                "processScanCompleteAndFresh": uptime() - lastProcessSuccess <= 15,
                "standaloneTurnLifecycle": "unknown", "remoteWork": "unverified", "processPresenceProvesWork": false] as [String: Any]
            object["orcaUIObservation"] = ["source": "removedAccessibilitySource",
                "lastIssue": orcaUIIssue as Any? ?? NSNull(), "qualification": "removed",
                "completionCoverageQualified": false, "providerConnection": false,
                "permissionPrompted": permissions.promptRequested ? NSNull() as Any : false,
                "permissionPromptRequested": permissions.promptRequested,
                "permissionState": permissions.accessibility,
                "readDiagnostics": ["stage": orcaUIReadDiagnostics.stage,
                    "nodesVisited": orcaUIReadDiagnostics.nodesVisited,
                    "axError": orcaUIReadDiagnostics.axError as Any? ?? NSNull(),
                    "arrayCount": orcaUIReadDiagnostics.arrayCount as Any? ?? NSNull(),
                    "ancestorPath": orcaUIReadDiagnostics.ancestorPath.map {
                        ["depth": $0.depth, "role": $0.role, "frame": $0.frame as Any? ?? NSNull()] as [String: Any]
                    }]] as [String: Any]
            object["orcaMetadataObservation"] = ["source": "readOnlyOrcaCLI", "enabled": config.orcaMetadataAllowed,
                "lastIssue": orcaMetadataIssue, "queryReceiptAgeSeconds": lastOrcaMetadataSuccess.isFinite ? max(0, uptime() - lastOrcaMetadataSuccess) as Any : NSNull(),
                "sourceStateFreshness": "unverified", "completionCoverageQualified": false,
                "mixedJSONTransientMemory": true, "contentSavedOrSentToAI": false] as [String: Any]
            object["orcaUIStructureSurvey"] = NSNull()   // the Accessibility survey was removed; the key stays for readers
            object["permissions"] = ["accessibility": permissions.accessibility,
                "notifications": outcomeNotifications.permissionState,
                "settingsError": permissions.settingsError as Any? ?? NSNull()] as [String: Any]
            object["evidenceCapacity"] = ["holdingTasks": allObservedTasks(now: uptime()).filter { PolicyEngine.holdsSession($0, now: uptime()) }.count,
                "maxHoldingTasks": PolicyLimits.maxEnrolledTasks, "trackedRuns": agents.trackedRunCount,
                "retiredRuns": agents.retiredRunCount, "lastRejection": agents.lastRejection as Any? ?? NSNull()] as [String: Any]
            object["agentDetection"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(badgeStates()))
            object["keepAwake"] = ["held": keepAwake.held, "verified": keepAwake.verified,
                "issue": keepAwake.issue as Any? ?? NSNull()] as [String: Any]
            object["shortcut"] = ["keys": "control-option-command-K", "registered": shortcut.isRegistered]
            var protection = try JSONSerialization.jsonObject(with: JSONEncoder().encode(readiness)) as! [String: Any]
            protection["readinessState"] = protection.removeValue(forKey: "state")
            object["protection"] = protection
            var updatesObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(updates.snapshot)) as! [String: Any]
            updatesObject["installationAvailable"] = updates.canInstall
            updatesObject["automaticChecks"] = updates.automaticChecks
            object["updates"] = updatesObject
            if let latestHealth {
                var health = try JSONSerialization.jsonObject(with: JSONEncoder().encode(latestHealth)) as! [String: Any]
                var temperature = try JSONSerialization.jsonObject(with: JSONEncoder().encode(latestHealth.temperature)) as! [String: Any]
                temperature["ageSeconds"] = latestHealth.temperature.sampledAtMonotonic.map { max(0, uptime() - $0) } as Any? ?? NSNull()
                health["temperature"] = temperature
                let heat = sensors.batteryHeatSource
                health["heatProtection"] = ["source": heat.source as Any? ?? NSNull(), "skipped": heat.skipped] as [String: Any]
                if var lid = health["lid"] as? [String: Any] {
                    lid["ageSeconds"] = latestHealth.lid?.sampledAtMonotonic.map { max(0, uptime() - $0) } as Any? ?? NSNull()
                    health["lid"] = lid
                }
                object["health"] = health
            }
            if let session {
                var sessionObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as! [String: Any]
                sessionObject["source"] = sessionSource.rawValue
                // Spec 039: the wall-clock end of the timer or limit, for Shortcuts' Get Status.
                sessionObject["endsAt"] = session.capDeadlineMonotonic
                    .map { ISO8601DateFormatter().string(from: Date().addingTimeInterval(max(0, $0 - uptime()))) } as Any? ?? NSNull()
                object["session"] = sessionObject
            }
            object["tasks"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(allObservedTasks(now: uptime())))
            for (key, value) in controlStatusFields() { object[key] = value }
            result = CLIResult(json: String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self), exitCode: 0)
        case .admitCommand:
            throw IPCError.invalidInput("admitIsAsync")   // handled by `handleControlAsync` → `admitCommandRun`
        case .sleep:
            guard options.positionals.isEmpty, Set(options.flags.keys).isSubset(of: ["json", "dry-run"]),
                  options.flags.values.allSatisfy({ $0 == "true" }) else { throw IPCError.invalidInput("invalidSleepOptions") }
            let display = LiveSensorProvider.displayObservation()
            let input = LiveSensorProvider.recentInputObservation()
            let health = currentHealth()
            let now = uptime()
            let tasks = sleepRelevantTasks(now: now)
            let lifetime = updateLifetimePolicy(now: now)
            let lifetimeContributes = session.map {
                $0.requestedMode == .auto && !$0.latchedSafetyStop
                    && [.ready, .protected, .completionGrace].contains($0.effectiveState)
            } ?? false
            let decision = GuardedSleepDecision.evaluate(now: now,
                observedAt: health.lid?.sampledAtMonotonic ?? .nan, lid: health.lidState,
                displaysObservedAt: display.sampledAtMonotonic, displays: display.state,
                inputObservedAt: input.sampledAtMonotonic, idleSeconds: input.idleSeconds,
                workActive: tasks.contains { [.working, .waiting].contains($0.state) }
                    || (lifetimeContributes && lifetime?.hasActiveRule == true),
                workUnknown: tasks.contains { $0.state == .unknown } || (lifetimeContributes
                    && (lifetime?.hasUnknownHold == true || lifetime?.suppressesAutoCompletion == true || lifetime == nil))
                    || now - lastProcessSuccess > 5 || agentCompletionUncertain(badgeStates()),
                restore: .verified, backendVerified: false)
            if options.flags["dry-run"] == nil, !decision.eligible {
                record(category: .stateTransition, newState: sessionStateForRecord(),
                    reasons: ["sleepBlocked"] + decision.blockers)
            }
            let data = try JSONEncoder().encode(decision)
            result = CLIResult(json: String(decoding: data, as: UTF8.self), exitCode: decision.eligible ? 0 : 3)
        case .configGet:
            result = Commands.dispatch("config get", options: options, context: &context)
        case .configSet:
            guard let patch = options.flags["patchJSON"] else { throw IPCError.invalidInput("missingPatch") }
            context.files["remote-patch"] = patch
            var sanitized = options; sanitized.flags["file"] = "remote-patch"
            result = Commands.dispatch("config set", options: sanitized, context: &context)
            if result.exitCode == 0, options.flags["dry-run"] == nil, Self.replyChanged(result) {
                guard persistConfig(context.config) else { throw IPCError.unavailable }
                record(category: .configuration, newState: sessionStateForRecord(), reasons: ["configApplied"])
                refresh()
            }
        case .start:
            throw IPCError.invalidInput("startIsAsync")   // handled by `handleControlAsync` → `startFromControl`
        case .quit:
            // Closing the hold connection makes the helper restore the sleep setting.
            let cleanup = releaseHoldForQuit()
            record(category: .configuration, newState: .off, reasons: ["cliQuit", cleanup])
            // AppKit's terminateLater loop must not nest inside a main-dispatch
            // callback: that blocks the main-actor cleanup task from replying.
            NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0.2)
            result = CLIResult(json: "{\"schemaVersion\":1,\"accepted\":true,\"powerActuation\":false,\"cleanupOutcome\":\"\(cleanup)\"}", exitCode: 0)
        case .stop:
            let hadSession = session != nil
            let held = holdReconciler.status == .held
            menuBarStopProtection()
            // With a held lease the release is sent on the next tick; `status` shows `restoration` when it lands.
            let cleanup = held ? "releaseRequested" : "noPowerResourcesOwned"
            result = CLIResult(json: "{\"schemaVersion\":1,\"released\":\(hadSession),\"cleanupOutcome\":\"\(cleanup)\"}", exitCode: 0)
        default: throw IPCError.policyDenied("commandNotAvailable")
        }
        return try JSONEncoder().encode(result)
    }

    /// `camlid start [--mode auto|timed] [--duration 45m|2h|infinite]`, through the same checks as the Dashboard buttons, so
    /// every refusal (mode, battery entry, closed-lid permit) applies. Asking for the session that already runs changes
    /// nothing. A different session is refused unless `--replace` ends or retimes it. `--save-mode` saves the mode only after
    /// the start has passed its checks, so a refused start saves nothing. Power is held only later, once the helper confirms.
    func startFromControl(_ payload: Data) async -> CLIResult {
        let options = payload.isEmpty ? CLIOptions() : ((try? JSONDecoder().decode(CLIOptions.self, from: payload)) ?? CLIOptions())
        let request: StartRequest
        switch StartRequest.parse(options) {
        case .refused(let refusal): return refusal
        case .accepted(let accepted): request = accepted
        }
        guard !authorityUnavailable else { return CLIReply.refused("start", reason: "appUnavailable") }
        guard !terminationFlowActive else { return CLIReply.refused("start", reason: "applicationTerminating") }
        guard !hasPendingSettingsWork else { return CLIReply.refused("start", reason: "settingsPending") }
        if request.closedLid, !config.closedLidOptIn { return CLIReply.refused("start", reason: "closedLidOff") }

        // What the call does to the running session, decided before anything changes.
        let running = session
        let outcome: String
        if let running {
            if runningSessionMatches(request) {
                outcome = "alreadyRunning"
            } else if !request.replace {
                return CLIReply.refused("start", reason: "sessionAlreadyActive", detail: running.requestedMode.rawValue)
            } else {
                outcome = running.requestedMode == request.mode ? "timerChanged" : "replaced"
            }
        } else {
            outcome = "started"
        }
        if outcome == "started" || outcome == "replaced" {
            guard holdReconciler.restoration != .failed else { return CLIReply.refused("start", reason: "recoveryRequired") }
            if let block = startBlock(for: request.mode, health: currentHealth(), endingCurrentSession: outcome == "replaced") {
                return CLIReply.refused("start", reason: block.reason, detail: block.notice)
            }
        }
        var savedMode = false
        if request.saveMode, config.mode != request.mode {
            var patch = ConfigPatch(); patch.mode = request.mode
            switch await applySettingsPatchAsync(patch, expectedRevision: revision) {
            case .saved: savedMode = true
            case .conflict: return CLIReply.refused("start", reason: "revisionConflict")
            case .failed(let message): return CLIReply.refused("start", reason: "storageUnavailable", detail: message)
            case .unconfirmed: return CLIReply.refused("start", reason: "commitUnconfirmed")
            }
            // The save suspends this call, so the session is checked again before it starts or changes.
            guard session?.id == running?.id else {
                return CLIReply.refused("start", reason: "sessionAlreadyActive",
                    hint: "The session changed while the mode was saved. Read `camlid status`, then retry. The mode stays saved.")
            }
        }
        var changed = outcome == "started" || outcome == "replaced" || savedMode
        var replacedPseudonym: String?
        switch outcome {
        case "started":
            await startPreviewSession(mode: request.mode, source: request.source)
        case "replaced":
            replacedPseudonym = running.map { ActivityStore.pseudonym(sessionID: $0.id, salt: activitySalt) }
            menuBarStopProtection()
            await startPreviewSession(mode: request.mode, source: request.source)
        default:
            break
        }
        var capApplied = false
        if request.mode == .timed, outcome != "alreadyRunning", session != nil, let minutes = request.minutes {
            switch adjustTimer(minutes, expectedRevision: revision) {
            case .success(let adjust):
                capApplied = adjust.capApplied
                changed = changed || adjust.changed
            case .failure(let failure) where outcome == "timerChanged":
                return CLIReply.refused("start", reason: failure.rawValue)
            case .failure:
                break   // The session started with its saved timer, and the reply reports the timer it runs.
            }
        }
        guard let active = session else {
            let block = startBlock(for: request.mode, health: currentHealth())
            return CLIReply.refused("start", reason: block?.reason ?? "notStarted", detail: refusalNotice ?? block?.notice)
        }
        var durationSeconds: Any = NSNull()
        if active.requestedMode != .auto, let timer = sessionTimerMinutes { durationSeconds = timer * 60 }
        return CLIReply.done("start", changed: changed, [
            "outcome": outcome,
            "mode": active.requestedMode.rawValue,
            "effectiveState": active.effectiveState.rawValue,
            "durationSeconds": durationSeconds,
            "capApplied": capApplied,
            "replacedSessionPseudonym": jsonString(replacedPseudonym),
            "savedMode": savedMode,
            "revision": revision,
            "closedLid": config.closedLidOptIn,
            "closedLidPermit": closedLidPermit().statusCode,
            "powerMode": config.powerMode.rawValue,
            "powerActuation": holdReconciler.leaseVerified(now: uptime()),
            "note": "Check camlid status: keepAwake.verified shows the lid-open hold, leaseVerified the closed-lid hold.",
        ])
    }

    // MARK: - camlid run admissions (ADR 0006)

    /// Admits one `camlid run` command. An Auto session starts when none runs, and the admitted command then counts as
    /// work, so the session stays protected until the command finishes.
    private func admitCommandRun(_ payload: Data) async throws -> Data {
        let request = try JSONDecoder().decode(AdmitCommandRequest.self, from: payload)
        try request.validate()
        guard !authorityUnavailable, !terminationFlowActive else { throw IPCError.unavailable }
        if session == nil {
            await startPreviewSession(mode: .auto, source: .cli)
            guard session != nil else {
                return try JSONEncoder().encode(commandRefusal(config.batteryEntryRefusal(health: currentHealth()) ?? "sessionNotStarted"))
            }
        }
        // The backend is verified before admission: the lid-open assertion must be held and read back.
        keepAwake.reconcile(wanted: true, now: uptime())
        do {
            let receipt = try commandAdmissions.admit(
                label: request.label, session: session, uid: getuid(), bootID: instanceID,
                generation: instanceGeneration, backendVerified: commandBackendVerified(),
                safetyClear: commandSafetyClear(), now: uptime())
            record(category: .enrollment, newState: sessionStateForRecord(), reasons: ["commandStarted"])
            refresh()
            let json = String(decoding: try JSONEncoder().encode(receipt), as: UTF8.self)
            return try JSONEncoder().encode(CLIResult(json: json, exitCode: 0))
        } catch let error as IPCError {
            guard case .policyDenied(let reason) = error else { throw error }
            return try JSONEncoder().encode(commandRefusal(reason))
        }
    }

    /// Renews an admission. A receipt whose session has ended, or whose safety stop latched, is refused with its reason.
    private func renewCommandRun(_ payload: Data) throws -> CLIResult {
        let request = try JSONDecoder().decode(RenewCommandRequest.self, from: payload)
        do {
            let next = try commandAdmissions.renew(
                request.receipt, session: session, uid: getuid(), bootID: instanceID, generation: instanceGeneration,
                backendVerified: commandBackendVerified(), safetyClear: commandSafetyClear(), now: uptime())
            return CLIResult(json: String(decoding: try JSONEncoder().encode(next), as: UTF8.self), exitCode: 0)
        } catch let error as IPCError {
            guard case .policyDenied(let reason) = error else { throw error }
            return commandRefusal(reason)
        }
    }

    /// A refused admission call. The reason travels in the reply, as `camlid start` replies do, not as a thrown error,
    /// because the wire keeps only the denial class.
    private func commandRefusal(_ reason: String) -> CLIResult {
        CLIResult(json: "{\"schemaVersion\":1,\"accepted\":false,\"reason\":\"\(reason)\"}", exitCode: 3)
    }

    /// Finishes an admission and records how the command ended. The session then winds down through grace.
    private func finishCommandRun(_ payload: Data) throws -> CLIResult {
        let request = try JSONDecoder().decode(FinishCommandRequest.self, from: payload)
        try commandAdmissions.finish(
            request.receipt, uid: getuid(), bootID: instanceID, generation: instanceGeneration, now: uptime())
        var reasons = ["commandFinished"]
        if let exitStatus = request.exitStatus { reasons.append("exitStatus:\(exitStatus)") }
        if let seconds = request.durationSeconds { reasons.append("durationSeconds:\(Int(seconds.rounded()))") }
        record(category: .enrollment, newState: sessionStateForRecord(), reasons: reasons)
        refresh()
        return CLIResult(json: "{\"schemaVersion\":1,\"accepted\":true}", exitCode: 0)
    }

    /// The backend a command needs: the lid-open assertion held and read back, or a verified closed-lid lease.
    private func commandBackendVerified() -> Bool {
        keepAwake.verified || holdReconciler.leaseVerified(now: uptime())
    }

    private func commandSafetyClear() -> Bool {
        !(session?.latchedSafetyStop ?? true)
    }

    /// An admitted command counts as work for an Auto session (ADR 0006). Expired admissions are dropped here.
    private func commandHoldReason(now: Double) -> String? {
        commandAdmissions.expire(now: now)
        return commandAdmissions.count > 0 ? "commandRunning" : nil
    }

    // MARK: - Config persistence (validated; never silently arms)

    private func requireControlAdmission(_ command: AllowlistedCommand) throws {
        if terminationFlowActive && ![.status, .doctor, .agentsList, .configGet, .logsExport].contains(command) {
            throw IPCError.policyDenied("applicationTerminating")
        }
        guard ![.event, .agentDiagnostic, .run].contains(command) else {
            throw IPCError.policyDenied("externalObservationOnly")
        }
    }

    @discardableResult
    private func persistConfig(_ candidate: Configuration) -> Bool {
        guard !authorityUnavailable, !terminationFlowActive, !hasPendingSettingsInstallation, revision < Int.max else { return false }
        let nextRevision = revision + 1
        let snapshot = PersistedSettings(schemaVersion: PersistedSettings.currentSchemaVersion, revision: nextRevision, configuration: candidate)
        do {
            try candidate.validate()
            try settingsWriter(JSONEncoder().encode(snapshot), configURL)
        } catch {
            refusalNotice = "Settings could not be saved. Last applied values retained."
            record(category: .configuration, newState: sessionStateForRecord(), reasons: ["configWriteFailed"])
            return false
        }
        acceptPersistedConfig(candidate, nextRevision: nextRevision)
        return true
    }

    private func acceptPersistedConfig(_ candidate: Configuration, nextRevision: Int) {
        let changedLogin = config.launchAtLogin != candidate.launchAtLogin
        let sourceChanged = config.orcaMetadataAllowed != candidate.orcaMetadataAllowed
        config = candidate; revision = nextRevision
        if sourceChanged {
            orcaMetadataEpoch = UUID()
            invalidateOrcaMetadata(issue: candidate.orcaMetadataAllowed ? "orcaMetadataNotObserved" : "orcaObservationDisabled")
            lastOrcaMetadataPoll = -Double.infinity
        }
        outcomeNotifications.configure(categories: candidate.notificationCategories ?? [])
        if changedLogin { loginItem.set(candidate.launchAtLogin) }
        if config.mode == .off, session != nil {
            record(category: .stateTransition, newState: .off, reasons: ["modeOff"]); sessionEndReason = "modeOff"; session = nil
        } else if var active = session, active.requestedMode != config.mode {
            sessionTimerMinutes = config.timedDurationMinutes == 0
                ? 0 : min(config.timedDurationMinutes, timerMaximumMinutes(now: uptime()))
            sessionSleepDelayMinutes = config.completionDelayMinutes
            if config.sessionDurationMinutes(for: config.mode) == nil {
                active.capDeadlineMonotonic = nil
            } else if active.capDeadlineMonotonic == nil {
                active.capDeadlineMonotonic = config.sessionDurationMinutes(for: config.mode)
                    .map { active.startedAtMonotonic + Double($0) * 60 }
            } else if config.mode == .timed, active.requestedMode != .timed,
                      let minutes = config.sessionDurationMinutes(for: .timed),
                      let deadline = active.capDeadlineMonotonic {
                active.capDeadlineMonotonic = min(deadline, active.startedAtMonotonic + Double(minutes) * 60)
            }
            active.requestedMode = config.mode; session = active
        }
        // Selection affects sleep policy only; passive observations stay visible.
    }

    private static func readPrivatePreferences(_ url: URL) -> Data? {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        defer { Darwin.close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(),
              (info.st_mode & S_IFMT) == S_IFREG, (info.st_mode & 0o077) == 0,
              info.st_size > 0, info.st_size <= 65_536 else { return nil }
        var data = Data(count: Int(info.st_size))
        let count = data.withUnsafeMutableBytes { buffer in
            Darwin.read(descriptor, buffer.baseAddress, buffer.count)
        }
        guard count == data.count else { return nil }
        return data
    }

    private func loadPersistedConfig() {
        var metadata = stat()
        let hasEntry = lstat(configURL.path, &metadata) == 0
        let missingEntry = !hasEntry && errno == ENOENT
        if !hasEntry && !missingEntry {
            refusalNotice = "Saved settings could not be inspected. Using safe defaults."; return
        }
        // lstat sees dangling symlinks too: an unreadable authoritative entry
        // must never silently resurrect an older UserDefaults configuration.
        if hasEntry || preferences.data(forKey: "CamLidConfigurationV2") != nil {
            let data = hasEntry ? Self.readPrivatePreferences(configURL) : preferences.data(forKey: "CamLidConfigurationV2")
            guard let data else {
                refusalNotice = "Saved settings could not be read. Using safe defaults."; return
            }
            guard let saved = PersistedSettings.validated(data) else {
                refusalNotice = "Saved settings were invalid, so CamLid uses safe defaults."
                return
            }
            config = saved.configuration; revision = saved.revision
            return
        }
        guard let data = preferences.data(forKey: Self.configKey) else { return }
        guard let decoded = try? JSONDecoder().decode(Configuration.self, from: data),
            (try? decoded.validate()) != nil else {
            refusalNotice = "Saved settings were invalid, so CamLid uses safe defaults."
            return
        }
        config = decoded
        revision = max(1, preferences.integer(forKey: "CamLidConfigRevision"))
    }

    // MARK: - History

    /// Spec 038 FR-007: Activity says when CamLid turned Low Power Mode on or off, or found it changed by someone else.
    /// A helper without the feature is named once per session while the setting is on (D5: reinstall to use it).
    func observeLowPower(_ reply: HoldReply) {
        guard let value = reply.lowPower else {
            if config.lowPowerWhileClosedEnabled, reply.accepted, let id = session?.id, lowPowerUpdateNotedSession != id {
                lowPowerUpdateNotedSession = id
                record(category: .configuration, newState: sessionStateForRecord(), reasons: ["lowPowerNeedsHelperUpdate"])
            }
            return
        }
        let before = helperLowPower ?? "off"
        helperLowPower = value
        let reason: String? = switch value {
        case "on": "lowPowerOn"
        case "off" where before == "on": "lowPowerOff"
        case "changedElsewhere": "lowPowerChangedElsewhere"
        case "unavailable": "lowPowerUnavailable"
        default: nil
        }
        guard value != before, let reason else { return }
        record(category: .configuration, newState: sessionStateForRecord(), reasons: [reason])
    }

    /// Spec 035 D2–D3: once per closing during a session that keeps the Mac awake, lock the screen unless it is locked
    /// already, then check that it reads locked within `LidLock.verifySeconds`. If not, the session stops as a safety stop
    /// and the Mac sleeps, which locks it.
    func driveLidLock(closedAwake: Bool, now: Double) {
        guard closedAwake, let id = session?.id else {
            lidLockDoneThisClosing = false
            lidLockDeadline = nil
            return
        }
        if let deadline = lidLockDeadline {
            if lidLock.isLocked() {
                lidLockDeadline = nil
                record(category: .configuration, newState: sessionStateForRecord(), reasons: ["lidCloseLocked"])
            } else if now >= deadline {
                lidLockDeadline = nil
                lidLockFailedSession = id
            }
            return
        }
        guard !lidLockDoneThisClosing else { return }
        lidLockDoneThisClosing = true
        guard !lidLock.isLocked() else { return }
        lidLock.lock()
        lidLockDeadline = now + LidLock.verifySeconds
    }

    /// The stop reason while this session's lock on lid close failed.
    var lidLockStopReasons: [String] {
        lidLockFailedSession != nil && lidLockFailedSession == session?.id ? ["lidLockFailed"] : []
    }

    /// Spec 035 D4: mutes the built-in speakers once per closing while the setting is on, and unmutes them when the lid
    /// opens, the session ends or the setting goes off, only if CamLid muted them and they are still muted. The device is
    /// journaled before it is muted, so a crash is put right at the next launch.
    func driveLidMute(closedAwake: Bool) {
        if !closedAwake { lidMuteJudgedOutput = nil }
        let owned = preferences.string(forKey: LidMute.ownedKey)
        let enabled = config.muteOnLidCloseEnabled
        guard owned != nil || (enabled && closedAwake) else { return }
        let output = owned == nil ? lidAudio.output() : nil
        if owned == nil {
            guard (output?.uid ?? "") != lidMuteJudgedOutput else { return }
            lidMuteJudgedOutput = output?.uid ?? ""
        }
        let action = LidMute.decide(enabled: enabled, closedAwake: closedAwake,
                                    externalDisplay: owned == nil ? lidAudio.externalDisplay() : nil,
                                    output: output, owned: owned, ownedStillMuted: owned.flatMap(lidAudio.isMuted))
        switch action {
        case .none:
            break
        case .mute(let uid):
            preferences.set(uid, forKey: LidMute.ownedKey)
            if lidAudio.setMuted(uid, true) {
                record(category: .configuration, newState: sessionStateForRecord(), reasons: ["lidCloseMuted"])
            } else {
                preferences.removeObject(forKey: LidMute.ownedKey)
                record(category: .configuration, newState: sessionStateForRecord(), reasons: ["lidMuteFailed"])
            }
        case .unmute(let uid):
            preferences.removeObject(forKey: LidMute.ownedKey)
            record(category: .configuration, newState: sessionStateForRecord(),
                   reasons: [lidAudio.setMuted(uid, false) ? "lidOpenUnmuted" : "lidUnmuteFailed"])
        case .release:
            preferences.removeObject(forKey: LidMute.ownedKey)
        }
    }

    func record(category: ActivityCategory, newState: EffectiveState, reasons: [String],
                summary: SessionSummary? = nil, sessionID: String? = nil) {
        // A duplicate UI owns neither the control authority nor shared history.
        guard !authorityUnavailable, !terminationConfirmed else { return }
        guard let transition = try? StoredTransition(
            sessionID: sessionID ?? session?.id,
            stateRevision: (session?.stateRevision ?? 0),
            category: category, previousState: lastReportedState, newState: newState,
            reasonCodes: reasons,
            healthSummary: latestHealth.map(HealthSummary.from) ?? .unknown,
            summary: summary)
        else { return }
        if terminationHistorySealed {
            // Preserve transitions on Keep Open. Normal quit never claims a
            // complete drain while any deferred transition remains.
            if terminationDeferredHistory.count < AsyncHistoryRecorder.maximumOutstandingOperations {
                terminationDeferredHistory.append(transition)
            } else if omittedHistoryRecords < Int.max { omittedHistoryRecords += 1 }
            return
        }
        if !history.record(transition), omittedHistoryRecords < Int.max { omittedHistoryRecords += 1 }
        let alertCategory: NotificationCategory? = category == .safetyStop ? .safety
            : newState == .recoveryRequired ? .restoration
            : newState == .ready && reasons.contains("graceExpired") ? .completion : nil
        if let alertCategory {
            let reason = reasons.first ?? "stateChanged"
            let message = switch alertCategory {
            case .safety: AlertText.safetyStop(reason: reason)
            case .restoration: AlertText.recovery(reason: reason)
            default: AlertText.sessionFinished(agents: sessionTally?.agents ?? [])
            }
            outcomeNotifications.emit(category: alertCategory, session: session?.id ?? "app", event: transition.id.uuidString,
                reason: reason, now: uptime(), message: message)
        }
    }

    /// Spec 036 D1: a warning is recorded in Activity and sent like any notification, once per session.
    private func giveWarnings(_ active: ProtectionSession, health: HealthSnapshot, now: Double) {
        let timed = active.requestedMode == .timed || active.requestedMode == .manual
        let left = timed ? active.capDeadlineMonotonic.map { $0 - now } : nil
        for warning in sessionWarnings.check(sessionID: active.id, timerMinutes: timed ? sessionTimerMinutes : nil, secondsLeft: left,
                                             health: health, floorPercent: config.batteryFloorPercent) {
            record(category: .stateTransition, newState: active.effectiveState, reasons: [warning.rawValue])
            outcomeNotifications.emit(category: .warning, session: active.id, event: warning.rawValue, reason: warning.rawValue, now: now,
                message: AlertText.warning(warning, health: health, floorPercent: config.batteryFloorPercent,
                                           minutesLeft: left.map { Int(($0 / 60).rounded(.up)) }))
        }
    }
}

/// Why a session cannot start now. The Dashboard shows `notice` (nil where it stays silent), and the CLI reports `reason`.
enum StartBlock: Equatable {
    case appUnavailable, applicationTerminating, modeOff, closedLidNotPermitted, alreadyRunning
    /// The power reading refuses a start. The value is `Configuration.batteryEntryRefusal`'s reason.
    case battery(String)

    var reason: String {
        switch self {
        case .appUnavailable: return "appUnavailable"
        case .applicationTerminating: return "applicationTerminating"
        case .modeOff: return "modeOff"
        case .closedLidNotPermitted: return "closedLidNotPermitted"
        case .alreadyRunning: return "sessionAlreadyActive"
        case .battery(let reason): return reason
        }
    }

    var notice: String? {
        switch self {
        case .appUnavailable, .applicationTerminating, .alreadyRunning: return nil
        case .modeOff: return "Choose a mode before starting."
        case .closedLidNotPermitted: return "Closed lid isn’t available yet. Settings › Closed Lid shows what is missing."
        case .battery(let reason):
            switch reason {
            case "batteryEntryLow": return "Battery is below the start level. Connect the charger or check the entry level in Safety settings."
            case "batteryUnknown": return "Battery reading is unavailable. Connect the charger or retry after readings recover."
            case "notCharging": return "Connect the charger, or turn off Require charger and enable Allow battery sessions in Safety settings."
            default: return "Power source is unavailable. Retry after readings recover."
            }
        }
    }

    /// The reason Activity records for this refusal, or nil when the refusal is not recorded.
    var recordedReason: String? {
        switch self {
        case .closedLidNotPermitted: return "backendUnverified"
        case .battery(let reason): return reason
        default: return nil
        }
    }
}

/// Why a running session's timer or sleep delay did not change. The raw value is the CLI's refusal reason.
enum SessionAdjustFailure: String, Error, Equatable {
    case appUnavailable, applicationTerminating, settingsPending, revisionConflict
    case noTimedSession, noAutoSession, invalidDuration
}

/// A timer change. `minutes` is what the session now runs (0 is Infinite); `capApplied` says a safety limit shortened it.
struct TimerAdjust: Equatable {
    let minutes: Int
    let changed: Bool
    let capApplied: Bool
    let notice: String?
}

struct SleepAdjust: Equatable {
    let minutes: Int
    let changed: Bool
}

private func uncheckedDefaultConfig() -> Configuration {
    // try? Configuration() cannot fail (defaults are valid); this is unreachable.
    // swiftlint:disable:next force_try
    try! Configuration()
}

private final class ControlReplyBox: @unchecked Sendable {
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private let timeout: Double
    init(timeout: Double = 0.9) { self.timeout = timeout }
    private var result: Result<Data, any Error>?
    func finish(_ result: Result<Data, any Error>) {
        lock.lock(); self.result = result; lock.unlock(); ready.signal()
    }
    func wait() throws -> Data {
        guard ready.wait(timeout: .now() + timeout) == .success else { throw IPCError.unavailable }
        lock.lock(); defer { lock.unlock() }
        guard let result else { throw IPCError.unavailable }
        return try result.get()
    }
}

// Explicit session edits; routine policy evaluation never renews a deadline.
extension ProtectionSession {
    mutating func restartTimer(minutes: Int, maximumMinutes: Int, now: Double) -> Int? {
        guard requestedMode == .timed || requestedMode == .manual,
              !latchedSafetyStop, effectiveState != .expired,
              capDeadlineMonotonic.map({ now < $0 }) ?? true,
              TimerRules.isTimer(minutes) else { return nil }
        let duration = minutes == 0 ? 0 : min(minutes, maximumMinutes)
        capDeadlineMonotonic = duration == 0 ? nil : now + Double(duration) * 60
        return duration
    }

    mutating func changeSleepDelay(minutes: Int, previousMinutes: Int) -> Bool {
        guard requestedMode == .auto, !latchedSafetyStop, effectiveState != .expired,
              TimerRules.sleepDelay.contains(minutes) else { return false }
        if let deadline = graceDeadlineMonotonic {
            // Keep measuring from completion when editing during grace.
            graceDeadlineMonotonic = deadline - Double(previousMinutes) * 60 + Double(minutes) * 60
        }
        return true
    }
}
