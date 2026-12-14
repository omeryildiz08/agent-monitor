import Foundation

public struct AccountQuota: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let usedPercent: Double
        public let durationMinutes: Int?
        public let resetsAt: Date?

        public var remainingPercent: Double { 100 - usedPercent }

        public var title: String {
            guard let minutes = durationMinutes else { return "Kota penceresi" }
            if minutes == 10_080 { return "Haftalık" }
            if minutes % 1_440 == 0 { return "\(minutes / 1_440) gün" }
            if minutes % 60 == 0 { return "\(minutes / 60) saat" }
            return "\(minutes) dakika"
        }

        /// Kalan kotanın altına indiği en düşük uyarı eşiği.
        public var alertThreshold: Int? { [5, 20].first { remainingPercent <= Double($0) } }

        public func hasCurrentValue(at date: Date) -> Bool {
            resetsAt.map { $0 > date } ?? true
        }
    }

    public let observedAt: Date
    public let windows: [Window]

    public struct Alert: Equatable, Sendable {
        public let provider: AgentProvider
        public let window: Window
        public let threshold: Int
    }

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

    /// Claude Code’un `get_usage` yanıtını okur. Bu kaynak VS Code ve Terminal’den bağımsızdır.
    static func claudeUsage(from data: Data, observedAt: Date = .now) throws -> Self {
        let limits = try JSONDecoder().decode(ClaudeUsage.self, from: data).rateLimits
        let windows = [
            limits?.fiveHour?.makeWindow(id: "five_hour", duration: 300),
            limits?.sevenDay?.makeWindow(id: "seven_day", duration: 10_080),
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

    private struct ClaudeUsage: Decodable {
        let rateLimits: Limits?

        enum CodingKeys: String, CodingKey { case rateLimits = "rate_limits" }

        struct Limits: Decodable {
            let fiveHour: Limit?
            let sevenDay: Limit?

            enum CodingKeys: String, CodingKey {
                case fiveHour = "five_hour"
                case sevenDay = "seven_day"
            }
        }

        struct Limit: Decodable {
            let utilization: Double?
            let resetsAt: String?

            enum CodingKeys: String, CodingKey {
                case utilization
                case resetsAt = "resets_at"
            }

            func makeWindow(id: String, duration: Int) -> Window? {
                let formatter = ISO8601DateFormatter()
                let reset = resetsAt.flatMap { text -> Date? in
                    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    if let date = formatter.date(from: text) { return date }
                    formatter.formatOptions = [.withInternetDateTime]
                    return formatter.date(from: text)
                }
                return utilization.flatMap {
                    AccountQuota.window(
                        id: id, usage: min($0, 100), duration: duration, reset: reset?.timeIntervalSince1970
                    )
                }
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
