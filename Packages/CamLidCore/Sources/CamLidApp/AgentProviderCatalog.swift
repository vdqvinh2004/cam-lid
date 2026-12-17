import Foundation
import CamLidCore

/// One supported agent product and the local signals that can identify it.
/// Detection deliberately says nothing about task state or completion.
struct AgentProviderInfo: Sendable, Equatable {
    let id: String
    let title: String
    /// Executable basenames found on PATH.
    let cliNames: [String]
    /// Executable basenames observed in the bounded process scan.
    let processNames: [String]
    /// Installed macOS application bundle identifiers.
    let applicationBundleIDs: [String]
    let assetName: String?
    let symbolName: String?
    let monogram: String?
    /// For an editor: lowercase name prefixes of its helper processes (the extension host…), at most 16 characters
    /// because the kernel keeps 16. An agent process without a terminal under one is the editor's own agent (the Claude
    /// Code and Codex extensions start their CLI that way) and is counted under this provider, not its own.
    var ideHostPrefixes: [String] = []
    /// For an editor whose agent panels have no process of their own (Copilot Chat, Cursor's agent): the lowercase names of
    /// its application process. Its own CPU (application and helpers) is then sampled as the editor's activity, an estimate
    /// that also rises while the editor does other work, judged against `editorBusyThreshold`.
    var editorRootNames: [String] = []
    var editorBusyThreshold = 0.15
    /// For an editor whose chat shows a Cancel button only while an answer is being written: the start of that button's
    /// Accessibility description. Read with the Accessibility permission, for a selected editor only; where it is found the
    /// editor is working whatever its CPU says, and where it is not the CPU estimate stands.
    var editorCancelLabelPrefixes: [String] = []
    /// A local model server (spec 037 D4): it runs as a service with no terminal and stays running while idle, so it is
    /// sampled without a terminal and judged by GPU time as well as CPU.
    var localModel = false

    var supportsDetection: Bool {
        !cliNames.isEmpty || !processNames.isEmpty || !applicationBundleIDs.isEmpty
    }
}

/// One editor application whose own CPU is sampled as activity.
struct EditorCPUHost: Sendable, Equatable {
    let root: String
    let helperPrefixes: [String]
    let provider: String
    let threshold: Double
}

/// Provider identity and detection metadata live in one place so Settings,
/// onboarding, process discovery, and CLI/application checks stay aligned.
enum AgentProviderCatalog {
    static let providers: [AgentProviderInfo] = [
        AgentProviderInfo(
            id: "orca", title: "Orca",
            cliNames: ["orca", "orca-cli"], processNames: ["orca"],
            applicationBundleIDs: [], assetName: "agent-orca", symbolName: nil, monogram: nil),
        AgentProviderInfo(
            id: "codex", title: "Codex",
            cliNames: ["codex"], processNames: ["codex"],
            applicationBundleIDs: ["com.openai.codex"],
            assetName: "agent-codex", symbolName: nil, monogram: nil),
        AgentProviderInfo(
            id: "opencode", title: "OpenCode",
            cliNames: ["opencode"], processNames: ["opencode"],
            applicationBundleIDs: [], assetName: nil, symbolName: nil, monogram: nil),
        AgentProviderInfo(
            // Observed from outside only (ADR 0002); no bundled artwork, so a neutral symbol.
            id: "claude", title: "Claude Code",
            cliNames: ["claude"], processNames: ["claude"],
            applicationBundleIDs: [], assetName: "agent-claude", symbolName: nil, monogram: nil),
        AgentProviderInfo(
            id: "freebuff", title: "Freebuff",
            cliNames: ["freebuff"], processNames: ["freebuff"],
            applicationBundleIDs: [], assetName: "agent-freebuff", symbolName: "bolt.fill", monogram: nil),
        AgentProviderInfo(
            id: "pi", title: "Pi",
            cliNames: ["pi"], processNames: ["pi"],
            applicationBundleIDs: [], assetName: "agent-pi", symbolName: nil, monogram: "π"),
        AgentProviderInfo(
            id: "copilot-cli", title: "GitHub Copilot CLI",
            cliNames: ["copilot"], processNames: ["copilot"],
            applicationBundleIDs: [], assetName: "agent-copilot-cli", symbolName: "paperplane.fill", monogram: nil),
        AgentProviderInfo(
            // The editor itself. Seen under Code Helper (Plugin) on a real install: VS Code's built-in Copilot runs as the
            // headless `copilot-runtime`, and the Claude Code extension starts its bundled `claude` the same way.
            id: "vscode", title: "VS Code",
            cliNames: [], processNames: ["copilot-runtime"],
            applicationBundleIDs: ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"],
            assetName: "agent-vscode", symbolName: "chevron.left.forwardslash.chevron.right", monogram: nil,
            // Measured on VS Code 1.148 (2026-11-28): idle 0.00–0.01 of a core, 0.19–0.53 while Copilot Chat streams.
            ideHostPrefixes: ["code helper", "code - insiders"],
            editorRootNames: ["code", "code - insiders"], editorBusyThreshold: 0.10,
            // Seen on VS Code 1.148 (English): the chat's button reads `Cancel (⌃Escape)` while Copilot answers, and the Send
            // control `Send to Agent (Enter)…` when it is idle. Other languages and the forks are not checked.
            editorCancelLabelPrefixes: ["Cancel ("]),
        AgentProviderInfo(
            // The Kiro editor (bundle dev.kiro.desktop, helpers `Kiro Helper …`); the CLI is `kiro-cli`.
            id: "kiro", title: "Kiro",
            cliNames: [], processNames: [],
            applicationBundleIDs: ["dev.kiro.desktop"],
            assetName: "agent-kiro", symbolName: "terminal.fill", monogram: nil,
            // Kiro 1.5: idle 0.00; an answer showed only a few seconds at 0.07–0.29, so it sits close to the threshold and the 45 s
            // quiet hold carries the state between peaks.
            ideHostPrefixes: ["kiro helper"],
            editorRootNames: ["kiro"], editorBusyThreshold: 0.10),
        AgentProviderInfo(
            // Zed 1.30 is one native process (`zed`, plus a `zed --crash-handler` child), so there are no helpers. Its agent
            // runs inside it: a ChatGPT-subscription answer took it from 0.00 to 0.28–0.39 of a core for the whole answer.
            id: "zed", title: "Zed",
            cliNames: [], processNames: [],
            applicationBundleIDs: ["dev.zed.Zed"],
            assetName: "agent-zed", symbolName: "terminal.fill", monogram: "Z",
            editorRootNames: ["zed"], editorBusyThreshold: 0.15),
        AgentProviderInfo(
            id: "antigravity", title: "Antigravity",
            cliNames: ["agy"], processNames: ["agy"],
            applicationBundleIDs: ["com.google.antigravity", "com.google.antigravity-ide"],
            assetName: "agent-antigravity", symbolName: "sparkles", monogram: nil,
            ideHostPrefixes: ["antigravity"]),
        AgentProviderInfo(
            // The IDE app only: its own CPU would read as work, so it is detected but never observed (`presenceOnly`).
            id: "cursor", title: "Cursor",
            cliNames: [], processNames: ["cursor"],
            applicationBundleIDs: ["com.todesktop.230313mzl4w4u92"],
            assetName: "agent-cursor", symbolName: "cursorarrow.rays", monogram: nil,
            // Cursor 3.32: idle 0.01–0.09, mean 0.15 and peaks to 0.79 in the Agents window, so a higher threshold.
            ideHostPrefixes: ["cursor helper"],
            editorRootNames: ["cursor"], editorBusyThreshold: 0.15),
        AgentProviderInfo(
            // `agent` / `cursor-agent` is a launcher that runs its bundled `node` with argv[0] set to the symlink name, so
            // the process is found by its path (`NativeProcessList.bundledAgentName`), under the name `cursor-agent`.
            id: "cursor-cli", title: "Cursor CLI",
            cliNames: ["cursor-agent"], processNames: ["cursor-agent"],
            applicationBundleIDs: [], assetName: "agent-cursor", symbolName: "cursorarrow.rays", monogram: nil),
        AgentProviderInfo(
            id: "windsurf", title: "Windsurf / Devin",
            cliNames: [], processNames: [], applicationBundleIDs: ["com.exafunction.windsurf"],
            assetName: "agent-windsurf", symbolName: "wind", monogram: nil,
            // Windsurf is now sold as Devin: the app is Devin.app (same bundle id) and its helpers are `Devin Helper …`.
            // Devin 3.14: the helpers idle at 0.02–0.04; a local-agent answer (SWE-2 Flash) took the app and helpers to 0.35–0.79 while
            // its `devin acp` processes stayed near 0.00, so the editor's own CPU is the signal.
            ideHostPrefixes: ["windsurf helper", "devin helper"],
            editorRootNames: ["devin", "windsurf"], editorBusyThreshold: 0.15),
        AgentProviderInfo(
            id: "aider", title: "Aider",
            cliNames: ["aider"], processNames: ["aider"],
            applicationBundleIDs: [], assetName: "agent-aider", symbolName: "hammer.fill", monogram: nil),
        AgentProviderInfo(
            id: "gemini-cli", title: "Gemini CLI",
            cliNames: ["gemini"], processNames: ["gemini"],
            applicationBundleIDs: [], assetName: "agent-gemini-cli", symbolName: "diamond.fill", monogram: nil),
        AgentProviderInfo(
            // The Cline command-line agent; the editor extension has no process of its own and stays unobserved.
            id: "cline", title: "Cline",
            cliNames: ["cline"], processNames: ["cline"], applicationBundleIDs: [],
            assetName: "agent-cline", symbolName: "c.circle.fill", monogram: nil),
        AgentProviderInfo(
            id: "roo-code", title: "Roo Code",
            cliNames: [], processNames: [], applicationBundleIDs: [],
            assetName: "agent-roocode", symbolName: "r.circle.fill", monogram: nil),
        AgentProviderInfo(
            id: "amp", title: "Amp",
            cliNames: ["amp"], processNames: ["amp"],
            applicationBundleIDs: [], assetName: "agent-amp", symbolName: "bolt.circle.fill", monogram: nil),
        AgentProviderInfo(
            id: "goose", title: "Goose",
            cliNames: ["goose"], processNames: ["goose"],
            applicationBundleIDs: [], assetName: "agent-goose", symbolName: "bird.fill", monogram: nil),
        // Command-line agents added with their executable names taken from each product's own install (npm `bin`,
        // release asset or installer). No bundled artwork: they use a neutral symbol. Their CPU threshold is the shared
        // one and has not been measured.
        AgentProviderInfo(
            id: "qwen-code", title: "Qwen Code",
            cliNames: ["qwen"], processNames: ["qwen"],
            applicationBundleIDs: [], assetName: "agent-qwen-code", symbolName: "terminal.fill", monogram: nil),
        AgentProviderInfo(
            id: "kiro-cli", title: "Kiro CLI",
            cliNames: ["kiro-cli"], processNames: ["kiro-cli", "kiro-cli-chat"],
            applicationBundleIDs: [], assetName: "agent-kiro", symbolName: "terminal.fill", monogram: nil),
        AgentProviderInfo(
            id: "droid", title: "Droid",
            cliNames: ["droid"], processNames: ["droid"],
            applicationBundleIDs: [], assetName: "agent-droid", symbolName: "terminal.fill", monogram: nil),
        AgentProviderInfo(
            id: "crush", title: "Crush",
            cliNames: ["crush"], processNames: ["crush"],
            applicationBundleIDs: [], assetName: "agent-crush", symbolName: "terminal.fill", monogram: nil),
        AgentProviderInfo(
            id: "auggie", title: "Auggie",
            cliNames: ["auggie"], processNames: ["auggie"],
            applicationBundleIDs: [], assetName: "agent-auggie", symbolName: "terminal.fill", monogram: nil),
        AgentProviderInfo(
            id: "continue-cli", title: "Continue CLI",
            cliNames: ["cn"], processNames: ["cn"],
            applicationBundleIDs: [], assetName: "agent-continue-cli", symbolName: "terminal.fill", monogram: nil),
        AgentProviderInfo(
            id: "kilo", title: "Kilo Code CLI",
            cliNames: ["kilo", "kilocode"], processNames: ["kilo", "kilocode"],
            applicationBundleIDs: [], assetName: "agent-kilo", symbolName: "terminal.fill", monogram: nil),
        AgentProviderInfo(
            id: "openhands", title: "OpenHands",
            cliNames: ["openhands"], processNames: ["openhands"],
            applicationBundleIDs: [], assetName: "agent-openhands", symbolName: "terminal.fill", monogram: nil),
        AgentProviderInfo(
            id: "vibe", title: "Mistral Vibe",
            cliNames: ["vibe"], processNames: ["vibe"],
            applicationBundleIDs: [], assetName: "agent-vibe", symbolName: "terminal.fill", monogram: nil),
        AgentProviderInfo(
            id: "codebuff", title: "Codebuff",
            cliNames: ["codebuff"], processNames: ["codebuff", "cb"],
            applicationBundleIDs: [], assetName: "agent-codebuff", symbolName: "terminal.fill", monogram: nil),
        // Local model servers (spec 037 D4), measured 2026-12-03 with Ollama 0.40.19: the model runs in a `llama-server`
        // child that used 0.94–0.97 of the GPU while generating and exactly 0 while idle with the model loaded.
        AgentProviderInfo(
            id: "ollama", title: "Ollama",
            cliNames: ["ollama"], processNames: ["ollama"],
            applicationBundleIDs: ["com.electron.ollama"], assetName: nil, symbolName: "cpu", monogram: nil, localModel: true),
        AgentProviderInfo(
            // shortcut: not measured on a real install (the threshold is Ollama's); process name and bundle ID from
            // LM Studio's documentation. Measure on a live install before relying on it.
            id: "lm-studio", title: "LM Studio",
            cliNames: ["lms"], processNames: ["lm studio"],
            applicationBundleIDs: ["ai.elementlabs.lmstudio"], assetName: nil, symbolName: "cpu", monogram: nil, localModel: true),
        AgentProviderInfo(
            // llama.cpp's own server; one started by Ollama or LM Studio counts under them, not here.
            id: "llama-cpp", title: "llama.cpp server",
            cliNames: ["llama-server"], processNames: ["llama-server"],
            applicationBundleIDs: [], assetName: nil, symbolName: "cpu", monogram: nil, localModel: true)
    ]

    static let byID: [String: AgentProviderInfo] = Dictionary(
        uniqueKeysWithValues: providers.map { ($0.id, $0) })

    static var ids: [String] { providers.map(\.id) }
    static var supportedIDs: Set<String> { Set(providers.filter(\.supportsDetection).map(\.id)) }
    static var processNames: Set<String> { Set(providers.flatMap(\.processNames)) }

    /// Providers that are detected but whose processes are never sampled for CPU: Orca has its own pipeline, and the Cursor
    /// IDE's own CPU would read as work. Every other provider with a process name is observed, so a name listed here
    /// can no longer be detected without also keeping the Mac awake.
    static let presenceOnly: Set<String> = ["orca", "cursor"]

    static var activityProviderIDs: Set<String> {
        Set(providers.filter { !$0.processNames.isEmpty && !presenceOnly.contains($0.id) }.map(\.id))
    }

    // The projections below are read on every process poll or badge refresh. They depend only on the fixed `providers`
    // list, so each is built once (lazily, thread-safe) instead of on every read.

    /// Local model servers (see `AgentProviderInfo.localModel`).
    static let localModelProviderIDs: Set<String> = Set(providers.filter(\.localModel).map(\.id))

    /// Editors whose own agents are counted under the editor's chip, and the helper-process name prefixes that identify them.
    static let ideHostProviderIDs: Set<String> = Set(providers.filter { !$0.ideHostPrefixes.isEmpty }.map(\.id))

    static let ideHosts: [(prefix: String, provider: String)] =
        providers.flatMap { info in info.ideHostPrefixes.map { (prefix: $0, provider: info.id) } }
            .sorted { $0.prefix.count > $1.prefix.count }

    /// Editors whose chat is read through Accessibility (see `AgentProviderInfo.editorCancelLabelPrefixes`).
    static let stopButtonProviderIDs: Set<String> =
        Set(providers.filter { !$0.editorCancelLabelPrefixes.isEmpty }.map(\.id))

    /// Editors whose own CPU is sampled (see `AgentProviderInfo.editorRootNames`).
    static let editorCPUHosts: [EditorCPUHost] =
        providers.flatMap { info in
            info.editorRootNames.map {
                EditorCPUHost(root: $0, helperPrefixes: info.ideHostPrefixes, provider: info.id, threshold: info.editorBusyThreshold)
            }
        }

    /// The editor above a process, from the names of its ancestors (lowercase kernel names, nearest first), if any.
    static func ideProvider(forAncestors names: [String], hosts: [(prefix: String, provider: String)] = ideHosts) -> String? {
        for name in names {
            if let host = hosts.first(where: { name.hasPrefix($0.prefix) }) { return host.provider }
        }
        return nil
    }

    /// Longest name first: discovery takes the first pattern a name contains, so `copilot` must come before `pi`
    /// and `cursor-agent` before `cursor`.
    static let processPatterns: [CandidatePattern] =
        providers.flatMap { info in
            info.processNames.map { CandidatePattern(executableContains: $0, provider: info.id) }
        }
        .sorted { $0.executableContains.count > $1.executableContains.count }

    static func info(for id: String) -> AgentProviderInfo? { byID[id] }
    static func title(for id: String) -> String { byID[id]?.title ?? id.capitalized }
}
