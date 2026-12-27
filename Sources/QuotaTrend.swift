import Foundation

struct QuotaSlot: Hashable {
    let pool: QuotaPool
    let period: QuotaPeriod
    var name: String { "\(pool.name) \(period.tag)" }
    var noticeKey: String { "quotaPaceNoticeV1.\(pool.rawValue)-\(period.rawValue)" }
}

/// Prepared on the aggregation queue while the already grouped observations are available.
/// No session identifiers or per-request timeline are exported or synced.
struct QuotaTrace {
    struct Point {
        let date: Date
        let remaining: Double
        let segment: Int
    }
    let reset: Date
    let plan: String
    let points: [Point]
    let projectedEnd: Date?
    let reason: String?

    init(period: QuotaPeriod, reset: Date, plan: String, samples: [QuotaReading]) {
        self.reset = reset
        self.plan = plan
        let weekly = period == .weekly
        let maxGap: TimeInterval = weekly ? 6 * 3600 : 30 * 60
        let horizon: TimeInterval = weekly ? 24 * 3600 : 90 * 60
        let minSpan: TimeInterval = weekly ? 4 * 3600 : 15 * 60
        let start = reset.addingTimeInterval(-period.duration)
        var raw = [Point]()
        var segment = 0
        // Samples arrive sorted by time. Collapse simultaneous local/peer reports.
        for sample in samples {
            if sample.plan.lowercased() != plan.lowercased() {
                raw.removeAll(keepingCapacity: true)
                continue
            }
            if raw.last?.date == sample.timestamp { raw.removeLast() }
            let remaining = 100 - sample.percent
            if let last = raw.last, sample.timestamp.timeIntervalSince(last.date) > maxGap ||
                remaining > last.remaining + 0.02 {
                segment += 1
            }
            raw.append(Point(date: sample.timestamp, remaining: remaining, segment: segment))
        }

        // Use only measured change, never an assumed initial 100% reading.
        let last = raw.last
        let tail = last.flatMap { end in
            raw.firstIndex { $0.segment == end.segment && end.date.timeIntervalSince($0.date) <= horizon }
        }
        if ["", "unknown", "未知", "混合"].contains(plan.lowercased()) {
            projectedEnd = nil
            reason = "套餐不明确，暂不预测"
        } else if let last, last.date.timeIntervalSince(start) < period.duration * 0.05 {
            projectedEnd = nil
            reason = "本轮刚开始，暂不预测"
        } else if let last, let i = tail, raw.count - i >= 3,
                  last.date.timeIntervalSince(raw[i].date) >= minSpan {
            let drop = raw[i].remaining - last.remaining
            if drop >= 3, last.remaining > 0 {
                let elapsed = last.date.timeIntervalSince(raw[i].date)
                projectedEnd = last.date.addingTimeInterval(elapsed * last.remaining / drop)
                reason = nil
            } else {
                projectedEnd = nil
                reason = "近期变化不足 3 个百分点，暂不预测"
            }
        } else {
            projectedEnd = nil
            reason = "连续采样不足，暂不预测"
        }
        // Keep the first and last actual observation in each time bin. Segment
        // IDs survive compression, so gaps or replenishments never become lines.
        if raw.count <= 160 {
            points = raw
            return
        }
        var display = [Point]()
        var previous: Int?
        var firstInBin = false
        for point in raw {
            let bin = Int(max(0, point.date.timeIntervalSince(start)) * 80 / period.duration)
            if bin == previous, !firstInBin { display.removeLast() }
            firstInBin = bin != previous
            display.append(point)
            previous = bin
        }
        points = display
    }

    static func analyze(local: ScanResult, merged: ScanResult, overview: DashboardSnapshot,
                        now: Date = Date()) -> (cycles: [QuotaCycle], traces: [QuotaSlot: Self]) {
        let groups = QuotaGroup.available(overview, cycles: [], now: now)
        var traces = [QuotaSlot: Self]()
        let cycles = QuotaHistory.cycles(local: local, merged: merged, now: now) { cycle, points in
            let slot = QuotaSlot(pool: cycle.pool, period: cycle.period)
            var series = points
            // The live daemon reports unchanged levels more frequently than the disk log.
            if let group = groups.first(where: { $0.pool == cycle.pool }),
               let window = group.windows.first(where: { $0.id == cycle.period.rawValue }),
               let reset = window.value.resetsAt, abs(reset.timeIntervalSince(cycle.reset)) <= 60,
               window.observedAt > cycle.lastObserved, window.observedAt <= now, window.observedAt < reset,
               (0...100).contains(window.value.usedPercent) {
                series.append(QuotaReading(pool: cycle.pool, period: cycle.period, plan: group.rate.planType,
                    timestamp: window.observedAt, reset: reset, percent: window.value.usedPercent))
            }
            traces[slot] = Self(period: cycle.period, reset: cycle.reset, plan: series.last?.plan ?? cycle.plan, samples: series)
        }
        return (cycles, traces)
    }
}

struct QuotaStatus: Identifiable {
    let id: QuotaSlot
    let reading: QuotaDial.Reading
    let points: [QuotaTrace.Point]
    let exhaust: Date?
    let atReset: Double?
    private let reason: String?

    init?(dial: QuotaDial, period: QuotaPeriod, traces: [QuotaSlot: QuotaTrace], now: Date) {
        guard let value = dial.reading(period) else { return nil }
        id = QuotaSlot(pool: dial.id, period: period)
        reading = value
        if let reset = value.reset, let trace = traces[id],
           abs(trace.reset.timeIntervalSince(reset)) <= 60,
           trace.plan.lowercased() == dial.group.rate.planType.lowercased(),
           let last = trace.points.last, last.date == value.observedAt,
           abs(last.remaining - value.remaining) < 0.02 {
            points = trace.points
            reason = trace.reason ?? "等待新读数确认"
            if value.age == .fresh, let end = trace.projectedEnd, end > now {
                exhaust = end < reset ? end : nil
                atReset = max(0, last.remaining * end.timeIntervalSince(reset) / end.timeIntervalSince(last.date))
            } else {
                exhaust = nil
                atReset = nil
            }
        } else {
            reason = nil
            points = value.reset == nil ? [] : [.init(date: value.observedAt, remaining: value.remaining, segment: 0)]
            exhaust = nil
            atReset = nil
        }
    }

    var fast: Bool {
        guard let reset = reading.reset, let exhaust, let lead = reading.lead else { return false }
        return lead >= 10 && reset.timeIntervalSince(exhaust) >= id.period.duration * 0.10
    }

    func shouldNotify(lastReset: Double?) -> Bool {
        guard fast, let reset = reading.reset else { return false }
        return lastReset.map { reset.timeIntervalSince1970 > $0 + 60 } ?? true
    }

    var outcome: String {
        if reading.age == .expired { return "上轮已结束，暂无本轮读数" }
        if reading.age == .stale { return "上次 " + reading.stamp + " · 暂停预测" }
        if reading.remaining == 0 { return "额度已用完" }
        if reading.reset == nil { return reading.remaining == 100 ? "满额待用" : "重置时间未知" }
        if let exhaust { return "预计 " + Formatters.dateTimeShort.string(from: exhaust) + " 用完" }
        if let atReset { return "重置时预计剩余 " + Formatters.percent(atReset, digits: 0) }
        return reason ?? "连续采样不足，暂不预测"
    }

    var menuTitle: String {
        switch reading.age {
        case .expired: return id.name + " 上轮结束"
        case .stale: return id.name + " 上次余 " + reading.label
        case .fresh: return id.name + " 余 " + reading.label
        }
    }

    private var rank: Int {
        if reading.age == .expired { return 5 }
        if reading.age == .stale { return 4 }
        if reading.remaining == 0 { return 0 }
        if exhaust != nil { return 1 }
        return reading.remaining < 100 ? 2 : 3
    }

    static func prioritized(groups: [QuotaGroup], traces: [QuotaSlot: QuotaTrace], now: Date = Date()) -> [Self] {
        groups.flatMap { group in
            let dial = QuotaDial(group: group, now: now)
            return group.periods.compactMap { Self(dial: dial, period: $0, traces: traces, now: now) }
        }.sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if let x = a.exhaust, let y = b.exhaust, x != y { return x < y }
            return a.reading.remaining < b.reading.remaining
        }
    }
}
