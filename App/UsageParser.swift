import Foundation

/// One quota bucket inside a model group (for example, 5-hour or weekly).
struct UsageBucket: Equatable, Identifiable {
    var id: String
    var name: String
    var window: String
    var description: String?
    var remainingFraction: Double
    var resetDate: Date?

    init(
        id: String,
        name: String,
        window: String,
        description: String? = nil,
        remainingFraction: Double,
        resetDate: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.window = window
        self.description = description
        self.remainingFraction = min(1.0, max(0.0, remainingFraction))
        self.resetDate = resetDate
    }

    var percentRemaining: Int {
        Int((remainingFraction * 100.0).rounded())
    }

    var percentUsed: Int {
        100 - percentRemaining
    }
}

/// A model group sharing quota buckets (for example, "Gemini Models").
struct UsageGroup: Equatable, Identifiable {
    var id: String { name }
    var name: String
    var description: String?
    var buckets: [UsageBucket]

    init(name: String, description: String? = nil, buckets: [UsageBucket]) {
        self.name = name
        self.description = description
        self.buckets = Self.sortBuckets(buckets)
    }

    /// Orders `5h` before `weekly` while preserving relative order for any other windows.
    private static func sortBuckets(_ buckets: [UsageBucket]) -> [UsageBucket] {
        buckets.enumerated().sorted { lhs, rhs in
            let lRank = windowRank(lhs.element.window)
            let rRank = windowRank(rhs.element.window)
            if lRank != rRank { return lRank < rRank }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func windowRank(_ window: String) -> Int {
        switch window.lowercased() {
        case "5h": return 0
        case "weekly": return 1
        default: return 2
        }
    }
}

/// Parsed `/usage` report from Antigravity CLI (`agy -p /usage --output-format json`).
struct UsageReport: Equatable {
    var groups: [UsageGroup]
    var description: String?

    var geminiGroup: UsageGroup? {
        groups.first { $0.name.localizedCaseInsensitiveContains("gemini") } ?? groups.first
    }

    var geminiFiveHour: UsageBucket? {
        guard let group = geminiGroup else { return nil }
        return group.buckets.first { $0.id == "gemini-5h" }
            ?? group.buckets.first { $0.window.lowercased() == "5h" }
    }

    var geminiWeekly: UsageBucket? {
        guard let group = geminiGroup else { return nil }
        return group.buckets.first { $0.id == "gemini-weekly" }
            ?? group.buckets.first { $0.window.lowercased() == "weekly" }
    }

    func primaryBucket(mode: MenuBarMode) -> UsageBucket? {
        let fallback = groups.first?.buckets.first
        switch mode {
        case .gemini5h:
            return geminiFiveHour ?? geminiWeekly ?? fallback
        case .geminiWeekly:
            return geminiWeekly ?? geminiFiveHour ?? fallback
        case .geminiHighest:
            let candidates = geminiGroup?.buckets ?? groups.flatMap(\.buckets)
            guard !candidates.isEmpty else { return fallback }
            // Buckets are already sorted with 5h before weekly; `>` preserves first on ties.
            return candidates.reduce(candidates[0]) { best, current in
                current.percentUsed > best.percentUsed ? current : best
            }
        }
    }
}

enum UsageParseError: Error, Equatable {
    case invalidJSON
    case cliError(String)
    case noUsageData
    case unexpectedFormat
}

/// Pure parsing of `agy -p /usage --output-format json` stdout. No I/O.
enum UsageParser {
    private struct Envelope: Decodable {
        var status: String?
        var error: String?
        var command: CommandPayload?
    }

    private struct CommandPayload: Decodable {
        var name: String?
        var data: UsageData?
    }

    private struct UsageData: Decodable {
        var description: String?
        var groups: [RawGroup]?
    }

    private struct RawGroup: Decodable {
        var name: String
        var description: String?
        var buckets: [RawBucket]
    }

    private struct RawBucket: Decodable {
        var id: String
        var name: String
        var description: String?
        var window: String
        var remainingFraction: Double
        var resetTime: String?

        enum CodingKeys: String, CodingKey {
            case id
            case name
            case description
            case window
            case remainingFraction = "remaining_fraction"
            case resetTime = "reset_time"
        }
    }

    static func parse(_ raw: String, now: Date = Date()) throws -> UsageReport {
        guard let data = raw.data(using: .utf8), !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw UsageParseError.invalidJSON
        }

        // Verify valid JSON first so schema mismatches report `.unexpectedFormat` instead of `.invalidJSON`.
        guard (try? JSONSerialization.jsonObject(with: data, options: [])) != nil else {
            throw UsageParseError.invalidJSON
        }

        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            throw UsageParseError.unexpectedFormat
        }

        guard let status = envelope.status else {
            throw UsageParseError.unexpectedFormat
        }

        if status != "SUCCESS" {
            throw UsageParseError.cliError(envelope.error ?? "Unknown error")
        }

        guard let rawGroups = envelope.command?.data?.groups, !rawGroups.isEmpty else {
            throw UsageParseError.noUsageData
        }

        let groups = rawGroups.map { rawGroup in
            let buckets = rawGroup.buckets.map { rawBucket in
                UsageBucket(
                    id: rawBucket.id,
                    name: rawBucket.name,
                    window: rawBucket.window,
                    description: rawBucket.description,
                    remainingFraction: rawBucket.remainingFraction,
                    resetDate: parseResetDate(rawBucket.resetTime)
                )
            }
            return UsageGroup(name: rawGroup.name, description: rawGroup.description, buckets: buckets)
        }

        let totalBuckets = groups.reduce(0) { $0 + $1.buckets.count }
        guard totalBuckets > 0 else {
            throw UsageParseError.noUsageData
        }

        return UsageReport(groups: groups, description: envelope.command?.data?.description)
    }

    static func parseResetDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let parsed = isoWithFractional.date(from: raw) ?? isoStandard.date(from: raw)
        guard let date = parsed, date.timeIntervalSince1970 > 1 else {
            return nil
        }
        return date
    }

    private static let isoStandard: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let isoWithFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
