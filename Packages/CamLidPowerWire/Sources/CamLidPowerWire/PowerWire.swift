import Foundation

public struct PowerRequest: Codable, Sendable {
    public enum Operation: String, Codable, Sendable { case inspect, acquire, renew, release }
    /// How an `acquire` keeps the closed Mac awake (ADR 0003). Absent means `standard`, so older clients keep working.
    public enum Mechanism: String, Codable, Sendable { case standard, strict }
    public var version = 1
    public let operation: Operation
    public var token: UUID?
    public var sequence: UInt64?
    public var sessionSeconds: Int?
    public var mechanism: Mechanism?
    /// On `acquire`: the user allows closed lid on battery down to this percent (10–50). Absent means the charger
    /// is required, as for older clients.
    public var batteryFloorPercent: Int?
    /// On `acquire` and `renew` (spec 038): turn on the battery profile's Low Power Mode while the lid is closed on
    /// battery, if it is off. Absent means no, as for older clients; a renewal may change it.
    public var lowPowerWhileClosed: Bool?

    public init(operation: Operation, token: UUID? = nil, sequence: UInt64? = nil,
                sessionSeconds: Int? = nil, mechanism: Mechanism? = nil, batteryFloorPercent: Int? = nil,
                lowPowerWhileClosed: Bool? = nil) {
        self.operation = operation
        self.token = token
        self.sequence = sequence
        self.sessionSeconds = sessionSeconds
        self.mechanism = mechanism
        self.batteryFloorPercent = batteryFloorPercent
        self.lowPowerWhileClosed = lowPowerWhileClosed
    }
}

public struct PowerReply: Codable, Sendable {
    public let accepted: Bool
    public let state: String
    public let reason: String
    public let token: UUID?
    public let leaseRemainingSeconds: Double?
    public let sessionRemainingSeconds: Double?
    public let mutationAttempted: Bool
    public let mechanismFamily: String?
    /// Spec 038: `on`, `off`, `userOn`, `changedElsewhere` or `unavailable` (`LowPowerControl.Report`). Absent from a
    /// helper without the feature, so the app can say it needs a reinstall.
    public let lowPower: String?
    // This implementation is a competitor-style candidate, never qualification evidence.
    public private(set) var qualifiedClosedLidProtection = false

    public init(accepted: Bool, state: String, reason: String, token: UUID? = nil,
                leaseRemainingSeconds: Double? = nil, sessionRemainingSeconds: Double? = nil,
                mutationAttempted: Bool = false, mechanismFamily: String? = nil, lowPower: String? = nil) {
        self.accepted = accepted
        self.state = state
        self.reason = reason
        self.token = token
        self.leaseRemainingSeconds = leaseRemainingSeconds
        self.sessionRemainingSeconds = sessionRemainingSeconds
        self.mutationAttempted = mutationAttempted
        self.mechanismFamily = mechanismFamily
        self.lowPower = lowPower
    }
}
