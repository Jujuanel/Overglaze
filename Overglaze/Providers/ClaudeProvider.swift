import Foundation

/// Claude usage, read from the responses Claude Desktop keeps in its HTTP
/// cache (docs/usage-sources.md「三、Claude Desktop」).
nonisolated struct ClaudeProvider: Sendable {
    static let allModelsPoolID = "all"

    private static let cache = ClaudeDesktopCache()

    @concurrent func fetch() async -> ClaudeDesktopCache.Result {
        Self.cache.read()
    }

    // MARK: - Usage body parsing

    static func pools(from body: [String: Any]) -> [UsagePool] {
        func window(_ value: Any?, _ kind: UsageWindow.Kind) -> UsageWindow? {
            guard let object = value as? [String: Any], let used = number(object["utilization"]) else { return nil }
            return UsageWindow(kind: kind, usedPercent: used, resetsAt: date(object["resets_at"]))
        }

        var fiveHour = window(body["five_hour"], .fiveHour)
        var weekly = window(body["seven_day"], .weekly)

        let limits = body["limits"] as? [[String: Any]] ?? []
        if fiveHour == nil,
           let session = limits.first(where: { $0["kind"] as? String == "session" }),
           let used = number(session["percent"]) {
            fiveHour = UsageWindow(kind: .fiveHour, usedPercent: used, resetsAt: date(session["resets_at"]))
        }
        if weekly == nil,
           let allWeek = limits.first(where: { $0["kind"] as? String == "weekly_all" }),
           let used = number(allWeek["percent"]) {
            weekly = UsageWindow(kind: .weekly, usedPercent: used, resetsAt: date(allWeek["resets_at"]))
        }

        var pools = [UsagePool(id: allModelsPoolID, name: "全模型", fiveHour: fiveHour, weekly: weekly)]
        for (key, name) in [("seven_day_sonnet", "Sonnet"), ("seven_day_opus", "Opus")] {
            if let modelWeekly = window(body[key], .weekly) {
                pools.append(UsagePool(id: key, name: name, weekly: modelWeekly))
            }
        }
        for limit in limits where limit["kind"] as? String == "weekly_scoped" {
            let model = (limit["scope"] as? [String: Any])?["model"] as? [String: Any]
            guard let name = (model?["display_name"] as? String)?.trimmingCharacters(in: .whitespaces),
                  !name.isEmpty, let used = number(limit["percent"]) else { continue }
            pools.append(UsagePool(id: "model:\(name)", name: name,
                                   weekly: UsageWindow(kind: .weekly, usedPercent: used, resetsAt: date(limit["resets_at"]))))
        }
        return pools.filter { !$0.windows.isEmpty }
    }

    /// `is Bool` also matches the NSNumbers 0 and 1 that JSONSerialization
    /// makes from numbers, so JSON booleans are told apart by their CF type.
    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }

    /// The endpoint sends ISO 8601 strings; older payloads sent epoch seconds.
    private static func date(_ value: Any?) -> Date? {
        if let seconds = number(value) { return Date(timeIntervalSince1970: seconds) }
        guard let string = value as? String else { return nil }
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return precise.date(from: string) ?? ISO8601DateFormatter().date(from: string)
    }
}
