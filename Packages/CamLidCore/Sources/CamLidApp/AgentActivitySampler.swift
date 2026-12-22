import Foundation
import Darwin
import CamLidCore

/// A directly run agent process and the CPU time of its whole subtree (spec 015). Same-user metadata only.
struct AgentActivityProcess: Sendable, Equatable {
    let provider: String
    let pid: Int32
    let startTime: Double
    let cpuSeconds: Double?
    /// Started under an Orca process (its terminal host is `orca-terminal-host`, outside Orca.app since 1.4.258).
    var underOrca = false
    /// Left to Orca's report by `applyingOrcaReports`: neither sampled nor counted here.
    var orcaHosted = false
    /// An agent with no terminal under an editor's helper process (an extension's own agent): the editor's provider.
    var underIDE: String?
    /// A threshold of its own (CPU-time growth per second, in cores) for a sample that is not one agent's: an editor's own CPU.
    var threshold: Double?
    /// The editor's chat shows its Cancel button, so an answer is being written whatever the CPU says (read through Accessibility).
    var uiBusy = false
    /// Spec 037: a local model server, judged by GPU time as well; `gpuSeconds` is its subtree's, nil when unreadable.
    var readsGPU = false
    var gpuSeconds: Double?
    /// Spec 037: its own session file was written within `SessionFileActivity.windowSeconds`.
    var filesBusy = false
    /// Anything running under Orca is counted as Orca, then an editor's own agent as that editor, under no other provider.
    var reportedProvider: String { underOrca ? "orca" : (underIDE ?? provider) }
}

extension Array where Element == AgentActivityProcess {
    /// Orca's fresh report decides for each provider it names an agent of: those processes under Orca are left to it,
    /// neither sampled nor counted here, so their CPU never adds work on top of Orca's state. Any other process under
    /// Orca (a provider Orca names no agent of, or every one while Orca is stale or unreachable) is sampled like any
    /// terminal agent, so an agent Orca does not report is not invisible.
    func applyingOrcaReports(reportedProviders: Set<String>?) -> [AgentActivityProcess] {
        map { process in
            var marked = process
            marked.orcaHosted = process.underOrca && (reportedProviders?.contains(process.provider) ?? false)
            return marked
        }
    }
}

extension NativeProcessList {
    /// Process name used for agent matching. Claude Code's installer runs a binary named after its version
    /// (`~/.local/share/claude/versions/2.1.314`), so a version-like name is resolved from the executable path.
    static func agentName(pid: Int32, processName: String) -> String {
        if isInterpreter(processName) { return scriptName(pid) ?? bundledAgentName(pid: pid) ?? processName }
        guard !processName.isEmpty, processName.allSatisfy({ $0.isNumber || $0 == "." }) else { return processName }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return processName }
        let path = String(cString: buffer)
        return path.contains("/claude/versions/") ? "claude" : processName
    }

    /// Agents that ship their own `node` inside a versions folder and start it with argv[0] set to a generic launcher
    /// name: Cursor CLI runs `…/cursor-agent/versions/<version>/node` as `agent`, so only the path names it.
    static func bundledAgentName(path: String) -> String? {
        path.contains("/cursor-agent/versions/") ? "cursor-agent" : nil
    }

    private static func bundledAgentName(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return bundledAgentName(path: String(cString: buffer))
    }

    /// Script CLIs run under an interpreter, so the kernel names them `node` (Pi, Freebuff, Gemini, Copilot, Amp) or
    /// `python` (Aider).
    static func isInterpreter(_ name: String) -> Bool {
        ["node", "bun", "deno"].contains(name) || name.hasPrefix("python")
    }

    /// The agent an interpreter runs: the file name of argv[0] (Pi rewrites it to `pi`) or argv[1] (`node …/bin/freebuff`)
    /// when it is a known agent name. Later arguments belong to the script and are ignored.
    static func scriptName(_ pid: Int32) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size, size <= 1 << 20 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })
        // Layout: argc, the executable path, padding NULs, then argv.
        let strings = buffer[MemoryLayout<Int32>.size..<size].split(separator: 0, omittingEmptySubsequences: true)
        return agent(fromArguments: strings.dropFirst().prefix(min(max(argc, 0), 2)).map { String(decoding: $0, as: UTF8.self) })
    }

    static func agent(fromArguments argv: [String]) -> String? {
        argv.prefix(2).map { ($0 as NSString).lastPathComponent.lowercased() }.first(where: executableNames.contains)
    }

    /// Parent pid, short command name and owner for any process, via `sysctl kern.proc.pid` (readable without privileges).
    static func kernelEntry(_ pid: Int32) -> (parent: Int32, name: String, uid: uid_t)? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }.lowercased()
        return (info.kp_eproc.e_ppid, name, info.kp_eproc.e_ucred.cr_uid)
    }

    /// Names of the processes above `pid`, nearest first, read through `lookup` (parent pid and name, nil when unknown).
    /// Bounded, so a corrupt table cannot loop.
    static func ancestorNames(of pid: Int32, lookup: (Int32) -> (parent: Int32, name: String)?) -> [String] {
        var names: [String] = []
        var current = lookup(pid)?.parent ?? 0
        var hops = 0
        while current > 1, hops < 64, let entry = lookup(current) {
            names.append(entry.name); current = entry.parent; hops += 1
        }
        return names
    }

    /// Whether a process runs inside Orca: its terminal host sits outside Orca.app since 1.4.258, so any ancestor named
    /// `orca…` counts. Read from the kernel's table, so the root-owned `login` on the way does not end the walk.
    static func runsUnderOrca(_ pid: Int32) -> Bool {
        let names = ancestorNames(of: pid) { current in kernelEntry(current).map { (parent: $0.parent, name: $0.name) } }
        return names.contains { $0.hasPrefix("orca") }
    }

    /// Marks the sample of each selected editor with whether its chat shows the Cancel button. Needs the Accessibility
    /// permission; without it every mark stays false and the CPU estimate decides alone.
    static func readingEditorChat(_ sample: (processes: [AgentActivityProcess], at: Double),
                                  providers: Set<String>) -> (processes: [AgentActivityProcess], at: Double) {
        guard !providers.isEmpty else { return sample }
        let marked = sample.processes.map { process -> AgentActivityProcess in
            guard process.threshold != nil, providers.contains(process.provider),
                  let prefixes = AgentProviderCatalog.info(for: process.provider)?.editorCancelLabelPrefixes else { return process }
            var result = process
            result.uiBusy = EditorChatReader.chatBusy(pid: process.pid, labelPrefixes: prefixes)
            return result
        }
        return (marked, sample.at)
    }

    /// Marks each process of an agent whose session file was written within `SessionFileActivity.windowSeconds`
    /// (spec 037 D2). Paths and modification times only.
    static func readingSessionFiles(_ sample: (processes: [AgentActivityProcess], at: Double),
                                    providers: Set<String> = SessionFileActivity.providers,
                                    secondsSinceWrite: (String, Int32) -> Double? = { SessionFileActivity.secondsSinceWrite(provider: $0, pid: $1) })
        -> (processes: [AgentActivityProcess], at: Double) {
        let marked = sample.processes.map { process -> AgentActivityProcess in
            guard !process.orcaHosted, process.threshold == nil, providers.contains(process.provider),
                  let age = secondsSinceWrite(process.provider, process.pid) else { return process }
            var result = process
            result.filesBusy = age <= SessionFileActivity.windowSeconds
            return result
        }
        return (marked, sample.at)
    }

    /// Whether a process is an application's main executable (`…/X.app/Contents/MacOS/X`), not a command that shares its name.
    static func isApplicationProcess(_ pid: Int32) -> Bool {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
        return String(cString: buffer).contains(".app/Contents/MacOS/")
    }

    /// The editor an agent process belongs to when it has no terminal and a helper of that editor is above it, read from
    /// the kernel's table like `runsUnderOrca`. An agent in an editor's integrated terminal has a terminal and stays its own.
    static func ideHostedProvider(_ pid: Int32,
                                  hosts: [(prefix: String, provider: String)] = AgentProviderCatalog.ideHosts) -> String? {
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.size
        guard withUnsafeMutablePointer(to: &info, { proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0, Int32(size)) }) == size,
              info.e_tdev == UInt32.max else { return nil }
        let names = ancestorNames(of: pid) { current in kernelEntry(current).map { (parent: $0.parent, name: $0.name) } }
        return AgentProviderCatalog.ideProvider(forAncestors: names, hosts: hosts)
    }

    private static let secondsPerTick: Double = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    }()

    /// Outermost process of each agent (by process name), with the CPU time of it and every descendant. Agents under an
    /// Orca process are marked `underOrca`; `applyingOrcaReports` decides whether Orca's report covers them.
    /// `localModels` (spec 037 D4) run as services, so they are sampled without a terminal, with the GPU time of their
    /// subtree from `gpu` (read once, only when one is running). One started by another local model server is its.
    func activityProcesses(providerByName: [String: String],
                           ideHosts: [(prefix: String, provider: String)] = [],
                           editors: [EditorCPUHost] = [],
                           localModels: Set<String> = [],
                           gpu: () -> [Int32: Double]? = { nil }) -> [AgentActivityProcess] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        let capacity = min(Self.maximumProcesses, Int(count) + 32)
        var pids = [Int32](repeating: 0, count: capacity)
        let loaded = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard loaded > 0 else { return [] }
        struct Entry { let parent: Int32; let name: String; let start: Double; var hasTerminal = true }
        var entries: [Int32: Entry] = [:]
        var children: [Int32: [Int32]] = [:]
        for pid in pids.prefix(min(Int(loaded), capacity)) where pid > 0 {
            var info = proc_bsdinfo()
            let size = MemoryLayout<proc_bsdinfo>.size
            guard withUnsafeMutablePointer(to: &info, { proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, $0, Int32(size)) }) == size,
                  info.pbi_uid == getuid() else { continue }
            let raw = withUnsafeBytes(of: info.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }.lowercased()
            let name = Self.agentName(pid: pid, processName: raw)
            let parent = Int32(bitPattern: info.pbi_ppid)
            entries[pid] = Entry(parent: parent, name: name,
                                 start: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000,
                                 hasTerminal: info.e_tdev != UInt32.max)   // NODEV: no controlling terminal
            children[parent, default: []].append(pid)
        }
        func ancestors(_ pid: Int32) -> [String] {
            // Terminals start shells through a root-owned `login`, which the same-user scan cannot read; fall back to
            // the kernel's process table (what `ps` uses) so the walk reaches the terminal (for example Orca's host).
            Self.ancestorNames(of: pid) { current in
                if let entry = entries[current] { return (parent: entry.parent, name: entry.name) }
                return Self.kernelEntry(current).map { (parent: $0.parent, name: $0.name) }
            }
        }
        func ownCPU(_ pid: Int32) -> Double? {
            var usage = rusage_info_v2()
            let ok = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            } == 0
            return ok ? Double(usage.ri_user_time + usage.ri_system_time) * Self.secondsPerTick : nil
        }
        func subtreeCPU(_ root: Int32) -> Double? {
            var total = 0.0
            var stack = [root]
            var visited = 0
            while let pid = stack.popLast(), visited < 512 {
                visited += 1
                if let own = ownCPU(pid) { total += own } else if pid == root { return nil }
                stack.append(contentsOf: children[pid] ?? [])
            }
            return total
        }
        var gpuByPID: [Int32: Double]??
        func subtreeGPU(_ root: Int32) -> Double? {
            if gpuByPID == nil { gpuByPID = .some(gpu()) }
            guard let map = gpuByPID ?? nil else { return nil }
            var total = 0.0
            var stack = [root]
            var visited = 0
            while let pid = stack.popLast(), visited < 512 {
                visited += 1
                total += map[pid] ?? 0
                stack.append(contentsOf: children[pid] ?? [])
            }
            return total
        }
        var result: [AgentActivityProcess] = []
        for (pid, entry) in entries {
            // Agents someone opened run in a terminal; a headless agent started by a daemon or plugin (a memory
            // plugin's `claude --output-format stream-json`, 2026-11-03) is not the owner's work and holds nothing.
            // The exception is an editor's own agent: the Claude Code or Codex extension starts its CLI with no terminal,
            // under the editor's helper process, and the chat panel is the owner's work.
            guard let provider = providerByName[entry.name] else { continue }
            let above = ancestors(pid)
            let localModel = localModels.contains(provider)
            let editor = entry.hasTerminal || localModel ? nil : AgentProviderCatalog.ideProvider(forAncestors: above, hosts: ideHosts)
            guard entry.hasTerminal || editor != nil || localModel else { continue }
            guard !above.contains(where: { providerByName[$0] == provider }) else { continue }
            // Ollama runs its models in a `llama-server` child: that one is Ollama's work, not a second server.
            guard !localModel || !above.contains(where: { providerByName[$0].map(localModels.contains) == true }) else { continue }
            var process = AgentActivityProcess(provider: provider, pid: pid, startTime: entry.start,
                cpuSeconds: subtreeCPU(pid), underOrca: above.contains(where: { $0.hasPrefix("orca") }), underIDE: editor)
            if localModel { process.readsGPU = true; process.gpuSeconds = subtreeGPU(pid) }
            result.append(process)
            // Past this the process scan is incomplete too, so a dropped agent cannot read as finished.
            if result.count >= Self.maximumAgentProcesses { break }
        }
        // An editor's own work, for the agent panels that have no process of their own (Copilot Chat, Cursor's agent…):
        // the CPU of the application and its direct helpers (renderer, GPU, extension host), not of what runs under them,
        // which has its own chip. One sample per running editor, judged against the editor's own threshold.
        for host in editors {
            // A child of the same name is the editor's own helper (Zed's `--crash-handler`), not a second editor.
            for (pid, entry) in entries where entry.name == host.root && entries[entry.parent]?.name != host.root
                && Self.isApplicationProcess(pid) {
                var total = ownCPU(pid) ?? 0
                for child in children[pid] ?? [] {
                    guard let name = entries[child]?.name, host.helperPrefixes.contains(where: { name.hasPrefix($0) }) else { continue }
                    total += ownCPU(child) ?? 0
                }
                result.append(AgentActivityProcess(provider: host.provider, pid: pid, startTime: entry.start,
                    cpuSeconds: total, threshold: host.threshold))
            }
        }
        return result.sorted { ($0.provider, $0.pid) < ($1.provider, $1.pid) }
    }
}
