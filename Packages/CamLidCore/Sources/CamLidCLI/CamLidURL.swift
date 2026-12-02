import Foundation

/// Spec 039 D2: the `camlid://` URLs. Any app or web page can open one, so the grammar is closed: start (Auto or Timed),
/// stop, toggle. Nothing else is read: no settings, no helper, no closed lid, no replacing a running session, and no
/// duration past the session limit.
public enum CamLidURL {
    public enum Action: Sendable, Equatable {
        /// Timed carries whole minutes; Auto carries nil.
        case start(mode: RequestedModeName, minutes: Int?)
        case stop
        case toggle
    }

    public enum RequestedModeName: String, Sendable, Equatable { case auto, timed }

    /// The action, or the refusal reason Activity records.
    public static func parse(_ text: String, runCapMinutes: Int, now: Date = Date(), calendar: Calendar = .current)
        -> Result<Action, URLRefusal> {
        guard text.utf8.count <= 256, let parts = URLComponents(string: text), parts.scheme?.lowercased() == "camlid",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/", let host = parts.host?.lowercased() else { return .failure(.invalidURL) }
        let items = parts.queryItems ?? []
        var query: [String: String] = [:]
        for item in items {
            guard let value = item.value, query[item.name] == nil else { return .failure(.invalidParameter) }
            query[item.name] = value
        }
        switch host {
        case "stop", "toggle":
            guard query.isEmpty else { return .failure(.invalidParameter) }
            return .success(host == "stop" ? .stop : .toggle)
        case "start":
            guard Set(query.keys).isSubset(of: ["mode", "minutes", "hours", "until"]),
                  let mode = RequestedModeName(rawValue: query["mode"] ?? "auto") else { return .failure(.invalidParameter) }
            let lengths = ["minutes", "hours", "until"].compactMap { query[$0] }
            if mode == .auto { return lengths.isEmpty ? .success(.start(mode: .auto, minutes: nil)) : .failure(.invalidParameter) }
            guard lengths.count == 1 else { return .failure(.invalidParameter) }
            let minutes: Int?
            if let raw = query["minutes"] { minutes = wholeNumber(raw) }
            else if let raw = query["hours"] { minutes = wholeNumber(raw).flatMap { $0 <= 8 ? $0 * 60 : nil } }
            else { minutes = DurationText.minutesUntil(query["until"] ?? "", now: now, calendar: calendar) }
            guard let minutes, TimerRules.minutes.contains(minutes) else { return .failure(.invalidDuration) }
            guard minutes <= runCapMinutes else { return .failure(.durationOverLimit) }
            return .success(.start(mode: .timed, minutes: minutes))
        default:
            return .failure(.unknownAction)
        }
    }

    private static func wholeNumber(_ raw: String) -> Int? {
        guard (1...3).contains(raw.count), raw.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(raw)
    }
}

/// Why a `camlid://` URL was refused. The raw value is recorded in Activity.
public enum URLRefusal: String, Error, Sendable, Equatable {
    case invalidURL = "urlInvalid", unknownAction = "urlUnknownAction", invalidParameter = "urlInvalidParameter"
    case invalidDuration = "urlInvalidDuration", durationOverLimit = "urlDurationOverLimit"
}
