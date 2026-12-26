import Foundation

extension MonitorTests {
    static func checkQuotaBoard() {
        let cal = Formatters.calendarUTC8
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
            cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
        }
        let base = date(2026, 12, 27, 1)
        let january = date(2027, 1, 2, 21)
        func window(_ used: Double, _ reset: Date?, _ period: QuotaPeriod = .weekly) -> RateLimitWindowInfo {
            RateLimitWindowInfo(usedPercent: used, windowMinutes: period.rawValue, resetsAt: reset)
        }
        func group(_ pool: QuotaPool, _ first: RateLimitWindowInfo, _ second: RateLimitWindowInfo? = nil) -> QuotaGroup {
            let rate = RateLimitSnapshot(observedAt: base, planType: "pro", limitName: "",
                                         primary: first, secondary: second)
            return QuotaGroup(pool: pool, rate: rate, primary: nil, secondary: nil)
        }
        let codex = group(.codex, window(15, january))
        let gemini = group(.gemini, window(38, base.addingTimeInterval(89 * 60), .fiveHours),
                           window(39, base.addingTimeInterval(3600)))
        let partner = group(.partner, window(99.9, january))
        let groups = [gemini, partner, codex]
        let visible = QuotaDial.visible(groups, selecting: .gemini, now: base)
        expect(visible.map(\.id) == [.codex, .gemini], "independent pool selection")
        expect(visible[0].short == nil && visible[0].weekly?.label == "85%", "weekly can be primary")
        expect(visible[0].weekly?.countdown == "6d 20h", "remaining time across years")
        expect(visible[1].short?.label == "62%" && visible[1].short?.countdown == "1h 29m", "short window")
        expect(abs((visible[1].short?.timeFraction ?? 0) - 89.0 / 300) < 0.001, "time arc, distinct from quota")
        let month = QuotaResetMonth(now: base, dials: visible)
        let days = month.weeks.flatMap { $0 }
        expect(month.title == "2026年12月" && month.weeks.count == 5, "calendar shape")
        expect(days.first?.id == date(2026, 11, 30) && days.last?.id == date(2027, 1, 3), "Monday through Sunday")
        expect(days.filter(\.today).count == 1 && days.first(where: \.today)?.pools == [.gemini], "today also resets")
        expect(days.filter { !$0.inMonth && $0.pools == [.codex] }.first?.number == 2, "next year reset")
        let switched = QuotaDial.visible(groups, selecting: .partner, now: base)
        expect(switched[1].weekly?.label == "<1%", "non-zero allowance must not look empty")
        let same = QuotaResetMonth(now: base, dials: switched).weeks.flatMap { $0 }.filter { !$0.pools.isEmpty }
        expect(same.count == 1 && same[0].pools == [.codex, .partner], "same-day markers coexist")
        expect(QuotaDial.visible([gemini], selecting: .partner, now: base).map(\.id) == [.gemini], "pool disappears")
        expect(QuotaDial.visible([], selecting: .gemini, now: base).isEmpty, "no placeholder data")
        func read(_ pct: Double, _ reset: Date?, _ pool: QuotaPool = .codex) -> QuotaDial.Reading? {
            QuotaDial.Reading(window: window(pct, reset), pool: pool, now: base)
        }
        expect(read(22, nil)?.reset == nil && read(22, nil)?.countdown == "—", "unknown reset")
        expect(read(0, january, .gemini)?.reset == nil, "no idle rolling date")
        expect(read(100, base)?.remaining == 100 && read(100, base)?.reset == nil, "expiry at boundary")
        expect(read(100, base.addingTimeInterval(9))?.countdown == "1m", "avoid zero-minute countdown")
        expect(read(0.1, january)?.label == ">99%" && read(100, january)?.label == "0%", "limits")
        expect(read(.nan, january) == nil && read(120, january) == nil, "invalid percentages")
        let end = date(2026, 3, 31, 23)
        let next = group(.codex, window(2, date(2026, 4, 7, 19)))
        let extra = QuotaResetMonth(now: end, dials: [QuotaDial(group: next, now: end)])
        expect(extra.weeks.count == 7 && extra.weeks.last?[1].pools == [.codex], "six-row month with a late reset")
        let leap = QuotaResetMonth(now: date(2028, 2, 29), dials: [])
        expect(leap.weeks.flatMap { $0 }.filter(\.inMonth).count == 29, "leap month")
    }
}
