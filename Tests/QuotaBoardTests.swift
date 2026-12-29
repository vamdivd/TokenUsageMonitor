import Foundation

extension MonitorTests {
    static func checkPartnerToggle() throws {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        precondition(home.path.contains("TokenUsageTests."))
        let cli = home.appendingPathComponent(".local/bin/agy")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        let reset = Int(now.timeIntervalSince1970) + 7200
        func fixture(remaining: Double) throws {
            let script = """
            #!/bin/sh
            echo '{"command":{"data":{"groups":[
              {"displayName":"Gemini","buckets":[{"bucketId":"gemini-5h","remainingFraction":0.79,"resetTime":\(reset)}]},
              {"displayName":"Claude and GPT","buckets":[{"bucketId":"3p-5h","remainingFraction":\(remaining),"resetTime":\(reset)}]}
            ]}}}'
            """
            try script.write(to: cli, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        }
        expect(PartnerQuotaPreference.enabled, "existing installations retain both pools by default")
        defer { UserDefaults.standard.removeObject(forKey: PartnerQuotaPreference.key) }
        try fixture(remaining: 0.01)
        let engine = UsageCollectorEngine()
        expect(engine.refreshAgyQuotasViaCLIIfAvailable(), "record both provider buckets")
        let initial = engine.scan()
        expect(initial.agyPartnerRateLimit?.primary?.usedPercent == 99, "partner before disabling")
        var peer = GistSyncService.buildLocalSnapshot(from: initial, deviceId: "another", deviceName: "another")
        GistSyncService.saveCachedPeers([peer], excludingDeviceId: "local")
        let events = scan([event(now, 100, "gemini-pro"), event(now, 150, "claude-opus"),
                           event(now, 200, "gpt-5")], [], provider: "antigravity")
        PartnerQuotaPreference.enabled = false
        let disabled = UsageCollectorEngine()
        expect(!disabled.monitorPartnerQuota, "a new collector reads the saved preference")
        try fixture(remaining: 0.25)
        expect(disabled.refreshAgyQuotasViaCLIIfAvailable(), "Gemini still refreshes")
        let filtered = disabled.scan()
        expect(filtered.agyPartnerRateLimit == nil && filtered.agyRateLimit != nil &&
               filtered.quotaReadings.allSatisfy { $0.pool != .partner }, "local snapshot excludes disabled pool")
        let outgoing = GistSyncService.buildLocalSnapshot(from: initial, deviceId: "local", deviceName: "local")
        expect(outgoing.agyPartnerRateLimit == nil && outgoing.agyRateLimit != nil, "old scan cannot re-export a disabled quota")
        peer.agyPartnerRateLimit = SyncedRateLimit(observedAtEpoch: now.timeIntervalSince1970, planType: "Pro",
                                                    usedPercent: 96, windowMinutes: 300, resetsAtEpoch: Double(reset))
        GistSyncService.saveCachedPeers([peer], excludingDeviceId: "local")
        let cached = GistSyncService.loadCachedPeers(excludingDeviceId: "local")
        expect(cached.first?.agyPartnerRateLimit == nil &&
               GistSyncService.peerReadings(for: cached).filter { $0.pool == .partner }.map(\.percent) == [99],
               "retain archived points without recording a disabled peer reading")
        let merged = disabled.mergeWithPeers(localScan: initial, localDeviceId: "local", localDeviceName: "local", peers: [peer])
        expect(merged.agyPartnerRateLimit == nil && merged.agyPartnerQuotaEstimate == nil &&
               merged.quotaReadings.allSatisfy { $0.pool != .partner }, "block cached and incoming partner data")
        let summary = disabled.aggregate(events, daysWindow: .d30, providerFilter: .all, search: "")
        expect(summary.summary.totalTokens == 450, "all model usage still counts")
        let estimate = disabled.mergeWithPeers(localScan: events, localDeviceId: "local", localDeviceName: "local", peers: [peer])
        expect(estimate.agyQuotaEstimate?.localExactTokens == 100, "partner tokens never count against Gemini")
        disabled.monitorPartnerQuota = true
        expect(disabled.scan().agyPartnerRateLimit?.primary?.usedPercent == 99, "disabled period did not overwrite prior observations")
        expect(disabled.refreshAgyQuotasViaCLIIfAvailable() &&
               disabled.scan().agyPartnerRateLimit?.primary?.usedPercent == 75, "re-enabling resumes monitoring")
    }

    private static func checkQuotaFill() {
        let full = QuotaFill(totalPercent: 110, localPercent: nil, syncedPeersPercent: 30)
        expect(full.total == 1 && full.known == 1 && full.local == 1 && !full.split,
               "uncalibrated usage stays a single bounded segment")
        let empty = QuotaFill(totalPercent: 0, localPercent: 42, syncedPeersPercent: 19)
        expect(empty.total == 0 && empty.known == 0 && empty.local == 0 && !empty.split,
               "zero leaves no visible usage segment")
        let mixed = QuotaFill(totalPercent: 82, localPercent: 21, syncedPeersPercent: 28)
        expect(mixed.split && mixed.hasSynced && abs(mixed.known - 0.49) < 0.000001,
               "known end includes local and synced devices")
        let clipped = QuotaFill(totalPercent: 32, localPercent: -10, syncedPeersPercent: 89)
        expect(clipped.local == 0 && clipped.known == clipped.total && clipped.hasSynced,
               "peers cannot exceed the available share")
        let small = QuotaFill(totalPercent: 81, localPercent: 80.6, syncedPeersPercent: 0.4)
        expect(!small.hasSynced && !small.split, "sub-half-point fragments remain merged")
        for next in [full, empty, clipped, small] {
            let nested = (0...16).allSatisfy { frame in
                func tween(_ from: Double, _ to: Double) -> Double {
                    let t = Double(frame) / 16
                    return (1 - t) * from + t * to
                }
                let total = tween(mixed.total, next.total)
                let known = tween(mixed.known, next.known)
                let local = tween(mixed.local, next.local)
                return 0 <= local && local <= known && known <= total && total <= 1
            }
            expect(nested, "ring and bar segments remain nested while updating")
        }
    }

    static func checkQuotaBoard() {
        checkQuotaFill()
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
            let rate = RateLimitSnapshot(observedAt: base, planType: pool == .codex && first.windowMinutes == 300 ? "plus" : "pro", limitName: "",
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
        expect(read(100, base)?.age == .expired && read(100, base)?.label == "—" && read(100, base)?.reset == nil, "expiry at boundary")
        expect(read(100, base.addingTimeInterval(9))?.countdown == "1m", "avoid zero-minute countdown")
        expect(read(0.1, january)?.label == ">99%" && read(100, january)?.label == "0%", "limits")
        expect(read(.nan, january) == nil && read(120, january) == nil, "invalid percentages")
        let stale = QuotaDial(group: codex, now: base.addingTimeInterval(1801))
        expect(stale.weekly?.age == .stale && stale.weekly?.countdown == "6d 19h" &&
               stale.weekly?.label == "85%" && stale.weekly?.timeFraction != nil &&
               stale.weekly?.lead == nil, "scan time cannot renew an old percentage")
        var past = window(12, january)
        past.observedAt = base.addingTimeInterval(-7200)
        let split = QuotaDial(group: group(.gemini, window(2, base.addingTimeInterval(2000), .fiveHours), past), now: base)
        expect(split.short?.age == .fresh && split.weekly?.age == .stale, "each slot has independent freshness")
        expect(QuotaDial(group: codex, now: base.addingTimeInterval(1800)).weekly?.age == .fresh, "fresh boundary")
        let reset = base.addingTimeInterval(10800)
        let short = QuotaSlot(pool: .codex, period: .fiveHours)
        func trace(_ values: [Double], interval: Double = 600, plans: [String] = [], end: Date? = nil,
                   period: QuotaPeriod = .fiveHours) -> QuotaTrace {
            let samples = values.enumerated().map { i, pct in
                QuotaReading(pool: .codex, period: period, plan: plans.isEmpty ? "plus" : plans[i],
                             timestamp: base.addingTimeInterval(Double(i + 1 - values.count) * interval),
                             reset: end ?? reset, percent: pct)
            }
            return QuotaTrace(period: period, reset: end ?? reset, plan: "plus", samples: samples)
        }
        let rapid = trace([40, 50, 60])
        let high = group(.codex, window(60, reset, .fiveHours))
        func status(_ trace: QuotaTrace, now: Date = base, pct: Double = 60) -> QuotaStatus {
            let d = QuotaDial(group: group(.codex, window(pct, reset, .fiveHours)), now: now)
            return QuotaStatus(dial: d, period: .fiveHours, traces: [short: trace], now: now)!
        }
        let risk = status(rapid)
        expect(risk.reading.paceText == "比匀速多用了 20 个百分点", "budget and elapsed time are distinct")
        expect(risk.fast && risk.exhaust == base.addingTimeInterval(2400), "forecast is measured from last reading")
        expect(risk.shouldNotify(lastReset: nil) && !risk.shouldNotify(lastReset: reset.timeIntervalSince1970 - 60),
               "one pace notice per window with jitter")
        expect(!status(rapid, now: base.addingTimeInterval(1801)).fast, "stale must suppress alerts")
        expect(status(rapid, now: base.addingTimeInterval(10800)).points.isEmpty, "old curve disappears at reset")
        expect(!status(trace([10, 20, 30]), pct: 30).fast, "concentrated use below pace is not a pace alert")
        expect(status(trace([40, 50, 60], end: reset.addingTimeInterval(61))).exhaust == nil, "different reset")
        expect(status(trace([48, 50, 51], interval: 1200), pct: 51).atReset != nil, "forecast to reset")
        expect(trace([20, 40, 60], interval: 60).projectedEnd == nil, "insufficient duration")
        expect(trace([20, 40, 60], interval: 2000).points.last?.segment == 2 &&
               trace([20, 40, 60], interval: 2000).projectedEnd == nil, "do not draw through gaps")
        expect(trace([20, 40, 32]).projectedEnd == nil, "backwards reading invalidates rate")
        expect(trace([30, 30, 30]).projectedEnd == nil, "plateau")
        expect(trace([20, 40, 60], plans: ["pro", "plus", "plus"]).points.count == 2, "no plan mixing")
        expect(trace([25, 35, 45], interval: 7200, end: base.addingTimeInterval(5*86400),
                     period: .weekly).projectedEnd != nil, "weekly range")
        let dense = trace((0..<5000).map { Double($0) / 100 }, interval: 1)
        expect(dense.points.count <= 162 && dense.points.first?.remaining == 100 &&
               dense.points.last?.date == base && dense.projectedEnd != nil, "bounded drawing, raw calculation")
        let ranked = QuotaStatus.prioritized(groups: [partner, high], traces: [short: rapid], now: base)
        expect(ranked.first?.menuTitle == "Codex 5h 余 40%", "earliest estimated exhaustion has priority")
        let empty = group(.gemini, window(100, january))
        expect(QuotaStatus.prioritized(groups: [high, empty], traces: [short: rapid], now: base).first?.id.pool == .gemini,
               "exhausted window first")
        expect(QuotaStatus.prioritized(groups: [codex], traces: [:], now: base.addingTimeInterval(3600)).first?.menuTitle
               == "Codex 7d 上次余 85%", "stale percentage explicitly labeled")
        let end = date(2026, 3, 31, 23)
        let next = group(.codex, window(2, date(2026, 4, 7, 19)))
        let extra = QuotaResetMonth(now: end, dials: [QuotaDial(group: next, now: end)])
        expect(extra.weeks.count == 7 && extra.weeks.last?[1].pools == [.codex], "six-row month with a late reset")
        let leap = QuotaResetMonth(now: date(2028, 2, 29), dials: [])
        expect(leap.weeks.flatMap { $0 }.filter(\.inMonth).count == 29, "leap month")
    }
}
