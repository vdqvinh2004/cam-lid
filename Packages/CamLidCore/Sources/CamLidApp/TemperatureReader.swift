import CamLidCore
import CamLidSensors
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
