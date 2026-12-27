import Foundation

extension MonitorTests {
    static func checkCodexQuota() throws {
        let end = Int(now.timeIntervalSince1970) + 86_400
        let week = #"{"windowDurationMins":10080,"usedPercent":7,"resetsAt":\#(end)}"#
        let short = #"{"windowDurationMins":300,"usedPercent":33,"resetsAt":\#(end - 86_000)}"#
        let body = """
        {"rateLimitsByLimitId":{"codex":{"planType":"pro","primary":\(week),"secondary":null},
        "other":{"limitId":"other","primary":\(short)}},"rateLimits":{"limitId":"other","primary":\(short)}}
        """
        func decode(_ text: String) throws -> RateLimitSnapshot {
            try CodexQuotaClient.decode(Data(text.utf8), now: now)
        }
        let pro = try decode(body)
        expect(pro.isCodexPro && pro.primary?.windowMinutes == 10080 && pro.secondary == nil,
               "use the named Codex bucket, even when primary is weekly")
        for plan in ["Pro", "pro_lite", "pro-100", "pro_200", "PRO 500"] {
            let rate = try decode(#"{"rateLimits":{"planType":"\#(plan)","primary":\#(short),"secondary":\#(week)}}"#)
            expect(rate.isCodexPro && rate.primary?.usedPercent == 7 && rate.secondary == nil, "weekly Pro variant")
        }
        let plus = try decode(#"{"rateLimits":{"planType":"plus","primary":\#(short),"secondary":\#(week)}}"#)
        expect(plus.window(.fiveHours)?.usedPercent == 33 && plus.window(.weekly)?.usedPercent == 7,
               "keep two windows for other plans")
        let previous = RateLimitSnapshot(observedAt: now.addingTimeInterval(-2400), planType: "pro",
                                         limitName: "", primary: plus.primary, secondary: plus.secondary)
        let legacy = QuotaGroup(pool: .codex, rate: previous, primary: nil, secondary: nil)
        expect(legacy.periods == [.weekly] && legacy.windows.map(\.id) == [10080],
               "legacy Pro logs cannot revive a current 5h slot")
        let initialTime = Date(timeIntervalSince1970: Double(end - 86400))
        let oldRead = QuotaDial(group: legacy, now: initialTime).weekly
        let later = QuotaDial(group: legacy, now: initialTime.addingTimeInterval(3600)).weekly
        expect(oldRead?.countdown == "1d 0h" && later?.countdown == "23h 0m" &&
               oldRead?.label == later?.label && oldRead?.observedAt == later?.observedAt,
               "clock moves without a new quota reading, remaining allowance does not")
        let changedReset = try decode(body.replacingOccurrences(of: "\(end)", with: "\(end - 36000)"))
        let updated = CodexQuotaCache.latest(log: previous, poll: changedReset, now: now)!
        let adjusted = QuotaGroup(pool: .codex, rate: updated, primary: nil, secondary: nil)
        expect(QuotaDial(group: adjusted, now: initialTime.addingTimeInterval(3600)).weekly?.countdown == "13h 0m",
               "a new reset timestamp immediately replaces the old countdown")
        expect(QuotaStatus.prioritized(groups: [legacy], traces: [:], now: now).map(\.id.period) == [.weekly],
               "no 5h pace, menu or user notifications on Pro")
        let google = QuotaGroup(pool: .gemini, rate: previous, primary: nil, secondary: nil)
        expect(!google.weeklyOnly && google.windows.count == 2, "Google Pro unaffected")
        for invalid in ["{}", #"{"rateLimits":{"limitId":"other","primary":\#(short)}}"#,
                        #"{"rateLimits":{"planType":"pro","primary":\#(short)}}"#,
                        body.replacingOccurrences(of: "10080", with: "17"),
                        body.replacingOccurrences(of: "\"usedPercent\":7", with: "\"usedPercent\":101"),
                        body.replacingOccurrences(of: "\(end)", with: "1000")] {
            expect((try? decode(invalid)) == nil, "invalid account replies must never overwrite valid data")
        }

        var gate = CodexQuotaPolling()
        expect(!gate.begin(.menu, current: pro, now: now.addingTimeInterval(299)), "fresh opening skips RPC")
        expect(gate.begin(.menu, current: pro, now: now.addingTimeInterval(300)), "five-minute opening refreshes")
        expect(!gate.begin(.manual, current: nil, now: now.addingTimeInterval(301)), "coalesce in-flight reads")
        gate.finish()
        expect(!gate.begin(.menu, current: nil, now: now.addingTimeInterval(320)), "back off after failures")
        expect(gate.begin(.manual, current: nil, now: now.addingTimeInterval(320)), "allow manual retry")
        gate.finish()
        expect(gate.begin(.scheduled, current: pro, now: now.addingTimeInterval(620)), "automatic refresh")
        gate.finish()
        let justReset = RateLimitSnapshot(observedAt: now.addingTimeInterval(640), planType: "plus",
                                          limitName: "", primary: plus.primary, secondary: plus.secondary)
        expect(gate.begin(.menu, current: justReset, now: now.addingTimeInterval(660)), "reset beats freshness")
        let partial = RateLimitSnapshot(observedAt: now.addingTimeInterval(90), planType: "plus",
                                        limitName: "", primary: plus.secondary, secondary: nil)
        let joined = CodexQuotaCache.latest(log: partial, poll: plus, now: now.addingTimeInterval(100))
        expect(joined?.observedAt == partial.observedAt && joined?.window(.fiveHours)?.observedAt == now,
               "newer logs win without rejuvenating independent windows")
        expect(CodexQuotaCache.latest(log: partial, poll: plus, now: now.addingTimeInterval(500))?.secondary == nil,
               "do not restore an expired window")
        expect(CodexQuotaCache.latest(log: previous, poll: pro, now: now)?.secondary == nil,
               "never restore a historical Pro 5h window")
        let cache = CodexQuotaCache()
        defer { try? FileManager.default.removeItem(at: cache.url) }
        try cache.save(pro)
        expect(cache.load(now: now)?.observedAt == now && cache.load(now: now.addingTimeInterval(9*86400)) == nil,
               "cache preserves observation time and expires")
        expect(CodexQuotaCache(home: "/another").load() == nil, "isolate different Codex homes")
        let engine = UsageCollectorEngine()
        let live = engine.scan()
        expect(live.rateLimit?.primary?.usedPercent == 7 && live.quotaReadings.isEmpty && live.sessions.isEmpty,
               "account-only reads never synthesize a token event or a historical sample")
        let historical = history(scan([], [reading(now.addingTimeInterval(-60), 0, 20, period: .fiveHours)]))
        let dashboard = engine.aggregate(live, daysWindow: .d30, providerFilter: .all, search: "")
        let shown = QuotaGroup.available(dashboard, cycles: historical, now: now)
        expect(!historical.isEmpty && shown.first?.windows.map(\.id) == [10080],
               "actual 5h history remains accessible but is never backfilled into Pro")
        try Data("corrupt".utf8).write(to: cache.url)
        expect(cache.load() == nil, "malformed cache falls back to logs")

        // A local fake server enforces the exact read-only request sequence.
        let cli = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("mock-codex")
        func script(_ lines: String) throws {
            try Data(("#!/bin/sh\nset -eu\n" + lines + "\n").utf8).write(to: cli)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        }
        try script("""
        [ "$*" = 'app-server --listen stdio://' ]
        read -r line
        case "$line" in *'"initialize"'*) ;; *) exit 1 ;; esac
        echo '{"id":1,"result":{}}'
        read -r line
        case "$line" in *'"initialized"'*) ;; *) exit 2 ;; esac
        read -r line
        case "$line" in *'account/rateLimits/read'*) ;; *) exit 3 ;; esac
        echo '{"method":"notice"}'
        echo '{"id":99,"result":{}}'
        printf '%s\\n' '{"id":2,"result":\(body.replacingOccurrences(of: "\n", with: ""))}'
        """)
        let client = try CodexQuotaClient.read(using: cli, timeout: 3)
        expect(client.primary?.usedPercent == 7 && client.secondary == nil, "ignore unrelated app-server messages")
        try script("read -r line\necho '{\"id\":1,\"error\":{\"code\":42}}'")
        do { _ = try CodexQuotaClient.read(using: cli); expect(false, "RPC error") }
        catch CodexQuotaClient.Failure.unavailable { expect(true, "RPC error") }
        try script("exec /bin/sleep 10")
        do { _ = try CodexQuotaClient.read(using: cli, timeout: 0.1); expect(false, "timeout") }
        catch CodexQuotaClient.Failure.timeout { expect(true, "timeout") }
        do { _ = try CodexQuotaClient.read(using: nil); expect(false, "missing CLI") }
        catch CodexQuotaClient.Failure.missingCLI { expect(true, "missing CLI") }
    }
}
