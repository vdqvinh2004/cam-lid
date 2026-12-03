import Foundation

/// One outside observation of a directly run agent process (spec 015). Process metadata only.
public struct AgentActivitySample: Sendable, Equatable {
    /// Continuous monotonic seconds.
    public let at: Double
    public let alive: Bool
    /// Cumulative CPU seconds of the agent process and its descendants; nil when unreadable.
    public let cpuSeconds: Double?
    /// Seconds since the agent process started; nil when unknown.
    public let processAgeSeconds: Double?
    /// Spec 037: a process judged by GPU time as well (local model servers). Its `gpuSeconds` (cumulative, the process
    /// and its descendants) is then required: nil means the registry could not be read, which is unknown, never idle.
    public let readsGPU: Bool
    public let gpuSeconds: Double?

    public init(at: Double, alive: Bool, cpuSeconds: Double?, processAgeSeconds: Double? = nil,
                readsGPU: Bool = false, gpuSeconds: Double? = nil) {
        self.at = at; self.alive = alive; self.cpuSeconds = cpuSeconds; self.processAgeSeconds = processAgeSeconds
        self.readsGPU = readsGPU; self.gpuSeconds = gpuSeconds
    }
}

/// Per-process memory between samples.
public struct AgentActivityMemory: Sendable, Equatable {
    var lastCPU: Double?
    var lastGPU: Double?
    var lastAt: Double?
    var lastActiveAt: Double?
    var busyStreak = 0
    public init() {}

    /// Direct evidence of work at `at` (not CPU): the usual quiet window then holds the working state after it ends.
    public mutating func noteWork(at: Double) { lastActiveAt = at }
}

/// Working / idle / unknown from outside signals. A signal that cannot be read never counts as quiet.
/// Constants come from the spec 015 calibration (see specs/015-agent-activity-observer/calibration.md): on Claude
/// Code, 5 s averages were 0.006–0.015 of a core while waiting for input and 0.05–0.13 while answering.
public enum AgentActivityClassifier {
    public static let quietSeconds = 45.0
    /// CPU-time growth per wall second (fraction of one core) that counts as activity.
    public static let busyCPUFraction = 0.03
    /// Agents whose levels sit elsewhere (measured 2026-11-01). Codex streams from the server with very little local
    /// work: 0.012–0.033 of a core while answering, 0–0.008 idle, so the shared 0.03 would miss its answers.
    /// Copilot CLI (measured 2026-11-28, 96 s task): waits on the network, 0.024 of a core on average, only 17 of 52
    /// five-second windows reached 0.03 but 38 of 52 reached 0.01, and it idles at 0.001; at 0.03 the working state
    /// lapsed mid-task. Pi behaves alike (0.06 when it answers) but its idle range overlaps (0.002–0.020), so it keeps 0.03.
    public static let busyCPUFractionByProvider: [String: Double] = ["codex": 0.01, "copilot-cli": 0.01]
    public static func busyThreshold(for provider: String) -> Double {
        busyCPUFractionByProvider[provider] ?? busyCPUFraction
    }
    /// GPU-time growth per wall second that counts as activity (spec 037 T010, 2026-12-03): Ollama's `llama-server` used
    /// 0.94–0.97 of the GPU while generating and exactly 0 while idle with the model loaded.
    public static let busyGPUFraction = 0.05
    /// How long an unknown result keeps holding (the policy bounds unknown holds with this).
    public static let unknownHoldSeconds = 15.0
    /// An unknown reading holds for `unknownHoldSeconds` after the process was last seen working. Repeated unknown
    /// readings do not extend it, so an agent that stays unreadable cannot keep the Mac awake indefinitely. Nil when
    /// the process was never seen working.
    public static func unknownHoldDeadline(_ memory: AgentActivityMemory) -> Double? {
        memory.lastActiveAt.map { $0 + unknownHoldSeconds }
    }
    /// Launching costs CPU without any work (calibration: 0.054–0.34 of a core for about 20 s); owner saw a freshly
    /// opened Claude Code read as working before any prompt. CPU in this window is not counted as activity, and the
    /// process reads idle (not unknown, which would hold the Mac and make every completion uncertain meanwhile).
    public static let startupSeconds = 25.0
    /// A sampling gap longer than this (the Mac slept, or the app stalled) gives no usable rate for the next sample.
    public static let maximumSampleGapSeconds = 30.0

    public static func step(_ memory: inout AgentActivityMemory, _ sample: AgentActivitySample,
                            threshold: Double = busyCPUFraction) -> (state: TaskState, reason: String) {
        guard sample.at.isFinite else { return (.unknown, "unreadable") }
        guard sample.alive else { return (.completed, "exited") }
        if let lastAt = memory.lastAt, sample.at < lastAt { memory = AgentActivityMemory() }   // clock went back
        let gpu = sample.readsGPU ? sample.gpuSeconds : nil
        guard let cpu = sample.cpuSeconds, cpu.isFinite, cpu >= 0,
              !sample.readsGPU || gpu.map({ $0.isFinite && $0 >= 0 }) == true else {
            memory.lastCPU = nil; memory.lastGPU = nil; memory.lastAt = sample.at
            return (.unknown, "unreadable")
        }
        var busy: Bool?
        var gpuBusy = false
        if let lastCPU = memory.lastCPU, let lastAt = memory.lastAt, sample.at > lastAt {
            // A drop (a child such as Claude Code's caffeinate exited) has no usable delta: it restarts the baseline
            // and counts as not busy, so an idle agent stays idle instead of turning unknown. So does a long gap.
            let usable = sample.at - lastAt <= maximumSampleGapSeconds
            if let gpu, let lastGPU = memory.lastGPU {
                gpuBusy = usable && gpu >= lastGPU && (gpu - lastGPU) / (sample.at - lastAt) >= busyGPUFraction
            }
            busy = gpuBusy || cpu >= lastCPU && usable && (cpu - lastCPU) / (sample.at - lastAt) >= threshold
        }
        memory.lastCPU = cpu
        memory.lastGPU = gpu
        memory.lastAt = sample.at
        if let age = sample.processAgeSeconds, age >= 0, age < startupSeconds { return (.idle, "starting") }
        memory.busyStreak = busy == true ? memory.busyStreak + 1 : 0
        // From idle, one busy sample is a blip (the reconnect after a wake, a session write after a turn: owner saw
        // "1 working" on an idle Claude Code, 2026-11-01); two in a row (10 s) is work. Answering stays above the
        // threshold continuously (calibration), so an active agent needs one.
        let recentlyActive = memory.lastActiveAt.map { sample.at - $0 < quietSeconds } ?? false
        if busy == true, memory.busyStreak >= 2 || recentlyActive {
            memory.lastActiveAt = sample.at
            return (.working, gpuBusy ? "gpu" : "cpu")
        }
        if recentlyActive { return (.working, "recent") }
        return busy == nil ? (.unknown, "warmingUp") : (.idle, "quiet")
    }
}
