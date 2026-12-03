import Foundation
import Testing
import CamLidCore
@testable import CamLidApp

/// Spec 037 SC-004: the GPU reading, the session-file signal and how a deciding signal is recorded.
@Suite("Agent signal accuracy", .serialized)
struct AgentSignalAccuracyTests {
    @Test func gpuClientsParse() {
        #expect(GPUUsageReader.creatorPID("pid 412, WindowServer") == 412)
        #expect(GPUUsageReader.creatorPID("pid 0, kernel_task") == nil)
        #expect(GPUUsageReader.creatorPID("WindowServer") == nil)
        #expect(GPUUsageReader.seconds(appUsage: [["accumulatedGPUTime": NSNumber(value: 1_500_000_000)],
                                                  ["accumulatedGPUTime": NSNumber(value: 500_000_000)],
                                                  ["accumulatedGPUTime": NSNumber(value: -7)], ["other": 1]]) == 2)
    }

    @Test func sessionFoldersFollowEachAgentsNaming() {
        #expect(SessionFileActivity.claudeFolder("/Users/me/Work/cam-lid") == "-Users-me-Work-cam-lid")
        #expect(SessionFileActivity.claudeFolder("/tmp/a.b_c é") == "-tmp-a-b-c--")
        #expect(SessionFileActivity.piFolder("/Users/me/Work/cam-lid") == "--Users-me-Work-cam-lid--")
        #expect(SessionFileActivity.providers == ["claude", "codex", "pi"])   // OpenCode's one shared database: off
    }

    /// Only this process's own session files count: Claude Code and Pi by working directory, Codex by its open file.
    @Test func secondsSinceWriteReadsOnlyModificationTimes() throws {
        let home = try temporaryHome(); defer { try? FileManager.default.removeItem(atPath: home) }
        let pid = getpid()
        let cwd = try #require(SessionFileActivity.workingDirectory(pid))
        let now = Date().timeIntervalSince1970
        #expect(SessionFileActivity.secondsSinceWrite(provider: "claude", pid: pid, now: now, home: home) == nil)

        let claude = home + "/.claude/projects/" + SessionFileActivity.claudeFolder(cwd)
        try write(claude + "/old.jsonl", modified: now - 300)
        try write(claude + "/new.jsonl", modified: now - 4)
        try write(claude + "/notes.txt", modified: now)                       // not a session file
        try FileManager.default.createSymbolicLink(atPath: claude + "/link.jsonl", withDestinationPath: claude + "/notes.txt")
        #expect(abs((SessionFileActivity.secondsSinceWrite(provider: "claude", pid: pid, now: now, home: home) ?? -1) - 4) < 0.01)

        try write(home + "/.pi/agent/sessions/" + SessionFileActivity.piFolder(cwd) + "/s.jsonl", modified: now - 30)
        #expect(abs((SessionFileActivity.secondsSinceWrite(provider: "pi", pid: pid, now: now, home: home) ?? -1) - 30) < 0.01)

        let rollout = home + "/.codex/sessions/2026/12/03/rollout.jsonl"
        try write(home + "/.codex/sessions/2026/12/03/someone-else.jsonl", modified: now)   // another session's file
        try write(rollout, modified: now - 2)
        #expect(SessionFileActivity.secondsSinceWrite(provider: "codex", pid: pid, now: now, home: home) == nil)
        let handle = try #require(FileHandle(forReadingAtPath: rollout)); defer { try? handle.close() }
        #expect(abs((SessionFileActivity.secondsSinceWrite(provider: "codex", pid: pid, now: now, home: home) ?? -1) - 2) < 0.01)
        #expect(SessionFileActivity.secondsSinceWrite(provider: "opencode", pid: pid, now: now, home: home) == nil)
    }

    @Test func aRecentWriteMarksOnlyEnabledTerminalAgents() {
        let codex = AgentActivityProcess(provider: "codex", pid: 1, startTime: 1, cpuSeconds: 1)
        let opencode = AgentActivityProcess(provider: "opencode", pid: 2, startTime: 1, cpuSeconds: 1)
        var hosted = AgentActivityProcess(provider: "pi", pid: 3, startTime: 1, cpuSeconds: 1); hosted.orcaHosted = true
        var editor = AgentActivityProcess(provider: "claude", pid: 4, startTime: 1, cpuSeconds: 1); editor.threshold = 0.2
        let stale = AgentActivityProcess(provider: "claude", pid: 5, startTime: 1, cpuSeconds: 1)
        let ages: [Int32: Double] = [1: 3, 2: 0, 3: 0, 4: 0, 5: SessionFileActivity.windowSeconds + 1]
        let marked = NativeProcessList.readingSessionFiles(([codex, opencode, hosted, editor, stale], 0)) { ages[$1] }
        #expect(marked.processes.map(\.filesBusy) == [true, false, false, false, false])
    }

    /// A session-file write holds like CPU work does, is recorded as the deciding signal, and shows in Activity.
    @Test @MainActor func aSessionFileWriteIsWorkAndNamesItsSignal() async throws {
        let fixture = QARefinementSupport(); defer { fixture.cleanup() }
        let app = fixture.makeCoordinator()
        var pi = AgentActivityProcess(provider: "pi", pid: 77, startTime: 1_700_000_000, cpuSeconds: 2)
        app.receiveActivity([pi], at: 100)
        pi.filesBusy = true
        app.receiveActivity([pi], at: 105)
        #expect(app.sleepRelevantTasksForTesting(provider: "pi").first?.state == .working)
        #expect(app.activitySignals["pi"] == "files")
        pi.filesBusy = false
        app.receiveActivity([pi], at: 110)                                     // a quiet stretch of the turn keeps working
        #expect(app.sleepRelevantTasksForTesting(provider: "pi").first?.state == .working)
        app.receiveActivity([pi], at: 105 + AgentActivityClassifier.quietSeconds)
        #expect(app.sleepRelevantTasksForTesting(provider: "pi").first?.state == .idle)
        #expect(app.activitySignals["pi"] == nil)

        #expect(await app.flushHistory(timeout: 2))
        let lines = try FileManager.default.contentsOfDirectory(at: fixture.root.appendingPathComponent("history"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "jsonl" }
            .flatMap { try String(contentsOf: $0, encoding: .utf8).split(separator: "\n") }
            .filter { $0.contains("agentStateChanged") }
        #expect(lines.count == 2)
        #expect(lines.contains { $0.contains("pi:working") && $0.contains("signal:files") })
        #expect(lines.contains { $0.contains("pi:idle") && !$0.contains("signal:") })
        let record = try StoredTransition(stateRevision: 1, category: .stateTransition, previousState: .ready,
            newState: .ready, reasonCodes: ["agentStateChanged", "ollama:working", "signal:gpu"])
        #expect(ActivityPresentation.agentState(record) == "Ollama: Working (GPU)")
    }

    @Test func localModelServersAreCatalogued() {
        #expect(AgentProviderCatalog.localModelProviderIDs == ["ollama", "lm-studio", "llama-cpp"])
    }

    private func temporaryHome() throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("camlid-signals-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // Open files are reported by their real path (/private/var/…), so the home must be one too.
        let real = try #require(realpath(url.path, nil))
        defer { free(real) }
        return String(cString: real)
    }

    private func write(_ path: String, modified: Double) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        #expect(FileManager.default.createFile(atPath: path, contents: Data("{}".utf8)))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: path)
    }
}
