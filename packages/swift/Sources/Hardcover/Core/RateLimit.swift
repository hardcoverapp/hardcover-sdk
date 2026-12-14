import Foundation

/// The allowance the gateway reported with a response.
public struct RateLimitState: Sendable, Hashable, Codable {
    public struct Burst: Sendable, Hashable, Codable {
        public var limit: Int?
        public var perMinute: Double?
        public var remaining: Int?
        public var resetSeconds: Int?
    }

    public struct Daily: Sendable, Hashable, Codable {
        public var limit: Int?
        public var remaining: Int?
        public var resetSeconds: Int?
    }

    public var tier: String?
    public var burst: Burst?
    public var daily: Daily?
}

/// Parses the gateway's rate-limit headers:
///
///     RateLimit-Policy: "<Tier>";q=60;w=60;burst=10, "daily";q=5000;w=86400
///     RateLimit:        "<Tier>";r=9;t=1, "daily";r=4999;t=86000
///
/// Once the daily cap is spent, the tier entry is dropped from RateLimit.
enum RateLimitHeaders {
    typealias Params = [String: Int]

    static func parse(_ headers: [String: String], now: Date = Date()) -> RateLimitState? {
        let policy = parseList(headers["ratelimit-policy"])
        let current = parseList(headers["ratelimit"])

        guard policy.isEmpty, current.isEmpty else { return fromLists(policy: policy, current: current) }

        return fromLegacy(headers, now: now)
    }

    private static func fromLists(policy: [(name: String, params: Params)], current: [(name: String, params: Params)]) -> RateLimitState {
        var state = RateLimitState()

        let policyByName = Dictionary(policy.map { ($0.name, $0.params) }, uniquingKeysWith: { $1 })
        let currentByName = Dictionary(current.map { ($0.name, $0.params) }, uniquingKeysWith: { $1 })

        for name in (policy + current).map(\.name) {
            let limits = policyByName[name] ?? [:]
            let values = currentByName[name] ?? [:]

            if name == "daily" {
                state.daily = .init(limit: limits["q"], remaining: values["r"], resetSeconds: values["t"])
                continue
            }

            let minutes = Double(limits["w"] ?? 60) / 60
            let perMinute = limits["q"].flatMap { $0 == 0 ? nil : Double($0) / minutes }

            state.tier = name
            state.burst = .init(limit: limits["burst"], perMinute: perMinute, remaining: values["r"], resetSeconds: values["t"])
        }

        return state
    }

    // The older X-RateLimit-* headers, whose resets are epoch seconds.
    private static func fromLegacy(_ headers: [String: String], now: Date) -> RateLimitState? {
        let limit = number(headers["x-ratelimit-limit"])
        let dailyLimit = number(headers["x-ratelimit-daily-limit"])
        if limit == nil, dailyLimit == nil { return nil }

        let nowSeconds = Int(now.timeIntervalSince1970)
        func resetIn(_ header: String) -> Int? { number(headers[header]).map { max(0, $0 - nowSeconds) } }

        // The daily headers are left out when the app's requests don't count against a daily budget.
        let daily = dailyLimit.map {
            RateLimitState.Daily(limit: $0, remaining: number(headers["x-ratelimit-daily-remaining"]), resetSeconds: resetIn("x-ratelimit-daily-reset"))
        }

        return RateLimitState(
            burst: .init(limit: limit, remaining: number(headers["x-ratelimit-remaining"]), resetSeconds: resetIn("x-ratelimit-reset")),
            daily: daily
        )
    }

    private static func parseList(_ header: String?) -> [(name: String, params: Params)] {
        splitUnquoted(header ?? "", ",").compactMap { item in
            let parts = splitUnquoted(item, ";")

            var name = parts[0].trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("\"") { name.removeFirst() }
            if name.hasSuffix("\"") { name.removeLast() }
            guard !name.isEmpty else { return nil }

            var params: Params = [:]
            for pair in parts.dropFirst() {
                let sides = pair.split(separator: "=", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                guard sides.count >= 2, !sides[0].isEmpty, let value = number(sides[1]) else { continue }
                params[sides[0].lowercased()] = value
            }

            return (name, params)
        }
    }

    private static func splitUnquoted(_ text: String, _ separator: Character) -> [String] {
        var parts = [""]
        var quoted = false

        for character in text {
            if character == "\"" { quoted.toggle() }

            if character == separator, !quoted {
                parts.append("")
            } else {
                parts[parts.count - 1].append(character)
            }
        }

        return parts
    }

    // Non-negative integers up to 2^53 - 1, the range every SDK shares.
    private static func number(_ text: String?) -> Int? {
        guard let text, !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        guard let value = Int(text), value <= 9_007_199_254_740_991 else { return nil }
        return value
    }
}
