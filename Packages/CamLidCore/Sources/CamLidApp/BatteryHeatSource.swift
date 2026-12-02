import CamLidCore
import Foundation
import IOKit

/// Spec 034 D1: one battery temperature source. All read without privileges and never write.
struct BatteryHeatSource: Sendable {
    let id: String
    let source: String
    let read: @Sendable () -> Double?

    static func isValid(_ celsius: Double) -> Bool { celsius.isFinite && celsius > 0 && celsius < 100 }

    /// The chain's order. Source 4 (die proxy) joins once T004 has measured its thresholds; until then a Mac without
    /// these is protected by thermal pressure alone (D4).
    static let chain: [BatteryHeatSource] = [
        BatteryHeatSource(id: "gasGauge", source: "IOHIDEventSystem/gas-gauge-battery",
                          read: { HIDThermalReader.hottestBatteryCelsius() }),
        BatteryHeatSource(id: "smartBattery", source: "IORegistry/AppleSmartBattery/Temperature",
                          read: { smartBatteryCelsius() }),
        BatteryHeatSource(id: "smc", source: "AppleSMC/TB0T-TB2T", read: { SMCBatteryReader.hottestCelsius() }),
    ]

    /// Hundredths of a degree on the builds that publish it (none on macOS 27.0.1, Mac17,3).
    static func smartBatteryCelsius() -> Double? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, "Temperature" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber
        return value.map { $0.doubleValue / 100 }.flatMap { isValid($0) ? $0 : nil }
    }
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
        if let chosen, let value = chosen.read(), BatteryHeatSource.isValid(value) {
            return Self.observation(chosen, value, now)
        }
        if lidClosed, picked {
            return chosen == nil ? Self.none : TemperatureObservation(availability: "error", reasonCode: "batteryTemperatureReadFailed")
        }
        picked = true
        chosen = nil
        skipped = []
        for source in sources {
            if let value = source.read(), BatteryHeatSource.isValid(value) {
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

/// Spec 034 source 3: SMC battery keys over the `AppleSMC` user client (selector 2, the 80-byte `SMCKeyData_t`).
/// T003, 2026-12-02: opens without root on Mac17,3; `TB0T`–`TB2T` are `flt` and match the gas gauge within 1 °C.
enum SMCBatteryReader {
    static let keys = ["TB0T", "TB1T", "TB2T"]

    static func hottestCelsius() -> Double? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
        defer { IOServiceClose(connection) }
        return keys.compactMap { read($0, connection) }.filter(BatteryHeatSource.isValid).max()
    }

    private static func read(_ key: String, _ connection: io_connect_t) -> Double? {
        let code = fourCC(key)
        var info = KeyData(key: code, data8: 9)   // read key info
        guard call(&info, connection) else { return nil }
        var value = KeyData(key: code, data8: 5)  // read bytes
        value.info.dataSize = info.info.dataSize
        guard call(&value, connection) else { return nil }
        return withUnsafeBytes(of: value.bytes) { bytes in
            switch info.info.dataType {
            case fourCC("flt "): Double(bytes.load(as: Float.self))
            case fourCC("sp78"): Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256
            default: nil
            }
        }
    }

    private static func call(_ data: inout KeyData, _ connection: io_connect_t) -> Bool {
        var output = KeyData()
        var size = MemoryLayout<KeyData>.stride
        let result = IOConnectCallStructMethod(connection, 2, &data, MemoryLayout<KeyData>.stride, &output, &size)
        data = output
        return result == KERN_SUCCESS && output.result == 0
    }

    static func fourCC(_ text: String) -> UInt32 { text.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    /// The C layout of `SMCKeyData_t`; `KeyInfo` is padded to 12 bytes as in C, so the whole is 80 bytes.
    struct KeyInfo { var dataSize: UInt32 = 0; var dataType: UInt32 = 0; var attributes: UInt8 = 0; var pad: (UInt8, UInt8, UInt8) = (0, 0, 0) }
    struct KeyData {
        var key: UInt32 = 0
        var version: (UInt8, UInt8, UInt8, UInt8, UInt16) = (0, 0, 0, 0, 0)
        var limits: (UInt16, UInt16, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0)
        var info = KeyInfo()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
        init(key: UInt32 = 0, data8: UInt8 = 0) { self.key = key; self.data8 = data8 }
    }
}
