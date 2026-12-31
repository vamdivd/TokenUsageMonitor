import Foundation

/// The requested speed recorded by Codex. Missing tiers never imply Standard.
enum CodexSpeed: String, Codable {
    case standard, fast, ultrafast

    init?(tier: Any?) {
        switch (tier as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "priority", "fast": self = .fast
        case "default", "standard": self = .standard
        case "ultrafast": self = .ultrafast
        default: return nil
        }
    }

    var name: String {
        switch self {
        case .standard: return "标准"
        case .fast: return "快速"
        case .ultrafast: return "极速"
        }
    }

    static func canonicalModel(_ raw: String) -> String {
        var m = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let r = m.range(of: #"-\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) {
            m.removeSubrange(r)
        } else if let r = m.range(of: #"-\d{8}$"#, options: .regularExpression) {
            m.removeSubrange(r)
        }
        for suffix in ["-preview", "-latest"] where m.hasSuffix(suffix) && m.count > suffix.count {
            m.removeLast(suffix.count)
        }
        return m
    }

    // Included usage, not purchased credits or API pricing.
    // https://learn.chatgpt.com/docs/pricing?codex-pricing-speed=fast (2026-12-26)
    func multiplier(model: String, plan: String, date: Date) -> Double? {
        if self == .standard { return 1 }
        let normalizedPlan = plan.lowercased().filter { $0.isLetter || $0.isNumber }
        guard ["pro", "prolite", "pro100", "pro200", "pro500", "plus", "business", "team", "edu", "enterprise"].contains(normalizedPlan)
        else { return nil }
        let model = Self.canonicalModel(model)
        if self == .fast {
            // The Business & Team 1x fast promotion runs through December 31, 2026 PT,
            // after which standard model-tier fast multipliers apply.
            if (normalizedPlan == "business" || normalizedPlan == "team") && date.timeIntervalSince1970 < 1_798_790_400 {
                return 1
            }
            switch model {
            case "gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol": return 2
            case "gpt-6.1-sol", "gpt-6.1-terra", "gpt-6-astra", "gpt-6-sol", "gpt-6-luna": return 2.5
            default: return nil
            }
        }
        switch model {
        case "gpt-6.2-astra", "gpt-6.2-sol": return 6
        case "gpt-6-astra", "gpt-6.1-sol": return 8
        default: return nil
        }
    }
}

/// Per-rollout state, also stored at the byte offset used for incremental scans.
struct CodexSpeedContext: Codable {
    private struct Setting: Codable {
        let time: Date
        let model: String?
        let speed: CodexSpeed?
    }
    private var settings: [String: Setting] = [:]

    mutating func apply(_ fields: [String: Any], thread: String, at time: Date) {
        settings[thread] = Setting(time: time, model: fields["model"] as? String,
                                   speed: CodexSpeed(tier: fields["service_tier"]))
    }

    func resolve(_ payload: [String: Any], usage: [String: Any], session: String,
                 model: String, at time: Date) -> CodexSpeed? {
        if let explicit = usage["service_tier"] ?? payload["service_tier"] {
            return CodexSpeed(tier: explicit)
        }
        let thread = payload["thread_id"] as? String ?? session
        guard let state = settings[thread], state.time <= time,
              state.model == nil || state.model == model else { return nil }
        return state.speed
    }
}

/// Raw counts stay intact. Normalize each request separately, before taking
/// medians, excluding cache, or rolling several models up into one period.
struct SpeedTotals: Codable {
    private(set) var rawTokens: Int64 = 0
    private(set) var standardTokens: Int64 = 0
    private(set) var fastTokens: Int64 = 0
    private(set) var ultrafastTokens: Int64 = 0
    private(set) var unknownTokens: Int64 = 0
    private(set) var fastFresh: Int64 = 0
    private(set) var fastCalls = 0
    private(set) var calls = 0
    private(set) var latestMode: CodexSpeed?
    private(set) var fastPercent: Double?
    private(set) var adjustedTokens: Double? = 0
    private(set) var adjustedFresh: Double? = 0
    private(set) var fastMultiplier: Double?
    private(set) var mixedMultipliers = false

    mutating func add(_ event: UsageEvent, plan: String) {
        let amount = event.totalTokens
        guard amount > 0 else { return }
        let count = max(event.callCount, 1)
        calls += count
        rawTokens += amount
        latestMode = event.speed
        switch event.speed {
        case .standard: standardTokens += amount
        case .fast:
            fastTokens += amount
            fastFresh += amount - event.cacheRead
            fastCalls += count
        case .ultrafast: ultrafastTokens += amount
        case nil: unknownTokens += amount
        }
        fastPercent = unknownTokens == 0 ? 100 * Double(fastTokens) / Double(rawTokens) : nil
        guard let multiplier = event.speed?.multiplier(model: event.model, plan: plan, date: event.timestamp)
        else {
            adjustedTokens = nil
            adjustedFresh = nil
            return
        }
        if event.speed == .fast {
            if let known = fastMultiplier, known != multiplier { mixedMultipliers = true }
            fastMultiplier = multiplier
        }
        adjustedTokens = adjustedTokens.map { $0 + Double(amount) * multiplier }
        adjustedFresh = adjustedFresh.map { $0 + Double(amount - event.cacheRead) * multiplier }
    }

    var roundedAmount: Int64? { adjustedTokens.flatMap { Int64(exactly: $0.rounded()) } }

    var fastLabel: String {
        guard let fastPercent else { return unknownTokens > 0 ? "未识别完整" : "—" }
        return String(format: "%.1f%%", fastPercent)
    }

    var rule: String {
        if unknownTokens > 0 { return "有 \(Formatters.tokens(unknownTokens)) Token 缺少模式记录" }
        if adjustedTokens == nil { return "部分模型或套餐暂无可靠倍率" }
        if mixedMultipliers || ultrafastTokens > 0 { return "按各模型和速度逐笔折算" }
        if let rate = fastMultiplier { return "标准 ×1 · 快速 ×" + String(format: "%g", rate) }
        return "标准 ×1"
    }
}
