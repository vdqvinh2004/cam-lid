import Foundation
import IOKit

/// Spec 034: the battery heat sources, in the app chain's order (D1). The app keeps its pick and its rules; the helper
/// reads the first valid source as its backstop (D6). T001, 2026-12-03: a root LaunchDaemon reads sources 1 and 3.
public enum BatteryHeat {
    public static func isValid(_ celsius: Double) -> Bool { celsius.isFinite && celsius > 0 && celsius < 100 }

    /// Source 1, then 2, then 3: the first that reads valid, or nil.
    public static func firstValidCelsius() -> Double? {
        HIDThermalReader.hottestBatteryCelsius() ?? smartBatteryCelsius() ?? SMCBatteryReader.hottestCelsius()
    }

    /// Hundredths of a degree on the builds that publish it (none on macOS 27.0.1, Mac17,3).
    public static func smartBatteryCelsius() -> Double? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, "Temperature" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber
        return value.map { $0.doubleValue / 100 }.flatMap { isValid($0) ? $0 : nil }
    }
}

/// Spec 034 source 3: SMC battery keys over the `AppleSMC` user client (selector 2, the 80-byte `SMCKeyData_t`).
/// T003, 2026-12-02: opens without root on Mac17,3; `TB0T`–`TB2T` are `flt` and match the gas gauge within 1 °C.
public enum SMCBatteryReader {
    static let keys = ["TB0T", "TB1T", "TB2T"]

    public static func hottestCelsius() -> Double? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
        defer { IOServiceClose(connection) }
        return keys.compactMap { read($0, connection) }.filter(BatteryHeat.isValid).max()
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
