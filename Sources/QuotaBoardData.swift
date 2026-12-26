import Foundation

/// A single snapshot for both arcs, countdowns and weekly reset markers.
/// The provider's *remaining* allowance is independent of the token estimates.
struct QuotaDial: Identifiable {
    let group: QuotaGroup
    let short: Reading?
    let weekly: Reading?
    var id: QuotaPool { group.pool }

    struct Reading {
        let window: RateLimitWindowInfo
        let remaining: Double
        let countdown: String
        let reset: Date?
        let timeFraction: Double?

        var label: String {
            if remaining > 0 && remaining < 1 { return "<1%" }
            if remaining > 99 && remaining < 100 { return ">99%" }
            return "\(Int(remaining.rounded()))%"
        }

        init?(window: RateLimitWindowInfo?, pool: QuotaPool, now: Date) {
            guard let window, let period = QuotaPeriod(rawValue: window.windowMinutes),
                  (0...100).contains(window.usedPercent) else { return nil }
            self.window = window
            remaining = 100 - window.effectiveUsedPercent(now: now)
            // Idle Google buckets roll their timestamps forward even before first use.
            guard let date = window.resetsAt, date > now,
                  pool == .codex || window.usedPercent > 0 else {
                reset = nil
                timeFraction = nil
                countdown = remaining == 100 ? "待用" : "—"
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
            Reading(window: windows.first { $0.id == period.rawValue }?.value, pool: group.pool, now: now)
        }
        short = reading(.fiveHours)
        weekly = reading(.weekly)
    }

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
