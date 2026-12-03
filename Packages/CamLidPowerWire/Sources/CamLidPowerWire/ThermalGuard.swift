/// Thermal pressure as the closed-lid guards read it. The app's safety policy and the root helper both use it, so a
/// thermal stop means the same thing on both sides of the wire.
public enum ThermalLevel: String, Codable, Sendable, CaseIterable {
    case nominal, fair, serious, critical, unknown
}

/// The closed-lid thermal rule, shared by the app's safety policy and the helper. Fair is acceptable. Serious stops
/// protection only after it has lasted `seriousGraceSeconds` without a break. Critical and unknown stop at once.
/// Feed one reading per evaluation, with monotonic seconds.
public struct ThermalGuard: Sendable {
    public static let seriousGraceSeconds = 30.0
    private var seriousSince: Double?

    public init() {}

    /// The stop reason for `level` at `now`, or nil while protection may continue.
    public mutating func stopReason(for level: ThermalLevel, now: Double) -> String? {
        switch level {
        case .nominal, .fair:
            seriousSince = nil
            return nil
        case .serious:
            if seriousSince == nil { seriousSince = now }
            guard let start = seriousSince, now - start >= Self.seriousGraceSeconds else { return nil }
            return "thermalSerious"
        case .critical:
            // The serious clock is kept: a return to serious after critical does not restart the grace.
            return "thermalCritical"
        case .unknown:
            seriousSince = nil
            return "thermalUnknown"
        }
    }
}

/// Spec 034 D6: the helper's battery heat backstop with the lid closed. The app stops first (45 °C held `holdSeconds`
/// / 2) and also stops on an unknown reading; the helper stops only on a reading at the stop value held twice as long,
/// so it acts when the app's rule did not. A missing reading never stops here: the app's lease covers that.
public struct BatteryHeatBackstop: Sendable {
    public static let stopCelsius = 45.0
    public static let holdSeconds = 60.0
    private var hotSince: Double?

    public init() {}

    public mutating func stopReason(celsius: Double?, lidClosed: Bool, now: Double) -> String? {
        guard lidClosed, let celsius, celsius >= Self.stopCelsius else { hotSince = nil; return nil }
        let since = hotSince ?? now
        hotSince = since
        return now - since >= Self.holdSeconds ? "batteryHot" : nil
    }
}
