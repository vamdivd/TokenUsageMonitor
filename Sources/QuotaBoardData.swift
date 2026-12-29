import Foundation

/// Cumulative endpoints, shared by the used-quota bars and rings. Keeping the
/// layers in order also keeps them inside the total as the values interpolate.
struct QuotaFill: Equatable {
    let total: Double
    let known: Double
    let local: Double
    let hasSynced: Bool
    let split: Bool

    init(totalPercent: Double, localPercent: Double?, syncedPeersPercent: Double) {
        total = min(1, max(0, totalPercent / 100))
        local = min(total, max(0, (localPercent ?? totalPercent) / 100))
        let synced = min(total - local, max(0, syncedPeersPercent / 100))
        known = min(total, local + synced)
        // Keep the existing half-point threshold for distinguishable segments.
        hasSynced = synced > 0.005
        split = hasSynced || total - local - synced > 0.005
    }
}

enum ReadingAge {
    case fresh, stale, expired
    static let limit: TimeInterval = 1800
    init(window: RateLimitWindowInfo, observedAt: Date, now: Date) {
        if let reset = window.resetsAt, now >= reset { self = .expired }
        else if !(-60...Self.limit).contains(now.timeIntervalSince(observedAt)) { self = .stale }
        else { self = .fresh }
    }
}

extension QuotaGroup.Window {
    func age(at now: Date = Date()) -> ReadingAge {
        ReadingAge(window: value, observedAt: observedAt, now: now)
    }
}

extension QuotaPeriod {
    var tag: String { self == .weekly ? "7d" : "5h" }
}

/// A single snapshot for both arcs, countdowns and weekly reset markers.
/// The provider's *remaining* allowance is independent of the token estimates.
struct QuotaDial: Identifiable {
    let group: QuotaGroup
    let short: Reading?
    let weekly: Reading?
    var id: QuotaPool { group.pool }

    struct Reading {
        let window: RateLimitWindowInfo
        let period: QuotaPeriod
        let observedAt: Date
        let age: ReadingAge
        let remaining: Double
        let countdown: String
        let reset: Date?
        let timeFraction: Double?

        var lead: Double? {
            guard age == .fresh, let timeFraction else { return nil }
            return timeFraction * 100 - remaining
        }
        var paceText: String? {
            guard let lead else { return nil }
            let delta = Int(abs(lead).rounded())
            if delta == 0 { return "消耗与匀速基本一致" }
            return "比匀速\(lead > 0 ? "多" : "少")用了 \(delta) 个百分点"
        }
        var label: String {
            guard age != .expired else { return "—" }
            if remaining > 0 && remaining < 1 { return "<1%" }
            if remaining > 99 && remaining < 100 { return ">99%" }
            return "\(Int(remaining.rounded()))%"
        }

        init?(window: RateLimitWindowInfo?, pool: QuotaPool, now: Date, observedAt: Date? = nil) {
            guard let window, let period = QuotaPeriod(rawValue: window.windowMinutes),
                  (0...100).contains(window.usedPercent) else { return nil }
            self.window = window
            self.period = period
            self.observedAt = window.observedAt ?? observedAt ?? now
            age = ReadingAge(window: window, observedAt: self.observedAt, now: now)
            // Expiry is not evidence of a refill. Keep the original value for history only.
            remaining = 100 - window.usedPercent
            // Idle Google buckets roll their timestamps forward even before first use.
            guard let date = window.resetsAt, date > now,
                  pool == .codex || window.usedPercent > 0 else {
                reset = nil
                timeFraction = nil
                countdown = age == .expired ? "上轮结束" : (remaining == 100 ? "待用" : "—")
                return
            }
            reset = date
            let seconds = date.timeIntervalSince(now)
            timeFraction = min(1, seconds / period.duration)
            let minutes = max(1, Int(seconds / 60))
            let hours = minutes / 60
            if hours >= 24 { countdown = "\(hours / 24)d \(hours % 24)h" }
            else if hours >= 1 { countdown = "\(hours)h \(minutes % 60)m" }
            else { countdown = "\(minutes)m" }
        }
    }

    init(group: QuotaGroup, now: Date) {
        self.group = group
        let windows = group.windows
        func reading(_ period: QuotaPeriod) -> Reading? {
            guard let item = windows.first(where: { $0.id == period.rawValue }) else { return nil }
            return Reading(window: item.value, pool: group.pool, now: now, observedAt: item.observedAt)
        }
        short = reading(.fiveHours)
        weekly = reading(.weekly)
    }

    func reading(_ period: QuotaPeriod) -> Reading? { period == .weekly ? weekly : short }

    static func visible(_ groups: [QuotaGroup], selecting pool: QuotaPool, now: Date) -> [Self] {
        let codex = groups.first { $0.pool == .codex }
        let google = groups.filter { $0.pool != .codex }
        let selected = google.first { $0.pool == pool } ?? google.first
        return [codex, selected].compactMap { $0.map { Self(group: $0, now: now) } }
    }
}

/// Monday-first month, including the next week when a reset crosses the month boundary.
struct QuotaResetMonth {
    struct Day: Identifiable {
        let id: Date
        let number: Int
        let inMonth: Bool
        let today: Bool
        let pools: [QuotaPool]
    }

    let title: String
    let weeks: [[Day]]

    init(now: Date, dials: [QuotaDial]) {
        let calendar = Formatters.calendarUTC8
        title = "\(calendar.component(.year, from: now))年\(calendar.component(.month, from: now))月"
        let today = calendar.startOfDay(for: now)
        let month = calendar.dateInterval(of: .month, for: today)!
        let lead = (calendar.component(.weekday, from: month.start) + 5) % 7
        let first = calendar.date(byAdding: .day, value: -lead, to: month.start)!
        let resets = dials.compactMap { dial in
            dial.weekly?.reset.map { (calendar.startOfDay(for: $0), dial.id) }
        }
        let last = max(month.end.addingTimeInterval(-1), resets.map(\.0).max() ?? today)
        let span = calendar.dateComponents([.day], from: first, to: last).day!
        // A late reset can fall a week past the last row of a six-row month.
        weeks = (0...min(span / 7, 6)).map { week in
            (0..<7).map { weekday in
                let date = calendar.date(byAdding: .day, value: week * 7 + weekday, to: first)!
                return Day(id: date, number: calendar.component(.day, from: date),
                           inMonth: date >= month.start && date < month.end, today: date == today,
                           pools: resets.filter { $0.0 == date }.map(\.1))
            }
        }
    }
}
