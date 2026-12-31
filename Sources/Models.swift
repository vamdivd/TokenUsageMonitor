import Foundation

enum ProviderFilter: String, CaseIterable, Identifiable {
    case all
    case codex
    case antigravity
    case claude
    case geminiCLI = "gemini-cli"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return "全部来源"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        case .claude: return "Claude Code"
        case .geminiCLI: return "Gemini CLI"
        }
    }
    var companyLabel: String {
        switch self {
        case .all: return "全部"
        case .codex: return "OpenAI"
        case .antigravity, .geminiCLI: return "Google"
        case .claude: return "Anthropic"
        }
    }
}

enum ExtraSourcePreference {
    static let claudeKey = "monitorClaudeCodeUsage"
    static let geminiCLIKey = "monitorGeminiCLIUsage"

    static var claudeEnabled: Bool {
        get { UserDefaults.standard.object(forKey: claudeKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: claudeKey) }
    }

    static var geminiCLIEnabled: Bool {
        get { UserDefaults.standard.object(forKey: geminiCLIKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: geminiCLIKey) }
    }
}

enum DaysWindow: Int, CaseIterable, Identifiable {
    case d1 = 1, d7 = 7, d30 = 30, d90 = 90, all = 0
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .d1: return "今日"
        case .d7: return "7 天"
        case .d30: return "30 天"
        case .d90: return "90 天"
        case .all: return "全部"
        }
    }
    var longLabel: String {
        switch self {
        case .d1: return "今日"
        case .d7: return "近 7 天"
        case .d30: return "近 30 天"
        case .d90: return "近 90 天"
        case .all: return "全部历史"
        }
    }
}

/// Only a user edit advances this clock. Receiving a setting or exporting a snapshot never does.
struct PartnerQuotaChange: Codable, Equatable {
    var schemaVersion = 1
    let enabled: Bool
    let changedAtMillis: Int64

    static func latest(_ a: Self?, _ b: Self?) -> Self? {
        guard let a else { return b }
        guard let b else { return a }
        // Concurrent edits at the same millisecond converge to off on both Macs.
        if a.changedAtMillis == b.changedAtMillis { return a.enabled ? b : a }
        return a.changedAtMillis > b.changedAtMillis ? a : b
    }

    static func edit(_ enabled: Bool, after previous: Self?, now: Date = Date()) -> Self {
        let time = Int64(now.timeIntervalSince1970 * 1000)
        return Self(enabled: enabled, changedAtMillis: max(time, (previous?.changedAtMillis ?? 0) + 1))
    }
}

enum PartnerQuotaPreference {
    static let key = "monitorAntigravityPartnerQuota"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static func change(for ledger: String, defaults: UserDefaults = .standard) -> PartnerQuotaChange? {
        if let bound = defaults.string(forKey: key + ".ledger") {
            guard bound == ledger, let time = defaults.object(forKey: key + ".millis") as? NSNumber else { return nil }
            return PartnerQuotaChange(enabled: defaults.bool(forKey: key), changedAtMillis: time.int64Value)
        }
        // v1.12.1 had no edit date. A legacy opt-out seeds an empty ledger, while
        // the default on must never undo a choice made on another Mac.
        guard defaults.object(forKey: key) as? Bool == false else { return nil }
        return PartnerQuotaChange(enabled: false, changedAtMillis: 0)
    }

    static func hasChecked(_ ledger: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.string(forKey: key + ".ledger") == ledger
    }

    static func save(_ change: PartnerQuotaChange?, for ledger: String, defaults: UserDefaults = .standard) {
        if let change { defaults.set(change.enabled, forKey: key) }
        defaults.set(ledger, forKey: key + ".ledger")
        defaults.set(change?.changedAtMillis, forKey: key + ".millis")
    }
}

enum MenuBarDisplayStyle: String, CaseIterable, Identifiable {
    case compactGauge = "compact_gauge"
    case todayAndTripleQuota = "today_and_triple_quota"
    case todayAndDualQuota = "today_and_dual_quota"
    case todayAndQuota = "today_and_quota"
    case tripleQuotaOnly = "triple_quota_only"
    case dualQuotaOnly = "dual_quota_only"
    case todayOnly = "today_only"
    case quotaOnly = "quota_only"
    case iconOnly = "icon_only"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .compactGauge: return "优先关注的剩余额度（自动）"
        case .todayAndTripleQuota: return "今日用量 + OpenAI / Google 额度明细"
        case .todayAndDualQuota: return "今日用量 + OpenAI / Google 峰值额度"
        case .todayAndQuota: return "今日用量 + OpenAI 额度"
        case .tripleQuotaOnly: return "仅 OpenAI / Google 额度明细"
        case .dualQuotaOnly: return "仅 OpenAI / Google 峰值额度"
        case .todayOnly: return "仅今日用量"
        case .quotaOnly: return "仅 OpenAI 额度"
        case .iconOnly: return "仅动态额度图标"
        }
    }
}

enum DockVisibilityMode: String, CaseIterable, Identifiable {
    case smart = "smart"
    case always = "always"
    case menuBarOnly = "menubar_only"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .smart: return "智能（仅打开面板时显示在 Dock 与 ⌘Tab）"
        case .always: return "始终在 Dock 中显示"
        case .menuBarOnly: return "仅驻留顶部菜单栏"
        }
    }
}

enum ViewMode: String, CaseIterable, Identifiable {
    case simple = "simple"
    case pro = "pro"

    static let defaultsKey = "interfaceViewMode"

    var id: String { rawValue }
    var shortLabel: String { self == .simple ? "简洁" : "专业" }
    var title: String { self == .simple ? "简洁视图" : "专业视图" }
    var settingsLabel: String { self == .simple ? "简洁视图（默认）" : "专业视图（完整分析）" }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let raw = defaults.string(forKey: defaultsKey),
              let parsed = Self(rawValue: raw) else {
            return .simple
        }
        return parsed
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

enum SimpleListKind: String, CaseIterable, Identifiable {
    case sessions = "sessions"
    case projects = "projects"
    var id: String { rawValue }
    var label: String { self == .sessions ? "最近会话" : "活跃项目" }
}

enum SimpleTrendScope: String, CaseIterable, Identifiable {
    case weekDaily = "week_daily"
    case todayHourly = "today_hourly"
    var id: String { rawValue }
    var label: String { self == .weekDaily ? "近 7 天" : "今日分时" }
}

enum CostEstimateCopy {
    static let badge = "估算 · 非实际账单"
    static let shortCaption = "非实际账单 · 按公开 API 单价折算"
    static let title = "API 成本估算"
    static let fullTitle = "等效 API 成本估算（非实际账单）"
    static let summary = "此金额为按公开 API 参考单价折算的等效估算值，并非服务商实际账单。ChatGPT / Codex 与 Antigravity 订阅套餐内的调用通常包含在套餐额度中，不会按此金额额外扣费。"
    static let formula = "估算公式 = (新增输入 × 输入单价 + 缓存读取 × 缓存读单价 + 缓存写入 × 缓存写单价 + 含推理输出 × 输出单价) ÷ 1,000,000"
    static let bullets: [String] = [
        "新增输入：扣除缓存读取与缓存写入后的未命中输入 Token，按模型标准输入单价折算。",
        "缓存读写：分别按 Prompt Caching 读取折扣价与写入单价计算；「缓存节省」为读取折扣减去写入溢价后的净节省估算。",
        "输出（含思维链推理）：可见输出与思维链/推理 Token 合计（不重复累加），统一按模型输出单价折算。",
        "单价来源：读取内置或自定义的 pricing.json（USD / 1M Tokens），按模型名最长子串匹配，未收录型号回退默认参考价；不含批处理折扣、促销赠金、税费与汇率差异。"
    ]
    static let tooltip = "\(summary)\n\(formula)"
}

enum PopoverPane: String, CaseIterable {
    case trend = "趋势", sources = "来源", projects = "项目"
}

enum PopoverProjectScope: String, CaseIterable, Identifiable {
    case today = "today"
    case d30 = "30d"
    var id: String { rawValue }
    var label: String { self == .today ? "今日活跃" : "近 30 天" }
}

enum PopoverTrendScope: String, CaseIterable, Identifiable {
    case todayHourly = "today_hourly"
    case weekDaily = "week_daily"
    var id: String { rawValue }
    var label: String { self == .todayHourly ? "今日分时" : "近7天" }
}

enum ChartStackMode: String, CaseIterable, Identifiable {
    case provider, tokenType, nonCached
    var id: String { rawValue }
    var label: String {
        switch self {
        case .provider: return "按来源"
        case .tokenType: return "按类型"
        case .nonCached: return "去缓存"
        }
    }
}

enum SidebarPage: String, CaseIterable, Identifiable, Hashable {
    case overview, quotaHistory, projects, sessions, models
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return "概览"
        case .quotaHistory: return "额度历史"
        case .projects: return "项目"
        case .sessions: return "会话"
        case .models: return "模型"
        }
    }
    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .quotaHistory: return "clock.arrow.circlepath"
        case .projects: return "folder"
        case .sessions: return "text.bubble"
        case .models: return "cpu"
        }
    }
}

// MARK: - Raw parsed data (Codable for on-disk cache)

struct UsageEvent: Codable {
    let timestamp: Date
    let model: String
    let uncachedInput: Int64
    let cacheRead: Int64
    let cacheWrite: Int64
    let output: Int64
    let reasoning: Int64
    let contextSize: Int64
    var callCount: Int = 1
    var speed: CodexSpeed? = nil

    var totalInput: Int64 { uncachedInput + cacheRead + cacheWrite }
    var totalTokens: Int64 { totalInput + output }
}

struct RateLimitWindowInfo: Codable, Equatable {
    let usedPercent: Double
    let windowMinutes: Int
    let resetsAt: Date?
    // Only reconstructed windows can have a different age from their snapshot.
    var observedAt: Date? = nil

    var windowLabel: String {
        if windowMinutes == 10080 { return "每周额度" }
        if windowMinutes >= 60 && windowMinutes % 60 == 0 { return "\(windowMinutes / 60) 小时额度" }
        if windowMinutes > 0 { return "\(windowMinutes) 分钟额度" }
        return "额度"
    }

    var limitTitle: String {
        if windowMinutes == 10080 { return "每周限额" }
        if windowMinutes >= 60 && windowMinutes % 60 == 0 { return "\(windowMinutes / 60) 小时限额" }
        if windowMinutes > 0 { return "\(windowMinutes) 分钟限额" }
        return "限额"
    }

    var shortWindowLabel: String {
        if windowMinutes == 10080 { return "周" }
        if windowMinutes >= 60 && windowMinutes % 60 == 0 { return "\(windowMinutes / 60)h" }
        if windowMinutes > 0 { return "\(windowMinutes)m" }
        return "额"
    }

    func effectiveUsedPercent(now: Date = Date()) -> Double {
        if let r = resetsAt, r <= now { return 0.0 }
        return usedPercent
    }

    func isIdleFull(now: Date = Date()) -> Bool {
        usedPercent < 0.05 && resetsAt == nil
    }

    func countdownText(now: Date = Date()) -> String {
        guard let r = resetsAt else {
            if usedPercent < 0.05 {
                let dur = windowMinutes == 10080 ? "7天" : (windowMinutes >= 60 ? "\(windowMinutes / 60)h" : "\(windowMinutes)m")
                return "满额待用 · 首次调用起算 \(dur)"
            }
            return "重置时间未知"
        }
        let rem = Int(r.timeIntervalSince(now))
        if rem <= 0 { return "等待更新" }
        let d = rem / 86400, h = (rem % 86400) / 3600, m = (rem % 3600) / 60
        if d > 0 { return "\(d) 天 \(h) 小时后重置" }
        if h > 0 { return "\(h) 小时 \(m) 分钟后重置" }
        return "\(m) 分钟后重置"
    }

    func shortCountdownText(now: Date = Date()) -> String {
        guard let r = resetsAt else { return usedPercent < 0.05 ? "满额待用" : "—" }
        let rem = Int(r.timeIntervalSince(now))
        if rem <= 0 { return "等待更新" }
        let d = rem / 86400, h = (rem % 86400) / 3600, m = (rem % 3600) / 60
        if d > 0 { return "\(d)天\(h)小时后重置" }
        if h > 0 { return "\(h)小时\(m)分后重置" }
        return "\(max(1, m))分钟后重置"
    }

    func compactCountdownText(now: Date = Date()) -> String {
        guard let r = resetsAt else { return usedPercent < 0.05 ? "满额待用" : "—" }
        let rem = Int(r.timeIntervalSince(now))
        if rem <= 0 { return "等待更新" }
        let d = rem / 86400, h = (rem % 86400) / 3600, m = (rem % 3600) / 60
        if d > 0 { return "\(d)d \(h)h 后重置" }
        if h > 0 { return "\(h)h \(m)m 后重置" }
        return "\(max(1, m))m 后重置"
    }
}

struct RateLimitSnapshot: Codable, Equatable {
    let observedAt: Date
    let planType: String
    let limitName: String
    let primary: RateLimitWindowInfo?
    let secondary: RateLimitWindowInfo?

    func window(_ period: QuotaPeriod) -> RateLimitWindowInfo? {
        [primary, secondary].compactMap { $0 }.first { $0.windowMinutes == period.rawValue }
    }
}

struct QuotaSamplePoint: Codable {
    let timestamp: Date
    let planType: String
    let usedPercent: Double
    let windowMinutes: Int
    let resetsAt: Date
}

struct QuotaTokenEstimate {
    let totalUsedPercent: Double
    let localUsedPercent: Double
    let syncedPeersUsedPercent: Double
    let otherUsedPercent: Double
    let localExactTokens: Int64
    let localExactCostUSD: Double
    let syncedPeersExactTokens: Int64
    let otherEstimatedTokens: Int64?
    let otherEstimatedCostUSD: Double?
    let remainingEstimatedTokens: Int64?
    let tokensPerPercent: Int64?
    let costPerPercentUSD: Double?
    let isSameCycleCalibrated: Bool
    var estimatedRemainingTurns: Int? = nil

    static func observedOnly(percent: Double, localTokens: Int64, localCost: Double, peerTokens: Int64) -> Self {
        Self(totalUsedPercent: percent, localUsedPercent: 0, syncedPeersUsedPercent: 0, otherUsedPercent: percent,
             localExactTokens: localTokens, localExactCostUSD: localCost, syncedPeersExactTokens: peerTokens,
             otherEstimatedTokens: nil, otherEstimatedCostUSD: nil, remainingEstimatedTokens: nil,
             tokensPerPercent: nil, costPerPercentUSD: nil, isSameCycleCalibrated: false)
    }
}

// MARK: - Multi-Device Gist Sync Wire Models (Cross-Platform JSON Schema v1)

struct SyncedHourBucket: Codable, Equatable {
    let hourEpoch: Int64
    let model: String
    let calls: Int
    let uncachedInput: Int64
    let cacheRead: Int64
    let cacheWrite: Int64
    let output: Int64
    let reasoning: Int64
    var speed: String? = nil
}

struct SyncedSessionSummary: Codable, Equatable {
    let provider: String
    let sourceTag: String
    let sessionId: String
    let title: String
    let project: String
    let projectPath: String
    let gitBranch: String
    let isSubagent: Bool
    let peakContextTokens: Int64
    let contextWindow: Int64
    let updatedAtEpoch: Double
    let hourlyBuckets: [SyncedHourBucket]
}

struct SyncedRateLimit: Codable, Equatable {
    let observedAtEpoch: Double
    let planType: String
    let usedPercent: Double
    let windowMinutes: Int
    let resetsAtEpoch: Double?
    var secondaryUsedPercent: Double? = nil
    var secondaryWindowMinutes: Int? = nil
    var secondaryResetsAtEpoch: Double? = nil
    var primaryObservedAtEpoch: Double? = nil
    var secondaryObservedAtEpoch: Double? = nil
}

struct DeviceSyncSnapshot: Codable {
    let schemaVersion: Int
    let deviceId: String
    let deviceName: String
    let platform: String
    let exportedAtEpoch: Double
    let rateLimit: SyncedRateLimit?
    var agyRateLimit: SyncedRateLimit? = nil
    var agyPartnerRateLimit: SyncedRateLimit? = nil
    let sessions: [SyncedSessionSummary]

    /// A new quota observation matters even when its percentage has not moved.
    func needsUpload(over previous: DeviceSyncSnapshot) -> Bool {
        let age = exportedAtEpoch - previous.exportedAtEpoch
        guard age >= 0, age < 3600, schemaVersion == previous.schemaVersion,
              deviceId == previous.deviceId, deviceName == previous.deviceName, platform == previous.platform,
              rateLimit == previous.rateLimit, agyRateLimit == previous.agyRateLimit,
              agyPartnerRateLimit == previous.agyPartnerRateLimit,
              sessions.count == previous.sessions.count else { return true }
        func ordered(_ a: SyncedSessionSummary, _ b: SyncedSessionSummary) -> Bool {
            (a.provider, a.sessionId) < (b.provider, b.sessionId)
        }
        return sessions.sorted(by: ordered) != previous.sessions.sorted(by: ordered)
    }
}

struct DeviceDirectoryConfig: Codable, Equatable {
    var schemaVersion: Int = 1
    var aliases: [String: String] = [:]
}

struct DeviceSummaryItem: Identifiable {
    var id: String { deviceId }
    let deviceId: String
    let deviceName: String
    var rawDeviceName: String = ""
    let platform: String
    let isLocal: Bool
    let sessionCount: Int
    let totalTokens: Int64
    let lastUpdated: Date
    var lastSyncedAt: Date = Date()

    var effectiveRawName: String { rawDeviceName.isEmpty ? deviceName : rawDeviceName }

    func isStale(now: Date = Date()) -> Bool {
        !isLocal && now.timeIntervalSince(lastSyncedAt) > 86400
    }
}

struct SessionStepPoint: Identifiable {
    var id: Int { step }
    let step: Int
    let timestamp: Date
    let model: String
    let contextTokens: Int64
    var contextDelta: Int64 = 0
    let uncachedInput: Int64
    let cacheRead: Int64
    var cacheWrite: Int64 = 0
    let output: Int64
    var reasoning: Int64 = 0
    var speed: CodexSpeed? = nil
    let costUSD: Double
}

struct ParsedSessionFile: Codable {
    let provider: String
    let sourceTag: String
    let sessionId: String
    let filePath: String
    let fileMtime: Date
    let cwd: String
    let gitBranch: String
    let firstUserSnippet: String
    let defaultModel: String
    let contextWindow: Int64
    let rateLimit: RateLimitSnapshot?
    let quotaSamples: [QuotaSamplePoint]
    let events: [UsageEvent]
}

struct EnrichedSession {
    let parsed: ParsedSessionFile
    let effectiveTag: String
    let title: String
    let project: String
    let projectPath: String
    let gitBranch: String
    let isSubagent: Bool
    var deviceId: String = "local"
    var deviceName: String = "本机"
    var devicePlatform: String = "macOS"
    var deviceSyncedAt: Date = Date()
    var isLocalDevice: Bool = true
}

struct PeerDeviceMeta {
    let deviceId: String
    let deviceName: String
    let rawDeviceName: String
    let platform: String
    let exportedAt: Date
}

struct ScanResult {
    let sessions: [EnrichedSession]
    var peerMetas: [PeerDeviceMeta] = []
    let rateLimit: RateLimitSnapshot?
    let quotaEstimate: QuotaTokenEstimate?
    let agyRateLimit: RateLimitSnapshot?
    let agyQuotaEstimate: QuotaTokenEstimate?
    let agyWeeklyQuotaEstimate: QuotaTokenEstimate?
    let agyPartnerRateLimit: RateLimitSnapshot?
    let agyPartnerQuotaEstimate: QuotaTokenEstimate?
    let agyPartnerWeeklyEstimate: QuotaTokenEstimate?
    let elapsedMs: Double
    var quotaReadings: [QuotaReading] = []
    var statistics = ScanStatistics()
    var dataRevision: UInt64 = 0
}

// MARK: - Aggregates

struct UsageBucket {
    var calls: Int = 0
    var uncachedInput: Int64 = 0
    var cacheRead: Int64 = 0
    var cacheWrite: Int64 = 0
    var output: Int64 = 0
    var reasoning: Int64 = 0
    var estCostUSD: Double = 0.0
    var cacheSavingsUSD: Double = 0.0

    var totalInput: Int64 { uncachedInput + cacheRead + cacheWrite }
    var totalTokens: Int64 { totalInput + output }
    var cacheHitRate: Double {
        guard totalInput > 0 else { return 0.0 }
        return Double(cacheRead) / Double(totalInput) * 100.0
    }

    mutating func add(_ ev: UsageEvent, cost: Double, savings: Double) {
        calls += max(1, ev.callCount)
        uncachedInput += ev.uncachedInput
        cacheRead += ev.cacheRead
        cacheWrite += ev.cacheWrite
        output += ev.output
        reasoning += ev.reasoning
        estCostUSD += cost
        cacheSavingsUSD += savings
    }
}

struct DailyPoint: Identifiable {
    var id: String { dateString }
    let date: Date
    let dateString: String
    var codexTokens: Int64 = 0
    var agyTokens: Int64 = 0
    var claudeTokens: Int64 = 0
    var geminiCLITokens: Int64 = 0
    var bucket = UsageBucket()

    func tokens(for provider: String) -> Int64 {
        switch provider {
        case "codex": return codexTokens
        case "antigravity": return agyTokens
        case "claude": return claudeTokens
        case "gemini-cli": return geminiCLITokens
        default: return 0
        }
    }
}

struct HourBin: Identifiable {
    var id: Int { hour }
    let hour: Int
    var codexTokens: Int64 = 0
    var agyTokens: Int64 = 0
    var claudeTokens: Int64 = 0
    var geminiCLITokens: Int64 = 0
    var bucket = UsageBucket()
    var total: Int64 { codexTokens + agyTokens + claudeTokens + geminiCLITokens }
    var hourLabel: String { String(format: "%02d:00", hour) }
    var rangeLabel: String { String(format: "%02d:00–%02d:00", hour, (hour + 1) % 24) }

    func tokens(for provider: String) -> Int64 {
        switch provider {
        case "codex": return codexTokens
        case "antigravity": return agyTokens
        case "claude": return claudeTokens
        case "gemini-cli": return geminiCLITokens
        default: return 0
        }
    }
}

struct ProjectRow: Identifiable {
    var id: String { project }
    let project: String
    let projectPath: String
    let providers: [String]
    let sessionCount: Int
    var codexTokens: Int64 = 0
    var providerTokens: [String: Int64] = [:]
    var lastUpdated: Date = .distantPast
    let bucket: UsageBucket

    var totalTokens: Int64 { bucket.totalTokens }
    var hitRate: Double { bucket.cacheHitRate }
    var cost: Double { bucket.estCostUSD }
    var calls: Int { bucket.calls }
    /// Provider contributing the majority of tokens.
    var dominantProvider: String {
        if let best = providerTokens.max(by: {
            $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value
        }), best.value > 0 {
            return best.key
        }
        return codexTokens * 2 >= totalTokens ? "codex" : "antigravity"
    }
}

struct ModelRow: Identifiable {
    var id: String { "\(provider):\(model)" }
    let provider: String
    let model: String
    let bucket: UsageBucket

    var totalTokens: Int64 { bucket.totalTokens }
    var hitRate: Double { bucket.cacheHitRate }
    var cost: Double { bucket.estCostUSD }
    var calls: Int { bucket.calls }
    var output: Int64 { bucket.output }
    var uncached: Int64 { bucket.uncachedInput }
}

struct SessionRow: Identifiable {
    var id: String { "\(provider):\(sessionId)" }
    let sessionId: String
    let provider: String
    let sourceTag: String
    let title: String
    let project: String
    let projectPath: String
    let gitBranch: String
    let primaryModel: String
    let isSubagent: Bool
    var isAutomated: Bool = false
    let peakContextTokens: Int64
    let contextWindow: Int64
    let updatedAt: Date
    let deviceId: String
    let deviceName: String
    let isLocalDevice: Bool
    let bucket: UsageBucket

    var totalTokens: Int64 { bucket.totalTokens }
    var calls: Int { bucket.calls }
    var peakContextRatio: Double {
        guard contextWindow > 0 else { return 0 }
        return min(1.0, Double(peakContextTokens) / Double(contextWindow))
    }
}

struct DashboardSnapshot {
    let generatedAt: Date
    let elapsedMs: Double
    let matchedSessions: Int
    let summary: UsageBucket
    let today: UsageBucket
    let last7Days: UsageBucket
    let last30Days: UsageBucket
    let codexBucket: UsageBucket
    let agyBucket: UsageBucket
    var claudeBucket = UsageBucket()
    var geminiCLIBucket = UsageBucket()
    let codexSessionCount: Int
    let agySessionCount: Int
    var claudeSessionCount: Int = 0
    var geminiCLISessionCount: Int = 0
    let devices: [DeviceSummaryItem]
    let rateLimit: RateLimitSnapshot?
    let quotaEstimate: QuotaTokenEstimate?
    let agyRateLimit: RateLimitSnapshot?
    let agyQuotaEstimate: QuotaTokenEstimate?
    let agyWeeklyQuotaEstimate: QuotaTokenEstimate?
    let agyPartnerRateLimit: RateLimitSnapshot?
    let agyPartnerQuotaEstimate: QuotaTokenEstimate?
    let agyPartnerWeeklyEstimate: QuotaTokenEstimate?
    let dailySeries: [DailyPoint]
    let hourly: [HourBin]
    var todayHourly: [HourBin] = (0..<24).map { HourBin(hour: $0) }
    let projects: [ProjectRow]
    var todayProjects: [ProjectRow] = []
    let models: [ModelRow]
    var todayModels: [ModelRow] = []
    let sessions: [SessionRow]
    var automatedSessionCount: Int = 0

    static var placeholder: DashboardSnapshot {
        var b = UsageBucket()
        b.calls = 1234; b.uncachedInput = 1_200_000; b.cacheRead = 38_000_000; b.output = 400_000
        b.estCostUSD = 12.34; b.cacheSavingsUSD = 56.78
        let cal = Formatters.calendarUTC8
        let today = cal.startOfDay(for: Date())
        let days: [DailyPoint] = (0..<7).reversed().map { i in
            let d = cal.date(byAdding: .day, value: -i, to: today)!
            return DailyPoint(date: d, dateString: Formatters.dayFormatter.string(from: d), codexTokens: 20_000_000, agyTokens: 2_000_000, bucket: b)
        }
        return DashboardSnapshot(
            generatedAt: Date(), elapsedMs: 0, matchedSessions: 0,
            summary: b, today: b, last7Days: b, last30Days: b, codexBucket: b, agyBucket: b,
            codexSessionCount: 0, agySessionCount: 0,
            devices: [],
            rateLimit: RateLimitSnapshot(observedAt: Date(), planType: "pro", limitName: "", primary: RateLimitWindowInfo(usedPercent: 40, windowMinutes: 10080, resetsAt: Date().addingTimeInterval(86400 * 3)), secondary: nil),
            quotaEstimate: nil,
            agyRateLimit: RateLimitSnapshot(observedAt: Date(), planType: "Ultra", limitName: "Gemini Models", primary: RateLimitWindowInfo(usedPercent: 32, windowMinutes: 300, resetsAt: Date().addingTimeInterval(5400)), secondary: RateLimitWindowInfo(usedPercent: 9, windowMinutes: 10080, resetsAt: Date().addingTimeInterval(86400 * 3))),
            agyQuotaEstimate: nil,
            agyWeeklyQuotaEstimate: nil,
            agyPartnerRateLimit: RateLimitSnapshot(observedAt: Date(), planType: "Ultra", limitName: "Claude and GPT models", primary: RateLimitWindowInfo(usedPercent: 98, windowMinutes: 300, resetsAt: Date().addingTimeInterval(9600)), secondary: RateLimitWindowInfo(usedPercent: 49, windowMinutes: 10080, resetsAt: Date().addingTimeInterval(86400 * 6))),
            agyPartnerQuotaEstimate: nil,
            agyPartnerWeeklyEstimate: nil,
            dailySeries: days, hourly: (0..<24).map { HourBin(hour: $0) },
            projects: (0..<3).map { ProjectRow(project: "placeholder-\($0)", projectPath: "", providers: ["codex"], sessionCount: 1, bucket: b) },
            models: [], sessions: []
        )
    }
}

// MARK: - Formatting

enum Formatters {
    static let tzUTC8 = TimeZone(secondsFromGMT: 8 * 3600)!

    static let calendarUTC8: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tzUTC8
        cal.firstWeekday = 2
        cal.locale = Locale(identifier: "zh_CN")
        return cal
    }()

    private static func make(_ fmt: String) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = calendarUTC8
        f.timeZone = tzUTC8
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = fmt
        return f
    }

    static let dayFormatter = make("yyyy-MM-dd")
    static let monthDay = make("M月d日")
    static let monthDayShort = make("M/d")
    static let weekdayShort = make("EEEEE")
    static let dateTimeShort = make("M月d日 HH:mm")
    static let timeOnly = make("HH:mm")

    static func tokens(_ val: Int64) -> String {
        let d = Double(val)
        if val >= 1_000_000_000 { return String(format: "%.2fB", d / 1e9) }
        if val >= 100_000_000 { return String(format: "%.0fM", d / 1e6) }
        if val >= 1_000_000 { return String(format: "%.1fM", d / 1e6) }
        if val >= 1_000 { return String(format: "%.1fK", d / 1e3) }
        return "\(val)"
    }

    static func compactTokens(_ val: Int64) -> String {
        let d = Double(val)
        func trim(_ s: String) -> String { s.hasSuffix(".0") ? String(s.dropLast(2)) : s }
        if val >= 1_000_000_000 { return trim(String(format: "%.1f", d / 1e9)) + "B" }
        if val >= 100_000_000 { return String(format: "%.0fM", d / 1e6) }
        if val >= 1_000_000 { return trim(String(format: "%.1f", d / 1e6)) + "M" }
        if val >= 1_000 { return String(format: "%.0fK", d / 1e3) }
        return "\(val)"
    }

    static func usd(_ val: Double) -> String {
        if val == 0 { return "$0" }
        if val < 0.01 { return "<$0.01" }
        if val >= 1000 {
            let nf = NumberFormatter()
            nf.numberStyle = .decimal
            nf.maximumFractionDigits = 0
            return "$" + (nf.string(from: NSNumber(value: val)) ?? String(format: "%.0f", val))
        }
        if val >= 100 { return String(format: "$%.0f", val) }
        return String(format: "$%.2f", val)
    }

    static func percent(_ val: Double, digits: Int = 1) -> String {
        String(format: "%.\(digits)f%%", val)
    }

    static func integer(_ val: Int) -> String {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        return nf.string(from: NSNumber(value: val)) ?? "\(val)"
    }

    static func turns(_ val: Int) -> String {
        if val >= 1000 {
            let k = Double(val) / 1000.0
            let s = String(format: "%.1f", k)
            let clean = s.hasSuffix(".0") ? String(s.dropLast(2)) : s
            return "约\(clean)k轮"
        }
        if val >= 100 {
            return "约\((val / 10) * 10)轮"
        }
        if val >= 1 {
            return "约\(val)轮"
        }
        return "<1轮"
    }

    static func relative(_ date: Date, now: Date = Date()) -> String {
        let sec = Int(now.timeIntervalSince(date))
        if sec < 60 { return "刚刚" }
        if sec < 3600 { return "\(sec / 60) 分钟前" }
        if calendarUTC8.isDate(date, inSameDayAs: now) { return "今天 " + timeOnly.string(from: date) }
        if let y = calendarUTC8.date(byAdding: .day, value: -1, to: now), calendarUTC8.isDate(date, inSameDayAs: y) {
            return "昨天 " + timeOnly.string(from: date)
        }
        return dateTimeShort.string(from: date)
    }
}
