import Foundation

enum QuotaPool: String, Codable, CaseIterable, Identifiable {
    case codex, gemini, partner
    var id: String { rawValue }
    var name: String {
        switch self {
        case .codex: return "Codex"
        case .gemini: return "Gemini"
        case .partner: return "Claude & GPT"
        }
    }
}

enum QuotaPeriod: Int, Codable, CaseIterable, Identifiable {
    case weekly = 10080, fiveHours = 300
    var id: Int { rawValue }
    var name: String { self == .weekly ? "每周" : "5 小时" }
    var duration: TimeInterval { Double(rawValue) * 60 }
}

struct QuotaReading: Codable, Hashable {
    let pool: QuotaPool
    let period: QuotaPeriod
    let plan: String
    let timestamp: Date
    let reset: Date
    let percent: Double
    var remote = false
}

/// The only history data exposed to the UI and JSON export. No prompts, paths or session IDs.
struct QuotaCycle: Identifiable, Codable {
    let pool: QuotaPool
    let period: QuotaPeriod
    let plan: String
    let start: Date
    let reset: Date
    let end: Date
    let lastObserved: Date
    let lastPercent: Double
    let localTokens: Int64
    let peerTokens: Int64
    let recordedTokens: Int64
    let sampleTokens: Int64
    let samplePoints: Double
    let sampleModel: String?
    let cacheShare: Double
    let outputShare: Double
    let hourlyEstimate: Bool
    let estimatedCapacity: Int64?
    var rawChangePercent: Double?
    var changePercent: Double?
    var comparisonNote: String = ""
    var progress: QuotaProgress?
    var localSpeed: SpeedTotals?
    var adjustedCapacity: Int64?
    var comparisonCapacity: Int64? { pool == .codex ? adjustedCapacity : estimatedCapacity }

    var id: String { "\(pool.rawValue)-\(period.rawValue)-\(reset.timeIntervalSince1970)" }
    var endedEarly: Bool { reset.timeIntervalSince(end) > 60 }
    var shortStatus: String { endedEarly ? "提前切换" : (end > Date() ? "进行中" : "已结束") }

    mutating func compare(to previous: QuotaCycle?) {
        guard estimatedCapacity != nil else {
            comparisonNote = "有效样本不足 5 个百分点，暂不推算满额。"
            return
        }
        guard let previous else {
            comparisonNote = "没有更早的同类周期可供比较。"
            return
        }
        if let capacity = estimatedCapacity, let before = previous.estimatedCapacity, before > 0 {
            rawChangePercent = (Double(capacity) / Double(before) - 1) * 100
        }
        guard plan == previous.plan, !["混合", "未知"].contains(plan) else {
            comparisonNote = "套餐发生变化或不明确，暂不比较。"
            return
        }
        guard samplePoints >= 20, previous.samplePoints >= 20, rawChangePercent != nil else {
            comparisonNote = "两轮有效样本均达到 20 个百分点后才比较。"
            return
        }
        guard hourlyEstimate == previous.hourlyEstimate else {
            comparisonNote = "本机采样与多机小时粗估口径不同，暂不比较。"
            return
        }
        guard let model = sampleModel, model == previous.sampleModel,
              !model.lowercased().contains("unknown") else {
            comparisonNote = "主要模型不同或用量分散，暂不比较。"
            return
        }
        guard abs(cacheShare - previous.cacheShare) <= 0.10,
              abs(outputShare - previous.outputShare) <= 0.05 else {
            comparisonNote = "缓存或输出占比变化较大，暂不比较。"
            return
        }
        guard let current = comparisonCapacity, let prior = previous.comparisonCapacity, prior > 0 else {
            comparisonNote = "采样中缺少速度记录或适用倍率，暂停满额比较。"
            return
        }
        changePercent = 100 * (Double(current) / Double(prior) - 1)
        let delta = current - prior
        if delta == 0 {
            comparisonNote = "按相近的用法估算，本轮满额与上一轮持平。"
        } else {
            comparisonNote = "按相近的用法估算，本轮满额比上一轮\(delta < 0 ? "少" : "多")约 \(Formatters.tokens(abs(delta))) Token。"
        }
    }
}

enum QuotaHistory {
    private struct Events {
        var local: [UsageEvent] = []
        var peer: [UsageEvent] = []
        var copies: [UsageEvent] = []
    }

    /// Both the overview and history calibrate from the same time ranges.
    /// Count events in (first reading, last reading], including calls without quota data.
    static func measureBursts(_ points: [(timestamp: Date, percent: Double)], events: ArraySlice<UsageEvent>,
                              peers: ArraySlice<UsageEvent>, visit: (Double, ArraySlice<UsageEvent>) -> Void) {
        guard points.count > 1 else { return }
        var left = 0
        for right in 1...points.count {
            if right < points.count {
                let gap = points[right].timestamp.timeIntervalSince(points[right - 1].timestamp)
                if gap <= 1800 && points[right].percent >= points[right - 1].percent - 0.02 { continue }
            }
            let first = points[left], last = points[right - 1]
            left = right
            let span = last.percent - first.percent
            guard span >= 1, last.timestamp > first.timestamp else { continue }
            // An hourly summary cannot reveal the precise time of a peer's calls.
            let peer = peers.firstAfter(first.timestamp.addingTimeInterval(-1800))
            if peer < peers.endIndex && peers[peer].timestamp.addingTimeInterval(-1800) <= last.timestamp { continue }
            let start = events.firstAfter(first.timestamp)
            let end = events.firstAfter(last.timestamp)
            if start < end { visit(span, events[start..<end]) }
        }
    }

    private struct Sample {
        let codexPlan: String?
        var speeds = SpeedTotals()
        var tokens: Int64 = 0
        var points: Double = 0
        var cached: Int64 = 0
        var output: Int64 = 0
        var models: [String: Int64] = [:]

        mutating func add(_ span: Double, events: ArraySlice<UsageEvent>) {
            var added: Int64 = 0
            for e in events {
                if let codexPlan { speeds.add(e, plan: codexPlan) }
                added += e.totalTokens
                cached += e.cacheRead
                output += e.output
                models[e.model, default: 0] += e.totalTokens
            }
            if added > 0 {
                points += span
                tokens += added
            }
        }

        // Gist peers carry hourly usage, not per-request timestamps. For a cycle
        // observed near zero, a separate coarse estimate can use all known devices.
        static func hourly(_ points: [QuotaReading], usage: ArraySlice<UsageEvent>,
                           peers: ArraySlice<UsageEvent>, codexPlan: String?) -> Sample? {
            guard let first = points.first, let last = points.last,
                  first.percent <= 5, last.percent >= 5, last.percent - first.percent >= 4,
                  !peers.isEmpty, last.timestamp > first.timestamp else { return nil }
            // Daemon and CLI readings can briefly arrive out of order. Accept small
            // recovered dips, but do not extrapolate across an in-cycle reset.
            var peak = 0.0
            for p in points {
                if peak - p.percent > 5 { return nil }
                peak = max(peak, p.percent)
            }
            guard peak - last.percent <= 1 else { return nil }
            var result = Sample(codexPlan: codexPlan)
            let end = last.timestamp
            for (series, cutoff) in [(usage, end), (peers, end.addingTimeInterval(1800))] {
                for event in series where event.timestamp <= cutoff {
                    if let codexPlan { result.speeds.add(event, plan: codexPlan) }
                    result.tokens += event.totalTokens
                    result.cached += event.cacheRead
                    result.output += event.output
                    result.models[event.model, default: 0] += event.totalTokens
                }
            }
            guard result.tokens > 0, peers.contains(where: { $0.timestamp < end.addingTimeInterval(1800) }) else { return nil }
            result.points = last.percent
            return result
        }

        var capacity: Int64? {
            guard points >= 5, tokens > 0 else { return nil }
            return Int64(exactly: (Double(tokens) * 100 / points).rounded())
        }
        var adjustedCapacity: Int64? {
            guard points >= 5, let amount = speeds.adjustedTokens, amount > 0 else { return nil }
            return Int64(exactly: (amount * 100 / points).rounded())
        }
        var dominantModel: String? {
            guard let best = models.max(by: { $0.value < $1.value }),
                  Double(best.value) >= Double(tokens) * 0.8 else { return nil }
            return best.key
        }
    }

    static func todaySpeed(local: ScanResult, cycles: [QuotaCycle], now: Date = Date()) -> SpeedTotals? {
        let start = Formatters.calendarUTC8.startOfDay(for: now)
        let plans = cycles.filter { $0.pool == .codex && $0.end > start && $0.start <= now }
        let calls = local.sessions.lazy.filter { $0.isLocalDevice && $0.parsed.provider == "codex" }
            .flatMap { $0.parsed.events }.filter { $0.timestamp >= start && $0.timestamp <= now }
        var totals = SpeedTotals()
        for event in calls.sorted(by: { $0.timestamp < $1.timestamp }) {
            let plan = plans.first { $0.start <= event.timestamp && event.timestamp < $0.end }?.plan ?? "未知"
            totals.add(event, plan: plan)
        }
        return totals.calls > 0 ? totals : nil
    }

    static func current(in cycles: [QuotaCycle], pool: QuotaPool, window: RateLimitWindowInfo,
                        now: Date = Date()) -> QuotaCycle? {
        guard let reset = window.resetsAt, reset > now else { return nil }
        return cycles.first {
            $0.pool == pool && $0.period.rawValue == window.windowMinutes &&
                $0.start <= now && now < $0.end && abs($0.reset.timeIntervalSince(reset)) <= 60
        }
    }

    static func export(_ cycles: [QuotaCycle]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(cycles)
    }

    static func cycles(local: ScanResult, merged: ScanResult, now: Date = Date(),
                       activeSeries: ((QuotaCycle, [QuotaReading]) -> Void)? = nil) -> [QuotaCycle] {
        var readings = merged.quotaReadings
        for item in local.sessions where item.parsed.provider == "codex" {
            for s in item.parsed.quotaSamples {
                guard let period = QuotaPeriod(rawValue: s.windowMinutes) else { continue }
                readings.append(QuotaReading(pool: .codex, period: period, plan: s.planType,
                                             timestamp: s.timestamp, reset: s.resetsAt, percent: s.usedPercent))
            }
        }
        readings.removeAll {
            !(0...100).contains($0.percent) || $0.timestamp > now ||
            $0.timestamp >= $0.reset || $0.reset.timeIntervalSince($0.timestamp) > $0.period.duration + 60
        }
        guard !readings.isEmpty else { return [] }
        // A more complete remote copy can replace a local session in the
        // dashboard. Preserve the precise local counters for progress and
        // suppress alerts while overlapping copies make peer totals ambiguous.
        func poolFor(_ provider: String, _ event: UsageEvent) -> QuotaPool? {
            switch provider {
            case "codex":
                return .codex
            case "antigravity":
                return UsageCollectorEngine.isAgyPartnerModel(event.model) ? .partner : .gemini
            default:
                return nil
            }
        }
        var events: [QuotaPool: Events] = [:]
        let localKeys = Set(local.sessions.filter { $0.isLocalDevice }.map { $0.parsed.provider + ":" + $0.parsed.sessionId })
        for item in merged.sessions {
            let copy = !item.isLocalDevice && localKeys.contains(item.parsed.provider + ":" + item.parsed.sessionId)
            for event in item.parsed.events {
                guard let pool = poolFor(item.parsed.provider, event) else { continue }
                if item.isLocalDevice {
                    events[pool, default: Events()].local.append(event)
                } else {
                    events[pool, default: Events()].peer.append(event)
                    if copy { events[pool, default: Events()].copies.append(event) }
                }
            }
        }
        var localByPool: [QuotaPool: [UsageEvent]] = [:]
        if events.values.contains(where: { !$0.copies.isEmpty }) {
            for session in local.sessions where session.isLocalDevice {
                for event in session.parsed.events {
                    guard let pool = poolFor(session.parsed.provider, event) else { continue }
                    localByPool[pool, default: []].append(event)
                }
            }
        }
        var result: [QuotaCycle] = []
        for pool in QuotaPool.allCases {
            let localUsage = (events[pool]?.local ?? []).sorted { $0.timestamp < $1.timestamp }
            let peerUsage = (events[pool]?.peer ?? []).sorted { $0.timestamp < $1.timestamp }
            let copies = (events[pool]?.copies ?? []).sorted { $0.timestamp < $1.timestamp }
            let deviceUsage = localByPool[pool]?.sorted { $0.timestamp < $1.timestamp } ?? localUsage
            for period in QuotaPeriod.allCases {
                let observations = readings.filter { $0.pool == pool && $0.period == period }
                    .sorted { $0.reset < $1.reset }
                var groups: [[QuotaReading]] = []
                // A reset timestamp often jitters by seconds. Do not round across a minute boundary.
                for p in observations {
                    if let anchor = groups.last?.first, p.reset.timeIntervalSince(anchor.reset) <= 60 {
                        groups[groups.count - 1].append(p)
                    } else {
                        groups.append([p])
                    }
                }
                // Idle rolling windows continually advertise "now + 5h" at zero usage.
                if pool != .codex { groups.removeAll { !$0.contains(where: { $0.percent > 0 }) } }
                let starts = groups.map { group -> Date in
                    let nominal = group[0].reset.addingTimeInterval(-period.duration)
                    let first = group.map(\.timestamp).min()!
                    return min(nominal, first)
                }
                var previous: QuotaCycle?
                for (i, group) in groups.enumerated() {
                    let start = starts[i]
                    let reset = group[0].reset
                    let end = i + 1 < starts.count ? min(reset, starts[i + 1]) : reset
                    guard start < end else { continue }
                    let points = group.filter { $0.timestamp < end }.sorted {
                        ($0.timestamp, $0.percent) < ($1.timestamp, $1.percent)
                    }
                    guard let last = points.last else { continue }
                    let plans = Set(points.map { $0.plan.lowercased() }.filter { !$0.isEmpty && $0 != "unknown" })
                    let plan = plans.count > 1 ? "混合" : plans.first?.uppercased() ?? "未知"
                    let usage = localUsage[...].between(start, end).prefix { $0.timestamp <= now }
                    // Synced events are represented at the midpoint of each hour.
                    let peers = peerUsage[...].between(start, end)
                    let codexPlan = pool == .codex ? plan : nil
                    var sample = Sample(codexPlan: codexPlan)
                    let precise = points.filter { !$0.remote }.map { ($0.timestamp, $0.percent) }
                    measureBursts(precise, events: usage, peers: peerUsage[...]) { span, measured in
                        sample.add(span, events: measured)
                    }
                    let coarse = sample.points < 20 ? Sample.hourly(points, usage: usage, peers: peers, codexPlan: codexPlan) : nil
                    if let coarse { sample = coarse }
                    let localTokens = usage.reduce(Int64(0)) { $0 + $1.totalTokens }
                    let peerTokens = peers.reduce(Int64(0)) { $0 + $1.totalTokens }
                    var cycle = QuotaCycle(
                        pool: pool, period: period, plan: plan, start: start, reset: reset, end: end,
                        lastObserved: last.timestamp, lastPercent: last.percent,
                        localTokens: localTokens, peerTokens: peerTokens, recordedTokens: localTokens + peerTokens,
                        sampleTokens: sample.tokens, samplePoints: sample.points, sampleModel: sample.dominantModel,
                        cacheShare: Double(sample.cached) / Double(max(1, sample.tokens)),
                        outputShare: Double(sample.output) / Double(max(1, sample.tokens)),
                        hourlyEstimate: coarse != nil, estimatedCapacity: sample.capacity
                    )
                    let shared = peerUsage[...]
                    let lower = shared.firstAfter(start.addingTimeInterval(-1800))
                    let upper = shared.firstAfter(end.addingTimeInterval(1800), inclusive: true)
                    let overlapsCopy = !copies[...].between(start.addingTimeInterval(-1800), end.addingTimeInterval(1800)).isEmpty
                    let onDevice = deviceUsage[...].between(start, end).prefix { $0.timestamp <= now }
                    if let codexPlan {
                        var speeds = SpeedTotals()
                        for event in onDevice { speeds.add(event, plan: codexPlan) }
                        if speeds.rawTokens > 0 { cycle.localSpeed = speeds }
                        cycle.adjustedCapacity = sample.adjustedCapacity
                    }
                    cycle.progress = QuotaProgress.build(readings: precise, overlapsCopy: overlapsCopy,
                        usage: onDevice, start: start, shared: shared[lower..<upper], codexPlan: codexPlan)
                    cycle.compare(to: previous)
                    if start <= now, now < end, !cycle.endedEarly { activeSeries?(cycle, points) }
                    result.append(cycle)
                    previous = cycle
                }
            }
        }
        return result.sorted { $0.reset > $1.reset }
    }
}

extension ArraySlice where Element == UsageEvent {
    /// Binary search on time-sorted events, retaining the original slice indices.
    func firstAfter(_ date: Date, inclusive: Bool = false) -> Int {
        var lo = startIndex, hi = endIndex
        while lo < hi {
            let m = lo + (hi - lo) / 2
            if self[m].timestamp < date || (!inclusive && self[m].timestamp == date) {
                lo = m + 1
            } else {
                hi = m
            }
        }
        return lo
    }

    func between(_ from: Date, _ to: Date) -> Self {
        self[firstAfter(from, inclusive: true)..<firstAfter(to, inclusive: true)]
    }
}

/// Use the duration from each reading. Some plans report only one window,
/// and the weekly window can arrive in the primary slot.
struct QuotaGroup: Identifiable {
    let pool: QuotaPool
    let rate: RateLimitSnapshot
    let primary: QuotaTokenEstimate?
    let secondary: QuotaTokenEstimate?
    var id: QuotaPool { pool }
    var missingWindow: RateLimitWindowInfo? = nil
    var weeklyOnly: Bool { pool == .codex && rate.isCodexPro }
    var periods: [QuotaPeriod] { weeklyOnly ? [.weekly] : QuotaPeriod.allCases }

    struct Window: Identifiable {
        let value: RateLimitWindowInfo
        let estimate: QuotaTokenEstimate?
        let observedAt: Date
        var id: Int { value.windowMinutes }
    }

    var windows: [Window] {
        var values: [Window] = []
        if let p = rate.primary { values.append(Window(value: p, estimate: primary, observedAt: p.observedAt ?? rate.observedAt)) }
        if let s = rate.secondary, s.windowMinutes != rate.primary?.windowMinutes {
            values.append(Window(value: s, estimate: secondary, observedAt: s.observedAt ?? rate.observedAt))
        }
        if let missingWindow { values.append(Window(value: missingWindow, estimate: nil, observedAt: missingWindow.observedAt ?? rate.observedAt)) }
        if weeklyOnly { return values.filter { $0.id == QuotaPeriod.weekly.rawValue } }
        return values.sorted { $0.id < $1.id }
    }

    static func available(_ snapshot: DashboardSnapshot, cycles: [QuotaCycle], now: Date = Date()) -> [Self] {
        let groups = [
            snapshot.rateLimit.map { Self(pool: .codex, rate: $0, primary: snapshot.quotaEstimate, secondary: nil) },
            snapshot.agyRateLimit.map { Self(pool: .gemini, rate: $0, primary: snapshot.agyQuotaEstimate,
                                              secondary: snapshot.agyWeeklyQuotaEstimate) },
            snapshot.agyPartnerRateLimit.map { Self(pool: .partner, rate: $0, primary: snapshot.agyPartnerQuotaEstimate,
                                                     secondary: snapshot.agyPartnerWeeklyEstimate) }
        ]
        return groups.compactMap { $0 }.map { group in
            var result = group
            let plan = group.rate.planType.lowercased()
            // A poll can report just one of two independent windows. The missing
            // window is display-only. Do not publish it with a new timestamp.
            let windows = group.windows
            guard group.pool == .codex, (group.weeklyOnly ? windows.isEmpty : windows.count == 1),
                  let missing = group.periods.first(where: { period in !windows.contains { $0.id == period.rawValue } }),
                  !["", "unknown", "未知", "混合"].contains(plan),
                  let current = cycles.first(where: {
                      $0.pool == group.pool && $0.plan.lowercased() == plan &&
                      $0.period == missing && $0.start <= now && $0.end > now && !$0.endedEarly
                  }) else { return result }
            result.missingWindow = RateLimitWindowInfo(usedPercent: current.lastPercent,
                                                       windowMinutes: current.period.rawValue, resetsAt: current.reset,
                                                       observedAt: current.lastObserved)
            return result
        }.filter { !$0.windows.isEmpty }
    }
}
