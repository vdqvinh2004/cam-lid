import Testing
import AppKit
import CamLidCore
@testable import CamLidApp

/// The catalog is the single list of agents. These tests keep it from detecting an agent that never keeps the Mac awake
/// (the Antigravity bug), or naming one process as another agent.
struct AgentCatalogCoverageTests {
    @Test func everyProviderWithProcessNamesIsObservedUnlessPresenceOnly() {
        #expect(AgentProviderCatalog.presenceOnly == ["orca", "cursor"])
        for info in AgentProviderCatalog.providers where !info.processNames.isEmpty {
            let observed = AppCoordinator.activityProviders.contains(info.id)
            #expect(observed == !AgentProviderCatalog.presenceOnly.contains(info.id), "\(info.id) observed=\(observed)")
            for name in info.processNames {
                #expect(AppCoordinator.activityProviderByName[name] == (observed ? info.id : nil))
            }
        }
    }

    /// A user may select every agent: the catalog must fit the enrollment bound, with room left.
    @Test func theWholeCatalogCanBeSelectedAtOnce() throws {
        #expect(AgentProviderCatalog.providers.count < PolicyLimits.maxEnrolledAgents)
        #expect(throws: Never.self) { try Configuration(adapterEnrollment: AgentProviderCatalog.ids) }
    }

    @Test func noProcessNameBelongsToTwoProviders() {
        var owner: [String: String] = [:]
        for info in AgentProviderCatalog.providers {
            for name in info.processNames {
                #expect(owner.updateValue(info.id, forKey: name) == nil, "\(name) is listed twice")
            }
        }
    }

    /// Discovery takes the first pattern a name contains, so a name that holds another (`copilot` holds `pi`,
    /// `cursor-agent` holds `cursor`) must resolve to its own provider.
    @Test func discoveryResolvesEveryProcessNameToItsOwnProvider() throws {
        func provider(of name: String) throws -> String? {
            let record = try ProcessRecord(identity: ProcessIdentity(pid: 4242, startTime: 1),
                executableName: name, lastSeenMonotonic: 1)
            return ProcessDiscovery(provider: InMemoryProcessList(records: [record]),
                patterns: AgentProviderCatalog.processPatterns, maxFallbackEntries: 20).discover().first?.provider
        }
        #expect(try provider(of: "copilot") == "copilot-cli")
        #expect(try provider(of: "cursor-agent") == "cursor-cli")
        #expect(try provider(of: "cursor") == "cursor")
        for info in AgentProviderCatalog.providers {
            for name in info.processNames { #expect(try provider(of: name) == info.id, "\(name)") }
        }
    }

    /// Cursor CLI is `node` started with argv[0] `agent`, from `…/cursor-agent/versions/<version>/`.
    @Test func cursorCLIIsRecognisedByItsBundledNodePath() {
        #expect(NativeProcessList.bundledAgentName(path: "/Users/x/.local/share/cursor-agent/versions/2026.11.22-e9042b2/node") == "cursor-agent")
        #expect(NativeProcessList.bundledAgentName(path: "/usr/local/bin/node") == nil)
        #expect(NativeProcessList.executableNames.contains("cursor-agent"))
        #expect(NativeProcessList.agent(fromArguments: ["/Users/x/.local/bin/agent", "--disable-sigusr1"]) == nil)
        #expect(NativeProcessList.agent(fromArguments: ["node", "/Users/x/.nvm/versions/node/v24/bin/qwen"]) == "qwen")
    }

    @Test func everySymbolExistsOnTheSupportedMacOS() {
        for info in AgentProviderCatalog.providers {
            guard let symbol = info.symbolName else { continue }
            #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "\(info.id): \(symbol)")
        }
    }

    /// `npm install -g` agents land in the active Node's bin, which a launchd-started app does not have on PATH.
    @Test func nodeAgentsUnderNvmAreFoundWithoutAShellPath() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bin = home.appendingPathComponent(".nvm/versions/node/v24.0.0/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        for name in ["gemini", "qwen"] {
            let url = bin.appendingPathComponent(name)
            try Data("#!/bin/sh\nexit 99\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        let directories = AgentCLIInstallation.searchDirectories(home: home.path, environmentPath: "/usr/bin:/bin")
        let snapshot = AgentCLIInstallation.snapshot(directories: directories, orcaExecutable: "/missing/orca",
            applicationDetector: { _ in false })
        #expect(snapshot.cliDetected.isSuperset(of: ["gemini-cli", "qwen-code"]))
    }

    /// The kernel keeps 16 characters of a process name, so a longer prefix could never match.
    @Test func editorHostPrefixesAreLowercaseAndFitTheKernelName() {
        for host in AgentProviderCatalog.ideHosts {
            #expect(host.prefix == host.prefix.lowercased() && host.prefix.count <= 16, "\(host.prefix)")
        }
        #expect(AgentProviderCatalog.ideHostProviderIDs.isSuperset(of: ["vscode", "cursor", "windsurf", "kiro", "antigravity"]))
    }

    /// The per-poll indexes are built once; they must stay exactly what the provider list gives, in the same order, with
    /// longest names first (ties in catalog order) so a name holding another still resolves to its own provider.
    @Test func storedIndexesMatchAFreshDerivationFromTheProviders() {
        let providers = AgentProviderCatalog.providers
        let patterns = providers.flatMap { info in info.processNames.map { ($0, info.id) } }
        let expectedPatterns = patterns.enumerated()
            .sorted { $0.element.0.count != $1.element.0.count ? $0.element.0.count > $1.element.0.count : $0.offset < $1.offset }
            .map { "\($0.element.0)=\($0.element.1)" }
        #expect(AgentProviderCatalog.processPatterns.map { "\($0.executableContains)=\($0.provider)" } == expectedPatterns)
        let hosts = providers.flatMap { info in info.ideHostPrefixes.map { ($0, info.id) } }
        let expectedHosts = hosts.enumerated()
            .sorted { $0.element.0.count != $1.element.0.count ? $0.element.0.count > $1.element.0.count : $0.offset < $1.offset }
            .map { "\($0.element.0)=\($0.element.1)" }
        #expect(AgentProviderCatalog.ideHosts.map { "\($0.prefix)=\($0.provider)" } == expectedHosts)
        #expect(AgentProviderCatalog.editorCPUHosts == providers.flatMap { info in
            info.editorRootNames.map {
                EditorCPUHost(root: $0, helperPrefixes: info.ideHostPrefixes, provider: info.id, threshold: info.editorBusyThreshold)
            }
        })
        #expect(AgentProviderCatalog.localModelProviderIDs == Set(providers.filter(\.localModel).map(\.id)))
        #expect(AgentProviderCatalog.ideHostProviderIDs == Set(providers.filter { !$0.ideHostPrefixes.isEmpty }.map(\.id)))
        #expect(AgentProviderCatalog.stopButtonProviderIDs == Set(providers.filter { !$0.editorCancelLabelPrefixes.isEmpty }.map(\.id)))
        // The stored list is the default host list: synthetic helper names still resolve to their editor.
        #expect(AgentProviderCatalog.ideProvider(forAncestors: ["devin helper (re"]) == "windsurf")
        #expect(AgentProviderCatalog.ideProvider(forAncestors: ["antigravity help"]) == "antigravity")
    }

    /// Seen on a real VS Code 1.148 install: the Claude Code extension's `claude` and VS Code's own `copilot-runtime`
    /// have no terminal and sit under `Code Helper (Plugin)`.
    @Test func anAgentUnderAnEditorHelperBelongsToThatEditor() {
        func editor(_ names: [String]) -> String? { AgentProviderCatalog.ideProvider(forAncestors: names) }
        #expect(editor(["code helper (plu", "code"]) == "vscode")
        #expect(editor(["code helper (plugin)", "code"]) == "vscode")
        #expect(editor(["code - insiders"]) == "vscode")
        #expect(editor(["cursor helper (p", "cursor"]) == "cursor")
        #expect(editor(["windsurf helper (plugin)"]) == "windsurf")
        #expect(editor(["devin helper (plug", "devin"]) == "windsurf")   // Windsurf, renamed Devin
        #expect(editor(["kiro helper (plug", "kiro"]) == "kiro")
        #expect(editor(["zsh", "login", "ghostty"]) == nil)
        #expect(editor(["orca-provider-ex"]) == nil)
    }

    /// The Claude Code extension at work: the working task is the editor's, so the Dashboard shows the VS Code chip and
    /// the Claude chip is not touched.
    @Test @MainActor func anEditorsAgentAtWorkIsTheEditorsTaskAndNotTheAgents() {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        func claude(_ cpu: Double) -> AgentActivityProcess {
            AgentActivityProcess(provider: "claude", pid: 4242, startTime: 1_700_000_000, cpuSeconds: cpu, underIDE: "vscode")
        }
        let t = ContinuousTime.now
        app.receiveActivity([claude(0)], at: t - 10)
        app.receiveActivity([claude(5)], at: t - 5)
        app.receiveActivity([claude(10)], at: t)
        #expect(app.sleepRelevantTasksForTesting(provider: "vscode").contains { $0.state == .working })
        #expect(app.sleepRelevantTasksForTesting(provider: "claude").isEmpty)
    }

    /// An editor's agent panel has no process of its own, so the editor's CPU is the signal. It is judged against the
    /// editor's own threshold: 0.06 of a core is above the shared 0.03 but is only an editor going about its day.
    @Test @MainActor func anEditorsOwnCPUIsJudgedAgainstItsOwnThreshold() {
        func state(growthPerSecond: Double) -> [TaskState] {
            let fixture = QARefinementSupport(); defer { fixture.cleanup() }
            let app = fixture.makeCoordinator()
            func editor(_ cpu: Double) -> AgentActivityProcess {
                AgentActivityProcess(provider: "vscode", pid: 777, startTime: 1_700_000_000, cpuSeconds: cpu, threshold: 0.10)
            }
            let t = ContinuousTime.now
            app.receiveActivity([editor(0)], at: t - 10)
            app.receiveActivity([editor(growthPerSecond * 5)], at: t - 5)
            app.receiveActivity([editor(growthPerSecond * 10)], at: t)
            return app.sleepRelevantTasksForTesting(provider: "vscode").map(\.state)
        }
        #expect(!state(growthPerSecond: 0.06).contains(.working))
        #expect(state(growthPerSecond: 0.20).contains(.working))
    }

    @Test func everyEditorWhoseOwnCPUIsSampledHasItsHelpersAndAThresholdAboveTheSharedOne() {
        let hosts = AgentProviderCatalog.editorCPUHosts
        #expect(Set(hosts.map(\.provider)).isSuperset(of: ["vscode", "cursor", "windsurf", "kiro", "zed"]))
        for host in hosts {
            // Zed is a single native process and has no helpers.
            #expect(host.root == host.root.lowercased() && (!host.helperPrefixes.isEmpty || host.root == "zed"), "\(host.root)")
            #expect(host.threshold > AgentActivityClassifier.busyCPUFraction, "\(host.root)")
        }
    }

    /// VS Code 1.148: the chat's button reads `Cancel (⌃Escape)` while Copilot answers; nothing else matches.
    @Test func onlyTheChatsCancelButtonCountsAsAnswering() {
        let labels = AgentProviderCatalog.info(for: "vscode")?.editorCancelLabelPrefixes ?? []
        #expect(AgentProviderCatalog.stopButtonProviderIDs == ["vscode"] && !labels.isEmpty)
        #expect(EditorChatReader.isCancelButton(role: "AXButton", description: "Cancel (⌃Escape)", labelPrefixes: labels))
        #expect(!EditorChatReader.isCancelButton(role: "AXButton", description: "Send to Agent (Enter)", labelPrefixes: labels))
        #expect(!EditorChatReader.isCancelButton(role: "AXCheckBox", description: "Cancel (⌃Escape)", labelPrefixes: labels))
        #expect(!EditorChatReader.isCancelButton(role: "AXButton", description: "Cancel", labelPrefixes: labels))
        #expect(!EditorChatReader.isCancelButton(role: "AXButton", description: nil, labelPrefixes: labels))
        // Outside the real app (this test host) the reader never looks at another app.
        #expect(!EditorChatReader.chatBusy(pid: getpid(), labelPrefixes: labels))
    }

    /// The Cancel button is there while the editor waits on the network, when its CPU is nearly nothing.
    @Test @MainActor func aVisibleCancelButtonIsWorkingWhateverTheCPUSays() {
        func tasks(uiBusy: Bool) -> [TaskState] {
            let fixture = QARefinementSupport(); defer { fixture.cleanup() }
            let app = fixture.makeCoordinator()
            let t = ContinuousTime.now
            for (offset, cpu) in [(10.0, 0.0), (5.0, 0.01), (0.0, 0.02)] {
                var editor = AgentActivityProcess(provider: "vscode", pid: 888, startTime: 1_700_000_000, cpuSeconds: cpu, threshold: 0.10)
                editor.uiBusy = uiBusy
                app.receiveActivity([editor], at: t - offset)
            }
            return app.sleepRelevantTasksForTesting(provider: "vscode").map(\.state)
        }
        #expect(tasks(uiBusy: true).contains(.working))
        #expect(!tasks(uiBusy: false).contains(.working))
    }

    @Test func anEditorsAgentsAreCountedUnderTheEditorAndOrcaKeepsItsOwn() {
        #expect(AppCoordinator.processCount(for: "vscode", candidateProviders: ["claude"], orcaRunAgents: 2,
            ideRunAgents: ["vscode": 3]) == 3)
        #expect(AppCoordinator.processCount(for: "claude", candidateProviders: ["claude"], orcaRunAgents: 2,
            ideRunAgents: ["vscode": 3]) == 1)
        #expect(AppCoordinator.processCount(for: "orca", candidateProviders: [], orcaRunAgents: 2,
            ideRunAgents: ["vscode": 3]) == 2)
        let process = AgentActivityProcess(provider: "claude", pid: 1, startTime: 1, cpuSeconds: 1, underIDE: "vscode")
        #expect(process.reportedProvider == "vscode")
        var orca = process; orca.underOrca = true
        #expect(orca.reportedProvider == "orca")
    }

    /// An editor with no process of its own to match (Zed) still has itself running: the status shows 1, not 0.
    @Test @MainActor func aRunningEditorCountsAsOneProcess() {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        app.receiveProcessSnapshot([], complete: true, observedAt: ContinuousTime.now)
        app.receiveActivity([AgentActivityProcess(provider: "zed", pid: 55, startTime: 1_700_000_000, cpuSeconds: 1, threshold: 0.15)],
                            at: ContinuousTime.now)
        #expect(app.badgeStates().first { $0.provider == "zed" }?.processCount == 1)
        #expect(app.badgeStates().first { $0.provider == "cursor" }?.processCount == 0)
    }
}
