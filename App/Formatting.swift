import Foundation

enum Formatting {
    static func countdown(to target: Date, from now: Date) -> String {
        let secs = max(0, Int(target.timeIntervalSince(now)))
        let d = secs / 86400
        let h = (secs % 86400) / 3600
        let m = (secs % 3600) / 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return m > 0 ? "\(m)m" : "<1m"
    }

    static func relativeAge(of date: Date, now: Date) -> String {
        let secs = max(0, Int(now.timeIntervalSince(date)))
        if secs < 60 { return "just now" }
        if secs < 3600 { return "\(secs / 60)m ago" }
        if secs < 86400 { return "\(secs / 3600)h ago" }
        return "\(secs / 86400)d ago"
    }

    static func resetLine(
        for bucket: UsageBucket,
        now: Date,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String? {
        guard let d = bucket.resetDate else { return nil }
        if d <= now { return "Reset time has passed" }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = timeZone
        f.setLocalizedDateFormatFromTemplate(cal.isDate(d, inSameDayAs: now) ? "jmm" : "MMMd jmm")
        return "Resets in \(countdown(to: d, from: now)) (\(f.string(from: d)))"
    }

    static func windowTitle(for bucket: UsageBucket) -> String {
        switch bucket.window.lowercased() {
        case "5h": return "5-hour limit"
        case "weekly": return "Weekly limit"
        default: return bucket.name
        }
    }

    static func modelsList(from groupDescription: String?) -> String? {
        guard let raw = groupDescription else { return nil }
        let prefix = "Models within this group:"
        let trimmed: String
        if raw.hasPrefix(prefix) {
            trimmed = String(raw.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed.isEmpty ? nil : trimmed
    }
}
