import CamLidPowerWire

/// Bounded safety stop policy. Unknown is not healthy: any missing safety input
/// stops protection with a specific reason. Feeds PolicyEngine as SafetySignal.
/// Thermal follows ThermalGuard, the rule the helper also uses; 5s sampling, 15s stale stop,
/// battery/AC cutoff, latched re-arm (latch lives in the engine).
public struct SafetyPolicy: Sendable {
    public static let seriousThermalSeconds = ThermalGuard.seriousGraceSeconds
    public static let sampleIntervalSeconds = 5.0
    /// Spec 034 D2: the battery warning (shown in the Dashboard; spec 036 sends it).
    public static let batteryWarningCelsius = 42.0

    private var thermal = ThermalGuard()
    private var batteryHeat = BatteryHeatGuard()
    private var lastEvaluatedAt: Double?
    private var lastConfiguration: Configuration?
    private var cached: SafetySignal = .clear

    public init() {}

    public mutating func evaluate(
        health: HealthSnapshot, config: Configuration, cpuStop: Bool, now: Double
    ) -> SafetySignal {
        // Sample health every 5s, but apply changed safety preferences immediately.
        // Urgent critical thermal bypasses the throttle: a critical reading is
        // always evaluated immediately so a stop is never delayed by the cache.
        if health.thermalPressure != .critical, config == lastConfiguration,
            let last = lastEvaluatedAt, now - last < Self.sampleIntervalSeconds
        {
            return cached
        }
        lastEvaluatedAt = now
        lastConfiguration = config
        var reasons: [String] = []

        if let stop = thermal.stopReason(for: ThermalLevel(health.thermalPressure), now: now) {
            reasons.append(stop)
        }

        if let stop = batteryHeat.stopReason(for: health.batteryTemperature, lidClosed: health.lidState == .closed, now: now) {
            reasons.append(stop)
        }
        if health.lidState == .unknown { reasons.append("lidUnknown") }
        if health.powerSource == .unknown {
            reasons.append("powerUnknown")
        } else if health.powerSource != .ac, config.chargingOnly || !config.batteryModeAllowed {
            reasons.append("notCharging")
        }
        if let battery = health.batteryPercent {
            if battery < Double(config.batteryFloorPercent) { reasons.append("batteryFloor") }
        } else if health.powerSource != .ac {
            reasons.append("batteryUnknown")
        }
        if cpuStop { reasons.append("cpuStop") }

        cached = SafetySignal(reasons: reasons)
        return cached
    }
}

/// Spec 034 battery heat stop ("bag mode"), only while the lid is closed. A Mac working in a bag heats its battery
/// before thermal pressure rises. No source (`unsupported`) never blocks (D4); a chosen source that goes stale or fails
/// stops. After a stop, closed lid stays refused until the battery cools below `reentryCelsius`.
struct BatteryHeatGuard: Sendable {
    static let stopCelsius = BatteryHeatBackstop.stopCelsius
    /// Half the helper's backstop hold, so the app acts first (D6).
    static let holdSeconds = BatteryHeatBackstop.holdSeconds / 2
    static let reentryCelsius = 40.0

    private var hotSince: Double?
    private var cooling = false

    mutating func stopReason(for reading: TemperatureObservation, lidClosed: Bool, now: Double) -> String? {
        let value = reading.availability == "available" ? reading.valueCelsius : nil
        if reading.availability == "unsupported" || (value ?? .infinity) < Self.reentryCelsius { cooling = false }
        guard lidClosed, reading.availability != "unsupported" else { hotSince = nil; return nil }
        guard let value else { hotSince = nil; return "batteryTemperatureUnknown" }
        if cooling { return "batteryCooling" }
        guard value >= Self.stopCelsius else { hotSince = nil; return nil }
        let since = hotSince ?? now
        hotSince = since
        guard now - since >= Self.holdSeconds else { return nil }
        hotSince = nil
        cooling = true
        return "batteryHot"
    }
}

extension ThermalLevel {
    /// The app's thermal reading as the shared guard reads it.
    init(_ pressure: ThermalPressure) {
        switch pressure {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        case .unknown: self = .unknown
        }
    }
}
