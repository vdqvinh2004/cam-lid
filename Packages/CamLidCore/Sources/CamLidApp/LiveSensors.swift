import Foundation
import CoreGraphics
import IOKit.ps
import CamLidCore
import Dispatch

struct SleepDisplayObservation: Sendable, Equatable {
    let state: DisplayState
    let sampledAtMonotonic: Double
}

struct RecentInputObservation: Sendable, Equatable {
    let idleSeconds: Double?
    let sampledAtMonotonic: Double
}

/// One worker pass with the call time of each source. The stall budget applies to each source's own call, so a
/// slow source marks only itself unknown.
struct SensorPass: Sendable {
    let readings: SensorReadings
    let lidElapsed: Double
    let temperatureElapsed: Double
}

/// Read-only battery, thermal pressure, display and physical lid observations.
/// Hardware reads run on one user-initiated worker, so a busy Mac does not starve them. A blocked source can delay
/// refresh, but never blocks the app's main thread or creates a queue of stale work.
public final class LiveSensorProvider: SensorProvider, @unchecked Sendable {
    private let lock = NSLock()
    private let workerQueue = DispatchQueue(label: "dev.camlid.sensor-read", qos: .userInitiated)
    private let sampleInterval: Double
    private let clock: @Sendable () -> Double
    private let thermalReader: @Sendable () -> ThermalPressure
    private let injectedReader: (@Sendable (Double) -> SensorReadings)?

    // Protected by `lock`; the reader itself runs only on `workerQueue`.
    private var sampler = CPUTickSampler()
    private var latestReadings: SensorReadings?
    private var lastSampleStartedAt: Double?
    private var workerInFlight = false
    // Worker-only, like `sampler`: the last die read and when it started.
    private var lastTemperatureStart: Double?
    /// While false the die temperature is not read and the last reading ages (protected by `lock`). The app turns it on
    /// only while a session runs or the Dashboard or Settings is open: the number is shown, never used for safety.
    private var temperatureWanted = true
    public func setTemperatureWanted(_ wanted: Bool) { lock.lock(); temperatureWanted = wanted; lock.unlock() }
    private var lastTemperature = TemperatureObservation.unsupported
    // Worker-only: spec 034 battery heat. Read every 5 s whether or not anything is shown, because it can stop a session.
    private var heatChain = BatteryHeatChain()
    private var lastBatteryTemperatureStart: Double?
    private var lastBatteryTemperature = BatteryHeatChain.none
    /// The source in use and the ones the last pick skipped (protected by `lock`), for Details and `camlid diagnose`.
    private var heatSourceReport: (source: String?, skipped: [String]) = (nil, [])
    public var batteryHeatSource: (source: String?, skipped: [String]) { lock.lock(); defer { lock.unlock() }; return heatSourceReport }

    public convenience init() {
        self.init(
            sampleInterval: 1,
            clock: { ContinuousTime.now },
            thermalReader: { ThermalMapper.map(ProcessInfo.processInfo.thermalState) },
            reader: nil
        )
    }

    /// Internal injection point keeps slow-reader and ordering behavior testable
    /// without changing the public, read-only production API.
    init(
        sampleInterval: Double,
        clock: @escaping @Sendable () -> Double,
        thermalReader: @escaping @Sendable () -> ThermalPressure,
        reader: (@Sendable (Double) -> SensorReadings)?
    ) {
        self.sampleInterval = sampleInterval.isFinite && sampleInterval > 0 ? sampleInterval : 1
        self.clock = clock
        self.thermalReader = thermalReader
        injectedReader = reader
    }

    public func read() -> SensorReadings {
        let now = clock()
        // ProcessInfo thermal state is a cheap, public, in-process value. Read it
        // every time so a critical transition bypasses a slow/hung IOKit worker.
        let thermal = thermalReader()

        lock.lock()
        if !workerInFlight, shouldStartSample(at: now) {
            workerInFlight = true
            lastSampleStartedAt = now
            workerQueue.async { [weak self] in
                guard let self else { return }
                let readStartedAt = self.clock()
                let pass: SensorPass
                if let injectedReader = self.injectedReader {
                    // The injected reader stands for the whole pass, so its duration counts against every source.
                    let readings = injectedReader(readStartedAt)
                    let elapsed = self.clock() - readStartedAt
                    pass = SensorPass(readings: readings, lidElapsed: elapsed, temperatureElapsed: elapsed)
                } else {
                    pass = self.readHardware(startedAt: readStartedAt)
                }
                self.finish(pass, startedAt: readStartedAt)
            }
        }
        let cached = latestReadings
        lock.unlock()

        let lid = cached?.lidObservation?.projected(now: now)
            ?? LidObservation(availability: "error", reasonCode: "samplePending")
        let criticalTime = thermal == .critical && now.isFinite && now >= 0 ? now : nil
        return SensorReadings(
            batteryPercent: cached?.batteryPercent,
            powerSource: cached?.powerSource ?? .unknown,
            thermalPressure: thermal,
            cpuPercent: cached?.cpuPercent,
            lidState: lid.state,
            internalDisplayState: cached?.internalDisplayState ?? .unknown,
            measuredAtMonotonic: cached?.measuredAtMonotonic ?? 0,
            lidObservation: lid,
            temperature: cached?.temperature ?? .unsupported,
            criticalThermalSampledAtMonotonic: criticalTime,
            batteryTemperature: cached?.batteryTemperature ?? BatteryHeatChain.none
        )
    }

    private func shouldStartSample(at now: Double) -> Bool {
        guard now.isFinite, now >= 0 else { return false }
        guard let lastSampleStartedAt else { return true }
        return now >= lastSampleStartedAt && now - lastSampleStartedAt >= sampleInterval
    }

    private func finish(_ pass: SensorPass, startedAt: Double) {
        let completed = Self.settle(pass, startedAt: startedAt)
        lock.lock()
        latestReadings = completed
        workerInFlight = false
        lock.unlock()
    }

    /// Applies each source's own stall budget. A timed-out source is marked unknown, never timestamped as current.
    static func settle(_ pass: SensorPass, startedAt: Double) -> SensorReadings {
        let readings = pass.readings
        let lid: LidObservation
        if !withinStallBudget(pass.lidElapsed) {
            // The source may have returned a plausible state after a long stall.
            // Timestamping it as current would make stale physical state look safe.
            lid = LidObservation(availability: "error", reasonCode: "slowSensorRead")
        } else if let source = readings.lidObservation {
            lid = LidObservation(
                state: source.state,
                sampledAtMonotonic: startedAt,
                availability: source.availability,
                reasonCode: source.reasonCode
            )
        } else {
            lid = LidObservation(availability: "error", reasonCode: "missingSensorRead")
        }
        let slow = !withinStallBudget(pass.temperatureElapsed)
        let temperature = slow ? TemperatureObservation(availability: "error", reasonCode: "slowSensorRead") : readings.temperature
        let batteryTemperature = slow ? TemperatureObservation(availability: "error", reasonCode: "slowSensorRead")
            : readings.batteryTemperature
        return SensorReadings(
            batteryPercent: readings.batteryPercent,
            powerSource: readings.powerSource,
            // Thermal data comes from `read()` directly, never from this cache.
            thermalPressure: .unknown,
            cpuPercent: readings.cpuPercent,
            lidState: lid.state,
            internalDisplayState: readings.internalDisplayState,
            measuredAtMonotonic: startedAt,
            lidObservation: lid,
            temperature: temperature,
            batteryTemperature: batteryTemperature
        )
    }

    static let stallBudgetSeconds = 0.2

    /// The die temperature is read this often; a reading is stale after `TemperatureObservation.staleAfterSeconds`.
    static let temperatureSampleSeconds: Double = 5

    /// True when no die read has started yet, or the last one is old enough to repeat (or the clock stepped back).
    static func temperatureIsDue(now: Double, lastStarted: Double?) -> Bool {
        guard let lastStarted else { return true }
        return now < lastStarted || now - lastStarted >= temperatureSampleSeconds
    }

    static func withinStallBudget(_ elapsed: Double) -> Bool {
        elapsed.isFinite && elapsed >= 0 && elapsed <= stallBudgetSeconds
    }

    private func readHardware(startedAt: Double) -> SensorPass {
        let (battery, power) = Self.batteryAndPower()
        let lidStartedAt = clock()
        let lid = LidStateReader.read()
        let lidElapsed = clock() - lidStartedAt
        // This function is called only by the serial worker. `sampler` therefore
        // has a single writer and the main thread never waits for Mach/IOKit.
        let cpu = sampler.sample(Self.cpuTicks())
        // The die read is a HID enumeration of about 64 ms, and its observation stays fresh for 10 s, so it runs every
        // 5 s. Passes in between keep the last observation with its own sample time. It runs last, with its own stall
        // budget in `settle`, and never marks the lid. Any failure reports `.unsupported`.
        let temperatureStartedAt = clock()
        var temperatureElapsed = 0.0
        lock.lock(); let wanted = temperatureWanted; lock.unlock()
        // One read always happens, so a paused temperature still shows its last value (aging) and not "unsupported".
        if wanted || lastTemperatureStart == nil, Self.temperatureIsDue(now: temperatureStartedAt, lastStarted: lastTemperatureStart) {
            lastTemperatureStart = temperatureStartedAt
            lastTemperature = TemperatureReader.read()
            temperatureElapsed = clock() - temperatureStartedAt
        }
        if Self.temperatureIsDue(now: temperatureStartedAt, lastStarted: lastBatteryTemperatureStart) {
            let heatStartedAt = clock()
            lastBatteryTemperatureStart = heatStartedAt
            lastBatteryTemperature = heatChain.read(lidClosed: lid.state == .closed, now: heatStartedAt)
            temperatureElapsed += clock() - heatStartedAt
            lock.lock(); heatSourceReport = (heatChain.chosen?.id, heatChain.skipped); lock.unlock()
        }
        let temperature = lastTemperature
        let readings = SensorReadings(
            batteryPercent: battery,
            powerSource: power,
            thermalPressure: .unknown,
            cpuPercent: cpu,
            lidState: lid.state,
            internalDisplayState: Self.internalDisplayState(),
            measuredAtMonotonic: startedAt,
            lidObservation: lid,
            temperature: temperature,
            batteryTemperature: lastBatteryTemperature
        )
        return SensorPass(readings: readings, lidElapsed: lidElapsed, temperatureElapsed: temperatureElapsed)
    }

    static func cpuTicks() -> [UInt32]? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]
    }

    static func allDisplaysState() -> DisplayState {
        var displays = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(32, &displays, &count) == .success, count > 0, count < 32 else { return .unknown }
        return displayState(displays.prefix(Int(count)).map { CGDisplayIsAsleep($0) != 0 })
    }
    static func displayObservation() -> SleepDisplayObservation {
        let sampledAt = ContinuousTime.now
        return SleepDisplayObservation(state: allDisplaysState(), sampledAtMonotonic: sampledAt)
    }
    static func inputIdleSeconds() -> Double? {
        guard let anyInput = CGEventType(rawValue: UInt32.max) else { return nil }
        let value = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        return value.isFinite && value >= 0 ? value : nil
    }
    static func recentInputObservation() -> RecentInputObservation {
        let sampledAt = ContinuousTime.now
        return RecentInputObservation(idleSeconds: inputIdleSeconds(), sampledAtMonotonic: sampledAt)
    }
    static func internalDisplayState() -> DisplayState {
        var displays = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(displays.count), &displays, &count) == .success else { return .unknown }
        let builtins = displays.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) != 0 }
        // No built-in display reported is unknown, never evidence of sleep.
        return displayState(builtins.map { CGDisplayIsAsleep($0) != 0 })
    }

    static func displayState(_ builtinSleepStates: [Bool]) -> DisplayState {
        guard !builtinSleepStates.isEmpty else { return .unknown }
        return builtinSleepStates.allSatisfy { $0 } ? .asleep : .awake
    }

    static func batteryAndPower() -> (Double?, PowerSource) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return (nil, .unknown) }
        let descriptions = list.compactMap {
            IOPSGetPowerSourceDescription(blob, $0)?.takeUnretainedValue() as? [String: Any]
        }
        return batteryAndPower(from: descriptions)
    }

    static func batteryAndPower(from descriptions: [[String: Any]]) -> (Double?, PowerSource) {
        // UPS ordering must not override the Mac's internal battery safety inputs.
        let batteries = descriptions.filter { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }
        guard batteries.count == 1, let info = batteries.first else { return (nil, .unknown) }
        let current = info[kIOPSCurrentCapacityKey as String] as? Double
        let capacity = info[kIOPSMaxCapacityKey as String] as? Double
        let battery: Double? =
            if let current, let capacity, capacity > 0 {
                min(100, max(0, current / capacity * 100))
            } else { nil }
        let state = info[kIOPSPowerSourceStateKey as String] as? String
        let power: PowerSource =
            state == (kIOPSACPowerValue as String) ? .ac
            : state == (kIOPSBatteryPowerValue as String) ? .battery : .unknown
        return (battery, power)
    }
}

/// Pure qualitative-thermal mapping (unit-testable without hardware).
public enum ThermalMapper: Sendable {
    public static func map(_ state: ProcessInfo.ThermalState) -> ThermalPressure {
        switch state {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .unknown
        }
    }
}

/// Aggregate tick deltas across all CPUs give a normalized 0...100 percentage.
/// First read, counter reset, failed read, and unchanged ticks remain unknown.
struct CPUTickSampler {
    private var previous: [UInt32]?

    mutating func sample(_ ticks: [UInt32]?) -> Double? {
        guard let ticks, ticks.count == 4 else { previous = nil; return nil }
        defer { previous = ticks }
        guard let previous, zip(ticks, previous).allSatisfy({ $0 >= $1 }) else { return nil }
        let deltas = zip(ticks, previous).map { UInt64($0 - $1) }
        let total = deltas.reduce(0, +)
        guard total > 0 else { return nil }
        return Double(total - deltas[Int(CPU_STATE_IDLE)]) / Double(total) * 100
    }
}
