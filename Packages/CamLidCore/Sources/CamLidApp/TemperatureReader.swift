import CamLidCore
import CoreFoundation
import Darwin
import Foundation

/// Qualified numerical CPU-die source for this host family (Mac16,12/macOS 27).
///
/// Interface: IOHIDEventSystemClient thermal matching {PrimaryUsagePage 0xff00,
/// PrimaryUsage 5}, temperature event (type 15) float field. Entry points are
/// resolved at runtime (dlopen/dlsym); anything missing degrades to
/// `.unsupported` (L12 version-change residual). No privileges, no writes.
/// Quantity: hottest CPU die ("PMU tdie*") valid in (0, 125)°C — unpopulated
/// sensors read negative and are rejected; battery/NAND/ALS/composite entries
/// are never selected. Two independent menu-bar apps corroborate live silicon
/// temps on this host (their composites track a hotter point, ~8–11°C above
/// hottest-die; documented definitional offset). Load-tracking verified:
/// hottest die rises under CPU load and falls on cooldown; full enumeration
/// measures ~64ms, inside the 200ms off-main sensor budget; later reads use only the die sensors (~20ms).
public enum TemperatureReader {
    public static func read() -> TemperatureObservation {
        guard let sample = HIDThermalReader.hottestDieSample() else { return .unsupported }
        // ContinuousTime matches the LiveSensors/HealthMonitor clock domain.
        // systemUptime was used here before and diverged by accumulated sleep time,
        // permanently marking readings stale. Never mix sensor timestamp domains.
        return TemperatureObservation(
            valueCelsius: sample.value,
            sensorID: sample.sensor,
            displayName: "CPU die (hottest)",
            source: HIDThermalReader.source,
            sampledAtMonotonic: ContinuousTime.now,
            availability: "available"
        )
    }
}

enum HIDThermalReader {
    static let source = "IOHIDEventSystem/PrimaryUsagePage-0xff00-Usage-5/PMU-tdie"
    static func isValidDieReading(_ value: Double) -> Bool { value.isFinite && value > 0 && value < 125 }
    static func isDieSensor(named name: String) -> Bool {
        name.hasPrefix("PMU") && name.contains("tdie")
    }
    /// Spec 034 source 1: the battery pack's own sensors (six on Mac17,3).
    static func isBatterySensor(named name: String) -> Bool { name == "gas gauge battery" }

    /// Pure selection seam (unit-tested): hottest valid CPU die sensor, if any.
    static func selectHottestDie(in services: [(name: String, value: Double)]) -> (name: String, value: Double)? {
        services.filter { isDieSensor(named: $0.name) && isValidDieReading($0.value) }
            .max(by: { $0.value < $1.value })
    }

    /// The client and the die sensors found by the first full read. A full read enumerates every thermal service and
    /// reads each name (9.2 ms of CPU, 64 ms in all, measured 2026-12-01 on 47 services); later reads copy only the 24 die
    /// sensors' events (1.3 ms of CPU, 20 ms). One serialized caller, the sensor worker; the lock only guards the cache.
    private static let lock = NSLock()
    typealias Sensors = (api: API, client: AnyObject, dies: [(name: String, service: AnyObject)], batteries: [AnyObject])
    nonisolated(unsafe) private static var opened: Sensors?

    /// Live read. Every failure mode returns nil (caller reports `.unsupported`).
    static func hottestDieSample() -> (sensor: String, value: Double)? {
        lock.lock(); defer { lock.unlock() }
        if opened == nil { opened = openDieSensors() }
        guard let state = opened else { return nil }
        let found = state.dies.compactMap { die -> (name: String, value: Double)? in
            value(of: die.service, state.api).map { (name: die.name, value: $0) }
        }
        // No valid die reading (sensors gone or changed): enumerate again on the next read.
        guard let best = selectHottestDie(in: found) else { opened = nil; return nil }
        return (sensor: best.name, value: best.value)
    }

    /// Hottest valid "gas gauge battery" reading, or nil when this Mac publishes none or none reads valid.
    static func hottestBatteryCelsius() -> Double? {
        lock.lock(); defer { lock.unlock() }
        if opened == nil { opened = openDieSensors() }
        guard let state = opened else { return nil }
        return state.batteries.compactMap { value(of: $0, state.api) }.filter(BatteryHeatSource.isValid).max()
    }

    private static func value(of service: AnyObject, _ api: API) -> Double? {
        let pointer = Unmanaged.passUnretained(service).toOpaque()
        guard let event = api.copyEvent(pointer, 15, 0, 0)?.takeRetainedValue() else { return nil }
        return api.floatValue(event, 0xF0000)
    }

    /// IOKit stays loaded and the client open for the life of the app, so the die sensors can be read again cheaply.
    private static func openDieSensors() -> Sensors? {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/Versions/A/IOKit", RTLD_LAZY) else { return nil }
        guard let api = API(handle: handle), let client = api.create(kCFAllocatorDefault)?.takeRetainedValue() else {
            dlclose(handle); return nil
        }
        let match = NSMutableDictionary()
        match["PrimaryUsagePage"] = NSNumber(value: 0xff00)
        match["PrimaryUsage"] = NSNumber(value: 5)
        api.setMatching(client, match)
        guard let services = api.copyServices(client)?.takeRetainedValue() as? NSArray else { return nil }
        var dies: [(name: String, service: AnyObject)] = []
        var batteries: [AnyObject] = []
        for raw in services {
            let service = raw as AnyObject
            guard let name = api.copyProperty(Unmanaged.passUnretained(service).toOpaque(), "Product" as CFString)?
                    .takeRetainedValue() as? String else { continue }
            if isDieSensor(named: name) { dies.append((name: name, service: service)) }
            if isBatterySensor(named: name) { batteries.append(service) }
        }
        return dies.isEmpty && batteries.isEmpty ? nil : (api: api, client: client, dies: dies, batteries: batteries)
    }

    struct API {
        var create: @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
        var setMatching: @convention(c) (AnyObject?, CFDictionary?) -> Void
        var copyServices: @convention(c) (AnyObject?) -> Unmanaged<NSArray>?
        var copyProperty: @convention(c) (UnsafeRawPointer?, CFString) -> Unmanaged<AnyObject>?
        var copyEvent: @convention(c) (UnsafeRawPointer?, UInt32, Int64, Int32) -> Unmanaged<AnyObject>?
        var floatValue: @convention(c) (AnyObject?, UInt32) -> Double

        init?(handle: UnsafeMutableRawPointer) {
            func sym<T>(_ name: String) -> T? {
                guard let p = dlsym(handle, name) else { return nil }
                return unsafeBitCast(p, to: T.self)
            }
            guard let create: @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>? =
                    sym("IOHIDEventSystemClientCreate"),
                  let setMatching: @convention(c) (AnyObject?, CFDictionary?) -> Void =
                    sym("IOHIDEventSystemClientSetMatching"),
                  let copyServices: @convention(c) (AnyObject?) -> Unmanaged<NSArray>? =
                    sym("IOHIDEventSystemClientCopyServices"),
                  let copyProperty: @convention(c) (UnsafeRawPointer?, CFString) -> Unmanaged<AnyObject>? =
                    sym("IOHIDServiceClientCopyProperty"),
                  let copyEvent: @convention(c) (UnsafeRawPointer?, UInt32, Int64, Int32) -> Unmanaged<AnyObject>? =
                    sym("IOHIDServiceClientCopyEvent"),
                  let floatValue: @convention(c) (AnyObject?, UInt32) -> Double =
                    sym("IOHIDEventGetFloatValue") else { return nil }
            self.create = create
            self.setMatching = setMatching
            self.copyServices = copyServices
            self.copyProperty = copyProperty
            self.copyEvent = copyEvent
            self.floatValue = floatValue
        }
    }
}
