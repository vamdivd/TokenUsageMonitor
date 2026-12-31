import Foundation

extension MonitorTests {
    static func checkSpeeds() throws {
        let model = "gpt-6.3-astra"
        let start = now.addingTimeInterval(-1500)
        func cycles(_ rates: [(Int64, CodexSpeed?)], period: QuotaPeriod = .weekly,
                    name: String = "gpt-6.3-astra") -> [QuotaCycle] {
            var readings: [QuotaReading] = []
            var calls: [UsageEvent] = []
            for (age, rate) in rates.enumerated() {
                let origin = start.addingTimeInterval(-period.duration * Double(age))
                readings.append(reading(origin, 0, 0, period: period))
                for n in 1...20 {
                    let offset = Double(n * 60)
                    readings.append(reading(origin, offset, Double(n), period: period))
                    calls.append(event(origin.addingTimeInterval(offset), rate.0, name, cache: rate.0 / 2, speed: rate.1))
                }
                readings.append(reading(origin, 1230, 20, period: period))
            }
            return history(scan(calls, readings))
        }
        func report(_ rows: [QuotaCycle]) -> ProgressComparison {
            ProgressComparison(cycle: rows[0], history: rows)
        }
        let stable = cycles([(50, .fast), (100, .standard)])
        let flat = report(stable)
        expect(flat.latest?.change() == -50 && flat.latest?.adjustedChange() == 0, "half the raw tokens at double usage")
        expect(flat.latest?.adjustedChange(excludeCache: true) == 0 && flat.signal(threshold: 25) == nil, "fast mode false alert suppressed")
        expect(stable[0].rawChangePercent == -50 && stable[0].changePercent == 0, "capacity comparison uses normalized samples")
        expect(stable[0].estimatedCapacity == 5000 && stable[0].adjustedCapacity == 10000, "raw estimate preserved")
        expect(stable[0].recordedTokens == 1000 && stable[0].localSpeed?.adjustedTokens == 2000, "cycle speed totals")
        let short = cycles([(30, .fast), (100, .standard)], period: .fiveHours)
        let alert = report(short).signal(threshold: 25)
        expect(alert?.decline == "40.0%" && alert?.message.contains("折算") == true, "real drop reported after normalization")
        expect(report(cycles([(120, .standard), (100, .fast)])).signal(threshold: 25)?.decline == "40.0%",
               "raw increase can mask a normalized decrease")
        let mixed = report(cycles([(50, .fast), (100, .standard), (60, .fast), (140, .standard)]))
        expect(mixed.latest?.adjustedBaseline() == 2400 && mixed.latest?.baseline() == 2000,
               "normalize each reference before computing median")
        expect(mixed.latest?.referenceFastShare(excludeCache: false) == 0 && mixed.signal(threshold: 25) == nil,
               "per-cycle share median and comparison")
        let missing = report(cycles([(30, nil), (100, .standard)]))
        expect(missing.latest?.change() != nil && missing.latest?.adjustedChange() == nil &&
               missing.signal(threshold: 25) == nil, "unmarked local records remain raw")
        let legacy = report(cycles([(20, .fast), (100, nil)]))
        expect(legacy.latest?.adjustedBaseline() == nil && legacy.signal(threshold: 25) == nil, "unmarked references never alert")
        let partial = report(cycles([(20, .fast), (100, nil), (100, .standard)]))
        expect(partial.latest?.references.count == 1 && partial.latest?.adjustedBaseline() == 2000, "omit incomplete references")
        let other = report(cycles([(20, .fast), (100, .standard)], name: "unlisted"))
        expect(other.latest?.adjustedChange() == nil && other.signal(threshold: 25) == nil, "unknown multiplier cannot trigger")
        expect(CodexSpeed.fast.multiplier(model: "gpt-6.1-sol", plan: "pro", date: now) == 2.5, "included usage by model")
        expect(CodexSpeed.fast.multiplier(model: model, plan: "unknown", date: now) == nil, "no plan no fast assumption")
        expect(CodexSpeed.fast.multiplier(model: model, plan: "business", date: Date(timeIntervalSince1970: 1_798_790_399)) == 1,
               "temporary Business rate")
        expect(CodexSpeed.fast.multiplier(model: model, plan: "business", date: Date(timeIntervalSince1970: 1_798_790_400)) == 2 &&
               CodexSpeed.fast.multiplier(model: "gpt-6.1-sol", plan: "team", date: Date(timeIntervalSince1970: 1_798_790_400)) == 2.5,
               "post-promotion Business and Team fall back to model tier multipliers")
        expect(CodexSpeed.fast.multiplier(model: "gpt-6.3-astra-2026-12-01", plan: "pro-200", date: now) == 2 &&
               CodexSpeed.fast.multiplier(model: "gpt-6.2-sol-preview", plan: "pro500", date: now) == 2 &&
               CodexSpeed.fast.multiplier(model: "unlisted-2026-12-01", plan: "pro", date: now) == nil,
               "date/preview suffixes and Pro tiers normalized without guessing unknown models")
        expect(CodexSpeed(tier: "ultrafast") == .ultrafast && CodexSpeed(tier: "auto") == nil, "ultrafast distinguished from fast")
        var totals = SpeedTotals()
        let fast = event(start, 90, model, cache: 80, speed: .fast)
        let standard = event(start, 10, model, speed: .standard)
        totals.add(fast, plan: "PRO")
        totals.add(standard, plan: "PRO")
        expect(totals.fastPercent == 90 && totals.fastCalls == 1 && totals.calls == 2, "share weighted by raw tokens not calls")
        expect(totals.adjustedTokens == 190 && totals.adjustedFresh == 30 && totals.fastFresh == 10, "per-event cache removal")
        var mixedSpeed = SpeedTotals()
        mixedSpeed.add(event(start, 3, "gpt-6-sol", speed: .fast), plan: "pro")
        mixedSpeed.add(event(start, 3, "gpt-6-sol", speed: .fast), plan: "pro")
        expect(mixedSpeed.roundedAmount == 15, "keep fractional multipliers until display")
        let raw = scan([fast,standard], [])
        let wire = GistSyncService.buildLocalSnapshot(from: raw, deviceId: "dev", deviceName: "test")
        let roundTrip = try JSONDecoder().decode(DeviceSyncSnapshot.self, from: JSONEncoder().encode(wire))
        let restored = GistSyncService.toEnrichedSessions(peer: roundTrip)[0].parsed.events
        expect(restored.count == 2 && restored.map(\.speed) == [.fast,.standard], "separate speed buckets for same hour and model")
        expect(restored.reduce(0) { $0 + $1.totalTokens } == 100, "speed buckets preserve raw tokens")
        let encoded = try JSONEncoder().encode(wire.sessions[0].hourlyBuckets[0])
        var fields = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        fields.removeValue(forKey: "speed")
        let old = try JSONDecoder().decode(SyncedHourBucket.self, from: JSONSerialization.data(withJSONObject: fields))
        expect(old.speed == nil, "legacy hourly summaries decode without guessing Standard")
        var copy = short
        let readings = [(start, 0.0), (start.addingTimeInterval(300), 5.0),
                        (start.addingTimeInterval(1200), 20.0), (start.addingTimeInterval(1230), 20.0)]
        let local = (1...20).map { event(start.addingTimeInterval(Double($0*60)), 60, model, cache: 30) }
        func withPeer(_ speed: CodexSpeed?) -> ProgressComparison {
            let peer = [event(start.addingTimeInterval(1800), 60, model, speed: speed)]
            copy[0].progress = QuotaProgress.build(readings: readings, usage: local[...], start: start, shared: peer[...], codexPlan: "PRO")
            return report(copy)
        }
        expect(withPeer(.standard).signal(threshold: 25) != nil, "standard peer within threshold")
        expect(withPeer(.fast).signal(threshold: 25) == nil, "use weighted peer upper bound at both points")
        expect(withPeer(nil).signal(threshold: 25) == nil && withPeer(nil).latest?.hasSharedCoverage == false, "unknown peer suppresses notification")
        let data = try QuotaHistory.export(stable)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([QuotaCycle].self, from: data)
        expect(decoded[0].progress?.points[20]?.speed?.adjustedTokens == 2000, "speed statistics round trip")
        let day = Formatters.calendarUTC8.startOfDay(for: now)
        let daily = scan([event(day.addingTimeInterval(-1), 9, model), event(day, 20, model, speed: .fast),
                          event(day.addingTimeInterval(60), 80, model)], [])
        let historyForDay = history(scan([], [reading(day, 0, 0)]))
        let today = QuotaHistory.todaySpeed(local: daily, cycles: historyForDay, now: day.addingTimeInterval(80))
        expect(today?.fastPercent == 20 && today?.adjustedTokens == 120, "today follows local day independently of resets")
    }

    static func checkSpeedLogs() throws {
        let dir = URL(fileURLWithPath: UsageCollectorEngine.codexHome).appendingPathComponent("sessions")
        let file = dir.appendingPathComponent("speeds.jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let base = Int(now.timeIntervalSince1970) - 3600
        func settings(_ tier: String, thread: String = "a", offset: Int = 0) -> String {
            #"{"type":"event_msg","timestamp":\#(base+offset),"payload":{"type":"thread_settings_applied","thread_id":"\#(thread)","thread_settings":{"model":"gpt-6.3-astra","service_tier":"\#(tier)"}}}"# + "\n"
        }
        func usage(_ id: String = "a", tier: String? = nil) -> String {
            let explicit = tier.map { #""service_tier":"\#($0)","# } ?? ""
            return #"{"type":"token_usage_record","timestamp":\#(base+10),"payload":{\#(explicit)"thread_id":"\#(id)","model":"gpt-6.3-astra","usage":{"input_tokens":40,"cached_input_tokens":15,"output_tokens":10,"reasoning_output_tokens":8}}}"# + "\n"
        }
        func speeds(_ scan: ScanResult) -> [CodexSpeed?] {
            scan.sessions.first { $0.parsed.sessionId == "a" }!.parsed.events.map(\.speed)
        }
        let header = #"{"type":"session_meta","payload":{"id":"a"}}"# + "\n"
        let first = header + usage() + settings("default") + usage() + settings("priority") + settings("default",thread:"b")
        try Data(first.utf8).write(to: file)
        expect(speeds(UsageCollectorEngine().scan()) == [nil,.standard], "do not retroactively apply latest setting")
        let more = usage() + usage("b") + usage("c") + usage(tier: "default") + usage() + settings("auto") + usage()
        let writer = try FileHandle(forWritingTo: file)
        try writer.seekToEnd()
        try writer.write(contentsOf: Data(more.utf8))
        try writer.close()
        let resumed = UsageCollectorEngine().scan()
        let expected: [CodexSpeed?] = [nil,.standard,.fast,.standard,nil,.standard,.fast,nil]
        expect(resumed.statistics.resumed == 1 && speeds(resumed) == expected, "speed state survives restart and per-call overrides")
        expect(speeds(UsageCollectorEngine().scan(forceReloadAll: true)) == expected, "full scan matches resumed state")
        let earlier = header + settings("priority", offset: 50) + usage() + settings("fast") + usage()
        try Data(earlier.utf8).write(to: file, options: .atomic)
        expect(speeds(UsageCollectorEngine().scan()) == [nil,.fast], "future settings ignored, fast alias recognized")
        let fallback = header + settings("priority") +
            #"{"type":"event_msg","timestamp":\#(base+20),"payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":54},"last_token_usage":{"input_tokens":54}}}}"# + "\n"
        try Data(fallback.utf8).write(to: file, options: .atomic)
        expect(speeds(UsageCollectorEngine().scan()) == [.fast], "token_count fallback adopts thread settings")
    }
}
