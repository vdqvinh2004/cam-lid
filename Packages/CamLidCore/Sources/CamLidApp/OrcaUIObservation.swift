import Foundation
import CamLidCore

/// Labels from the Orca status component (version-agnostic), never terminal text.
enum OrcaUIState: String, Sendable {
    case working, waiting, idle, unknown
    init(statusLabel: String) {
        switch statusLabel {
        case "Working", "Monitoring background tasks": self = .working
        case "Waiting for input", "Needs attention": self = .waiting
        case "Idle", "Done": self = .idle
        default: self = .unknown
        }
    }
    var taskState: TaskState {
        switch self {
        case .working: .working
        case .waiting: .waiting
        case .idle: .idle
        case .unknown: .unknown
        }
    }
}

struct OrcaUIStatus: Sendable {
    let id: String
    let state: OrcaUIState
}

struct OrcaUISnapshot: Sendable {
    let statuses: [OrcaUIStatus]
    /// Traversal coverage only, not proof that unseen jobs or children ended.
    let complete: Bool
    let observedAt: Double
}

enum OrcaUIReadError: Error, Equatable {
    case permissionRequired, unavailable, incomplete, statusControlsUnavailable, capacity
    var code: String {
        switch self {
        case .permissionRequired: "accessibilityPermissionRequired"
        case .unavailable: "orcaUIUnavailable"
        case .incomplete: "orcaUIIncomplete"
        case .statusControlsUnavailable: "orcaUIStatusControlsUnavailable"
        case .capacity: "orcaUICapacity"
        }
    }
}

/// Fixed roles and finite geometry only; no names, values, descriptions or identities.
struct OrcaUIStructureStep: Sendable, Equatable, Codable {
    let depth: Int
    let role: String
    let frame: [Double]?

    init(depth: Int, role: String, rect: CGRect? = nil) {
        self.depth = depth
        let roles = ["AXWindow", "AXGroup", "AXWebArea", "AXScrollArea", "AXSplitGroup", "AXTabGroup",
                     "AXRadioButton", "AXTab", "AXButton", "AXImage", "AXTextArea", "AXTextField", "AXStaticText"]
        self.role = roles.contains(role) ? role : "other"
        if let rect, [rect.minX, rect.minY, rect.width, rect.height].allSatisfy({ $0.isFinite }) {
            frame = [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]
        } else { frame = nil }
    }
}

/// Fixed stage/counters only. Never retain labels, text, titles or AX object IDs.
struct OrcaUIReadDiagnostics: Sendable, Equatable {
    var stage = "notRead"
    var nodesVisited = 0
    var axError: Int32?
    var arrayCount: Int?
    var ancestorPath: [OrcaUIStructureStep] = []
}

/// Bounded stable tab observations. Missing or failed reads invalidate idle too.
struct OrcaUITracker {
    /// Sequences start over in a new epoch. The store never closes a gap it rejected, so after a rejection the tracker
    /// restarts in a new epoch, which the store takes as a fresh run (its epoch reset).
    private(set) var epoch: Int
    private var sequences: [String: Int] = [:]
    private var lastStates: [String: OrcaUIState] = [:]

    init(epoch: Int = 0) { self.epoch = epoch }

    /// The known runs stay, so the next snapshot reports each one again in the new epoch (unknown when it is missing).
    mutating func restart() {
        epoch += 1
        sequences = [:]
    }
    mutating func consume(_ snapshot: OrcaUISnapshot, now: Double) throws -> [NormalizedEvent] {
        let age = now - snapshot.observedAt
        guard now.isFinite, age.isFinite, age >= 0, age <= 1,
              snapshot.statuses.count <= OrcaPoller.maximumAgents else { throw OrcaUIReadError.incomplete }
        var current: [String: OrcaUIState] = [:]
        for row in snapshot.statuses {
            try validateID(row.id)
            guard current.updateValue(row.state, forKey: row.id) == nil else { throw OrcaUIReadError.incomplete }
        }
        let ids = Set(sequences.keys).union(lastStates.keys).union(current.keys)
        guard ids.count <= 2 * OrcaPoller.maximumAgents else { throw OrcaUIReadError.capacity }
        var next = sequences
        var states = lastStates
        var events: [NormalizedEvent] = []
        for id in ids.sorted() {
            let state = snapshot.complete ? current[id] ?? .unknown : .unknown
            // Repeated loss is not fresh evidence and must not resurrect retired runs.
            if state == .unknown && states[id] == .unknown { continue }
            let sequence = next[id, default: 0]
            guard sequence < Int.max - 1 else { throw OrcaUIReadError.capacity }
            events.append(try NormalizedEvent(provider: "orca", sessionID: "outside-ui", runID: id,
                state: state.taskState, evidenceKind: .lifecycle, confidence: .inferred,
                sequence: sequence, epoch: epoch, receivedMonotonic: now))
            next[id] = sequence + 1
            states[id] = state
        }
        if snapshot.complete {
            // A pane a full report no longer lists has closed: forget it once its unknown is out, or every pane ever
            // opened would count against the capacity and Orca would stop being read after a day of agents.
            // shortcut: a forgotten pane listed again restarts at sequence 0, which the store refuses once and the app
            // answers with a new epoch; remember retired ids if Orca starts reusing pane keys.
            for id in ids where current[id] == nil && states[id] == .unknown { next[id] = nil; states[id] = nil }
        }
        sequences = next
        lastStates = states
        return events
    }
}
