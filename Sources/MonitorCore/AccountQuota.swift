import Foundation

public struct AccountQuota: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let usedPercent: Double
        public let durationMinutes: Int?
        public let resetsAt: Date?

        public var remainingPercent: Double { 100 - usedPercent }

        public func hasCurrentValue(at date: Date) -> Bool {
            resetsAt.map { $0 > date } ?? true
        }
    }

    public let observedAt: Date
    public let windows: [Window]

    public static func codex(from data: Data, observedAt: Date = .now) throws -> Self {
        let response = try JSONDecoder().decode(CodexResponse.self, from: data)
        let bucket = response.rateLimitsByLimitId?["codex"] ?? response.rateLimits
        let windows = [("primary", bucket?.primary), ("secondary", bucket?.secondary)].compactMap { id, window in
            window?.makeWindow(id: id)
        }
        return sorted(observedAt: observedAt, windows: windows)
    }

    public static func claude(from data: Data, observedAt: Date = .now) throws -> Self {
        let status = try JSONDecoder().decode(ClaudeStatus.self, from: data)
        let windows = [
            status.rateLimits?.fiveHour?.makeWindow(id: "five_hour", duration: 300),
            status.rateLimits?.sevenDay?.makeWindow(id: "seven_day", duration: 10_080),
        ].compactMap { $0 }
        return sorted(observedAt: observedAt, windows: windows)
    }

    private static func sorted(observedAt: Date, windows: [Window]) -> Self {
        Self(observedAt: observedAt, windows: windows.sorted {
            ($0.durationMinutes ?? Int.max) < ($1.durationMinutes ?? Int.max)
        })
    }

    private static func window(id: String, usage: Double, duration: Int?, reset: TimeInterval?) -> Window? {
        guard (0...100).contains(usage) else { return nil }
        return Window(
            id: id, usedPercent: usage,
            durationMinutes: duration.flatMap { $0 > 0 ? $0 : nil },
            resetsAt: reset.flatMap { $0 > 0 && $0.isFinite ? Date(timeIntervalSince1970: $0) : nil }
        )
    }

    private struct CodexResponse: Decodable {
        let rateLimits: Bucket?
        let rateLimitsByLimitId: [String: Bucket]?

        struct Bucket: Decodable {
            let primary: CodexWindow?
            let secondary: CodexWindow?
        }

        struct CodexWindow: Decodable {
            let usedPercent: Double
            let windowDurationMins: Int?
            let resetsAt: TimeInterval?

            func makeWindow(id: String) -> Window? {
                AccountQuota.window(id: id, usage: usedPercent, duration: windowDurationMins, reset: resetsAt)
            }
        }
    }

    private struct ClaudeStatus: Decodable {
        let rateLimits: Limits?

        enum CodingKeys: String, CodingKey { case rateLimits = "rate_limits" }

        struct Limits: Decodable {
            let fiveHour: ClaudeWindow?
            let sevenDay: ClaudeWindow?

            enum CodingKeys: String, CodingKey {
                case fiveHour = "five_hour"
                case sevenDay = "seven_day"
            }
        }

        struct ClaudeWindow: Decodable {
            let usedPercentage: Double?
            let resetsAt: TimeInterval?

            enum CodingKeys: String, CodingKey {
                case usedPercentage = "used_percentage"
                case resetsAt = "resets_at"
            }

            func makeWindow(id: String, duration: Int) -> Window? {
                usedPercentage.flatMap { AccountQuota.window(id: id, usage: $0, duration: duration, reset: resetsAt) }
            }
        }
    }
}
