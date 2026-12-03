import CamLidCore
import Foundation
import CamLidSensors

/// Spec 034 D1: one battery temperature source. All read without privileges and never write.
struct BatteryHeatSource: Sendable {
    let id: String
    let source: String
    let read: @Sendable () -> Double?

    /// The chain's order. Source 4 (die proxy) joins once T004 has measured its thresholds; until then a Mac without
    /// these is protected by thermal pressure alone (D4).
    static let chain: [BatteryHeatSource] = [
        BatteryHeatSource(id: "gasGauge", source: "IOHIDEventSystem/gas-gauge-battery",
                          read: { HIDThermalReader.hottestBatteryCelsius() }),
        BatteryHeatSource(id: "smartBattery", source: "IORegistry/AppleSmartBattery/Temperature",
                          read: { BatteryHeat.smartBatteryCelsius() }),
        BatteryHeatSource(id: "smc", source: "AppleSMC/TB0T-TB2T", read: { SMCBatteryReader.hottestCelsius() }),
    ]
}

/// Picks the first source that reads valid. It picks again only while the lid is open (or before any pick), so a
/// closed-lid session never moves to another source: a chosen source that fails with the lid closed reports an error,
/// which stops the session. Used only by the sensor worker.
struct BatteryHeatChain {
    let sources: [BatteryHeatSource]
    private(set) var chosen: BatteryHeatSource?
    /// Sources the last pick tried and skipped, in order (for Details and `camlid diagnose`).
    private(set) var skipped: [String] = []
    private var picked = false

    init(sources: [BatteryHeatSource] = BatteryHeatSource.chain) { self.sources = sources }

    mutating func read(lidClosed: Bool, now: Double) -> TemperatureObservation {
        if let chosen, let value = chosen.read(), BatteryHeat.isValid(value) {
            return Self.observation(chosen, value, now)
        }
        if lidClosed, picked {
            return chosen == nil ? Self.none : TemperatureObservation(availability: "error", reasonCode: "batteryTemperatureReadFailed")
        }
        picked = true
        chosen = nil
        skipped = []
        for source in sources {
            if let value = source.read(), BatteryHeat.isValid(value) {
                chosen = source
                return Self.observation(source, value, now)
            }
            skipped.append(source.id)
        }
        return Self.none
    }

    static let none = TemperatureObservation(availability: "unsupported", reasonCode: "noBatteryTemperatureSource")

    private static func observation(_ source: BatteryHeatSource, _ value: Double, _ now: Double) -> TemperatureObservation {
        TemperatureObservation(valueCelsius: value, sensorID: source.id, displayName: "Battery", source: source.source,
                               sampledAtMonotonic: now, availability: "available")
    }
}
