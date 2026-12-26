import Foundation

/// A cumulative measurement at a real quota reading. The shared-account
/// bounds allow for whole-hour peer buckets straddling either endpoint.
struct ProgressPoint: Codable {
    let level: Int
    let time: Date
    let percent: Double
    let total: Int64
    let calls: Int
    let cached: Int64
    let output: Int64
    let model: String?
    let peerFloor: Int64
    let peerCeiling: Int64
    let confirmed: Bool
    var speed: SpeedTotals?
    var adjustedPeerFloor: Double?
    var adjustedPeerCeiling: Double?

    func equivalent(excludeCache: Bool) -> Double? {
        guard let speed else { return Double(tokens(excludeCache: excludeCache)) }
        return excludeCache ? speed.adjustedFresh : speed.adjustedTokens
    }

    var fresh: Int64 { total - cached }
    func tokens(excludeCache: Bool) -> Int64 { excludeCache ? fresh : total }

    func fastShare(excludeCache: Bool) -> Double? {
        guard let speed, speed.unknownTokens == 0 else { return nil }
        if !excludeCache { return speed.fastPercent }
        return fresh > 0 ? 100 * Double(speed.fastFresh) / Double(fresh) : nil
    }

    func comparable(to other: Self) -> Bool {
        guard level == other.level, abs(percent - other.percent) <= 0.5,
              let model, model == other.model, !model.isEmpty, !model.lowercased().contains("unknown"),
              total > 0, other.total > 0 else { return false }
        let a = Double(total), b = Double(other.total)
        return abs(Double(cached) / a - Double(other.cached) / b) <= 0.10 &&
               abs(Double(output) / a - Double(other.output) / b) <= 0.05
    }
}

struct QuotaProgress: Codable {
    let firstPercent: Double
    let lastPercent: Double
    let lastTime: Date
    let regressed: Bool
    let overlapsCopy: Bool
    let points: [Int: ProgressPoint]

    var eligible: Bool { firstPercent <= 1 && !regressed }

    /// Only local readings can pin a precise local counter. A remote reading
    /// is neither a new checkpoint nor corroboration of a tentative crossing.
    static func build(readings: [(timestamp: Date, percent: Double)],
                      overlapsCopy: Bool = false, usage: ArraySlice<UsageEvent>, start: Date,
                      shared: ArraySlice<UsageEvent>, codexPlan: String? = nil) -> Self? {
        guard let first = readings.first, let last = readings.last else { return nil }
        // Walk backwards so a transient 15 → 14 → 15 selects the recovered
        // crossing. A jump 8 → 11 does not manufacture points at 9 or 10.
        var minimum = last.percent
        var regressed = false
        var crossings: [Int: (time: Date, percent: Double)] = [:]
        for reading in readings.reversed() {
            if reading.percent - minimum > 5 { regressed = true }
            minimum = min(minimum, reading.percent)
            let level = Int(reading.percent)
            if level >= 1, minimum >= Double(level), reading.percent - Double(level) <= 0.5 {
                crossings[level] = (reading.timestamp, reading.percent)
            }
        }
        var points: [Int: ProgressPoint] = [:]
        if first.percent <= 1, !regressed, !usage.isEmpty {
            var events = usage[...]
            var totals = UsageBucket()
            var models: [String: Int64] = [:]
            var upper = shared[...], lower = shared[...]
            var speeds = SpeedTotals(), upperSpeeds = SpeedTotals(), lowerSpeeds = SpeedTotals()
            var high: Int64 = 0, low: Int64 = 0
            for level in crossings.keys.sorted() {
                guard let point = crossings[level] else { continue }
                while let event = events.first, event.timestamp <= point.time {
                    if let codexPlan { speeds.add(event, plan: codexPlan) }
                    totals.add(event, cost: 0, savings: 0)
                    models[event.model, default: 0] += event.totalTokens
                    events = events.dropFirst()
                }
                guard totals.totalTokens > 0 else { continue }
                // Midpoints represent [midpoint−1800, midpoint+1800).
                while let bucket = upper.first, bucket.timestamp.addingTimeInterval(-1800) <= point.time {
                    high += bucket.totalTokens
                    if let codexPlan { upperSpeeds.add(bucket, plan: codexPlan) }
                    upper = upper.dropFirst()
                }
                while let bucket = lower.first, bucket.timestamp.addingTimeInterval(1800) <= point.time {
                    if bucket.timestamp.addingTimeInterval(-1800) >= start {
                        low += bucket.totalTokens
                        if let codexPlan { lowerSpeeds.add(bucket, plan: codexPlan) }
                    }
                    lower = lower.dropFirst()
                }
                let lead = models.max { $0.value < $1.value }
                let model = lead.flatMap { Double($0.value) >= Double(totals.totalTokens) * 0.8 ? $0.key : nil }
                points[level] = ProgressPoint(level: level, time: point.time, percent: point.percent,
                    total: totals.totalTokens, calls: totals.calls, cached: totals.cacheRead, output: totals.output,
                    model: model, peerFloor: low, peerCeiling: high, confirmed: last.timestamp > point.time,
                    speed: codexPlan == nil ? nil : speeds,
                    adjustedPeerFloor: codexPlan == nil ? nil : lowerSpeeds.adjustedTokens,
                    adjustedPeerCeiling: codexPlan == nil ? nil : upperSpeeds.adjustedTokens)
            }
        }
        return Self(firstPercent: first.percent, lastPercent: last.percent, lastTime: last.timestamp,
                    regressed: regressed, overlapsCopy: overlapsCopy, points: points)
    }
}

struct ProgressMatch: Identifiable {
    struct Reference {
        let start: Date
        let point: ProgressPoint
        let overlapsCopy: Bool
    }
    let current: ProgressPoint
    let references: [Reference]
    var id: Int { current.level }

    private func median(_ value: (ProgressPoint) -> Double?) -> Double? {
        let values = references.compactMap { value($0.point) }.sorted()
        guard !values.isEmpty, values.count == references.count else { return nil }
        return (values[values.count / 2] + values[(values.count - 1) / 2]) / 2
    }

    func baseline(excludeCache: Bool = false) -> Double {
        median { Double($0.tokens(excludeCache: excludeCache)) } ?? 0
    }

    func change(excludeCache: Bool = false) -> Double? {
        let prior = baseline(excludeCache: excludeCache)
        guard prior > 0 else { return nil }
        return 100 * (Double(current.tokens(excludeCache: excludeCache)) / prior - 1)
    }

    // Normalize each period before taking the median. Missing settings do
    // not turn into Standard when reading a legacy log or hourly snapshot.
    func adjustedBaseline(excludeCache: Bool = false) -> Double? {
        median { $0.equivalent(excludeCache: excludeCache) }
    }

    func referenceFastShare(excludeCache: Bool) -> Double? {
        median { $0.fastShare(excludeCache: excludeCache) }
    }

    func adjustedChange(excludeCache: Bool = false) -> Double? {
        guard let base = adjustedBaseline(excludeCache: excludeCache), base > 0,
              let now = current.equivalent(excludeCache: excludeCache) else { return nil }
        return 100 * (now / base - 1)
    }

    var hasSharedCoverage: Bool {
        current.speed == nil || (current.adjustedPeerCeiling != nil &&
            references.allSatisfy { $0.point.adjustedPeerFloor != nil })
    }

    var adjustedSharedChangeUpper: Double? {
        guard hasSharedCoverage, let amount = current.equivalent(excludeCache: false) else { return nil }
        let floor = median { point in
            point.equivalent(excludeCache: false).map { $0 + (point.adjustedPeerFloor ?? Double(point.peerFloor)) }
        }
        guard let previousLow = floor, previousLow > 0 else { return nil }
        let high = amount + (current.adjustedPeerCeiling ?? Double(current.peerCeiling))
        return 100 * (high / previousLow - 1)
    }

    func meetsThreshold(_ threshold: Int) -> Bool {
        guard current.confirmed, current.calls >= 5,
              references.allSatisfy({ !$0.overlapsCopy && $0.point.confirmed && $0.point.calls >= 5 }),
              let total = adjustedChange(), let fresh = adjustedChange(excludeCache: true),
              let sharedChangeUpper = adjustedSharedChangeUpper else { return false }
        // Also require a decline without cache and under the least favorable
        // assignment of boundary hours. Compare unrounded counts.
        return total <= -Double(threshold) + 1e-9 && fresh <= -10 + 1e-9 &&
            sharedChangeUpper <= -Double(threshold) + 1e-9
    }
}

struct ProgressComparison {
    static let lookback = 3
    static let thresholds = [15, 20, 25, 30, 40, 50]
    static let defaultThreshold = 25
    let cycle: QuotaCycle
    let matches: [ProgressMatch]
    let reason: String

    init(cycle: QuotaCycle, history: [QuotaCycle]) {
        self.cycle = cycle
        var rows: [ProgressMatch] = []
        var note = "尚无同进度、同主要模型且用量构成相近的记录。"
        let samePlan = !["", "未知", "混合", "UNKNOWN"].contains(cycle.plan.uppercased())
        if !samePlan {
            note = "套餐不明确或发生变化，暂不比较。"
        } else if let sample = cycle.progress {
            if sample.regressed {
                note = "本轮额度读数明显回退，已暂停同进度比较。"
            } else if sample.firstPercent > 1 {
                note = "本机首读已超过 1%，缺少本轮起点数据。"
            } else if sample.points.isEmpty {
                note = "正在等待本机用量和可对齐的进度读数。"
            } else {
                let previous = history.filter {
                    $0.pool == cycle.pool && $0.period == cycle.period && $0.end <= cycle.start
                }.sorted { $0.start > $1.start }.prefix(Self.lookback).filter {
                    $0.plan == cycle.plan && $0.progress?.eligible == true
                }
                if previous.isEmpty { note = "前 3 轮里还没有同套餐、从起点采样的记录。" }
                for level in sample.points.keys.sorted() {
                    guard let current = sample.points[level] else { continue }
                    let refs: [ProgressMatch.Reference] = previous.compactMap { row in
                        guard let p = row.progress?.points[level], current.comparable(to: p) else { return nil }
                        return .init(start: row.start, point: p, overlapsCopy: row.progress?.overlapsCopy == true)
                    }
                    let known = refs.filter { $0.point.equivalent(excludeCache: false) != nil }
                    let comparable = known.isEmpty ? refs : known
                    if !comparable.isEmpty { rows.append(.init(current: current, references: comparable)) }
                }
            }
        } else {
            note = "缺少本机额度读数，无法按进度对齐。"
        }
        self.reason = rows.isEmpty ? note : ""
        self.matches = rows
    }

    var latest: ProgressMatch? { matches.last(where: { $0.current.confirmed }) ?? matches.last }

    func signal(threshold: Int) -> ProgressSignal? {
        guard let last = latest, last.id >= 10, let progress = cycle.progress,
              !progress.overlapsCopy, progress.lastPercent - Double(last.id) <= 2, last.meetsThreshold(threshold),
              let earlier = matches.last(where: { $0.id >= 5 && $0.id <= last.id - 5 }),
              earlier.references.map(\.start) == last.references.map(\.start),
              earlier.meetsThreshold(threshold) else { return nil }
        return ProgressSignal(cycle: cycle, earlier: earlier, latest: last)
    }
}

struct ProgressSignal: Identifiable {
    let cycle: QuotaCycle
    let earlier: ProgressMatch
    let latest: ProgressMatch
    var id: String { "\(cycle.pool.rawValue)-\(cycle.period.rawValue)" }
    var decline: String { String(format: "%.1f%%", -(latest.adjustedChange() ?? 0)) }
    var title: String { "\(cycle.pool.name) · \(cycle.period.name)额度可能缩水" }
    var metric: String { cycle.pool == .codex ? "本机折算用量" : "本机 Token" }
    var message: String {
        "用到 \(latest.id)% 时，\(metric)较\(latest.references.count == 1 ? "对照轮" : "近几轮中位数")少 \(decline)。用量变化不代表官方调整限额。"
    }

    static func active(in history: [QuotaCycle], threshold: Int, now: Date = Date()) -> [Self] {
        history.compactMap { cycle in
            guard cycle.start <= now, cycle.end > now, !cycle.endedEarly,
                  let last = cycle.progress?.lastTime,
                  (0...ReadingAge.limit).contains(now.timeIntervalSince(last)) else { return nil }
            return ProgressComparison(cycle: cycle, history: history).signal(threshold: threshold)
        }
    }

    /// Persist just the last successfully delivered reset per provider/window.
    /// Ignore reset jitter and any older history encountered during a rescan.
    func shouldNotify(lastReset: Double?, now: Date = Date()) -> Bool {
        guard cycle.start <= now, now < cycle.end, let progress = cycle.progress,
              (0...ReadingAge.limit).contains(now.timeIntervalSince(progress.lastTime)) else { return false }
        return lastReset.map { cycle.reset.timeIntervalSince1970 > $0 + 60 } ?? true
    }
}
