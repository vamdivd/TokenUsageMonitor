import Foundation

extension MonitorTests {
    static func checkProgress() throws {
        let base = now.addingTimeInterval(-1500)
        func series(_ amounts: [Int64], period: QuotaPeriod = .weekly, model: String = "gpt-5",
                    first: Double = 0, currentCache: Int64 = 0, previousCache: Int64 = 0,
                    plan: String = "pro", stop: Int = 16, peerTokens: Int64 = 0, copy: Bool = false) -> [QuotaCycle] {
            var readings: [QuotaReading] = [], events: [UsageEvent] = []
            for (age, amount) in amounts.enumerated() {
                let start = base.addingTimeInterval(-period.duration * Double(age))
                let name = age == 0 ? plan : "pro"
                readings.append(reading(start, 0, age == 0 ? first : 0, plan: name, period: period))
                for n in 1...stop {
                    let time = Double(n * 60)
                    events.append(event(start.addingTimeInterval(time), amount, age == 0 ? model : "gpt-5",
                                        cache: age == 0 ? currentCache : previousCache))
                    readings.append(reading(start, time, Double(n), plan: name, period: period))
                }
                readings.append(reading(start, Double(stop * 60 + 30), Double(stop), plan: name, period: period))
            }
            let local = scan(events, readings)
            if peerTokens == 0 { return history(local) }
            // Only its hour bucket should appear in the conservative check.
            let parsed = ParsedSessionFile(provider: "codex", sourceTag: "test", sessionId: copy ? "s" : "other", filePath: "", fileMtime: now,
                cwd: "", gitBranch: "", firstUserSnippet: "", defaultModel: "gpt-5", contextWindow: 0,
                rateLimit: nil, quotaSamples: [], events: [event(base.addingTimeInterval(1800), peerTokens)])
            let device = EnrichedSession(parsed: parsed, effectiveTag: "", title: "", project: "", projectPath: "",
                gitBranch: "", isSubagent: false, deviceId: "peer", isLocalDevice: false)
            let joined = ScanResult(sessions: copy ? [device] : local.sessions + [device], rateLimit: nil, quotaEstimate: nil,
                agyRateLimit: nil, agyQuotaEstimate: nil, agyWeeklyQuotaEstimate: nil, agyPartnerRateLimit: nil,
                agyPartnerQuotaEstimate: nil, agyPartnerWeeklyEstimate: nil, elapsedMs: 0, quotaReadings: readings)
            return QuotaHistory.cycles(local: local, merged: joined, now: now)
        }
        func compare(_ history: [QuotaCycle]) -> ProgressComparison {
            ProgressComparison(cycle: history[0], history: history)
        }
        func alerts(_ rows: [QuotaCycle], _ percent: Int = 25) -> [ProgressSignal] {
            ProgressSignal.active(in: rows, threshold: percent, now: now)
        }
        let rows = series([70, 100, 120, 5000, 9000])
        let report = compare(rows)
        expect(report.matches.count == 16 && report.latest?.references.count == 3, "three most recent, no older reference")
        expect(report.latest?.baseline() == 1920 && report.latest?.current.total == 1120, "median resists outlier")
        expect(compare(series([70,100,120])).latest?.baseline() == 1760, "even median")
        expect(report.matches.first?.current.total == 70 && report.matches[4].current.calls == 5, "inclusive timestamp at checkpoint")
        expect(alerts(rows).count == 1 && alerts(rows)[0].earlier.id == 11, "two confirmed points five percent apart")
        expect(alerts(rows, 50).isEmpty, "adjustable threshold")
        expect(alerts(series([75,100])).count == 1 && alerts(series([76,100])).isEmpty, "inclusive threshold")
        expect(alerts(series([70,100], stop: 9)).isEmpty, "too early")
        expect(alerts(series([70,100], model: "other")).isEmpty, "model changed")
        expect(alerts(series([70,100], model: "codex-unknown")).isEmpty, "unknown model")
        expect(alerts(series([70,100], plan: "plus")).isEmpty, "different plan")
        expect(compare(series([70,100], first: 13)).matches.isEmpty, "late first read")
        expect(alerts(series([70,100],currentCache: 63,previousCache: 93)).isEmpty, "cache alone cannot trigger alert")
        expect(alerts(series([70,100],peerTokens: 600)).isEmpty, "boundary hour could explain local decline")
        let combined = compare(series([70,100],peerTokens: 8))
        expect(combined.latest?.current.peerCeiling == 8 && combined.latest?.current.peerFloor == 0, "hourly peer bounds")
        expect(combined.latest?.current.total == 1120, "remote data does not enter local numerator")
        let duplicate = series([50, 100], peerTokens: 8, copy: true)
        expect(compare(duplicate).latest?.current.total == 800, "remote copy never replaces local progress")
        expect(alerts(duplicate).isEmpty, "do not alert when a shared copy can overlap a local session")
        let weekly = series([50,100])
        let hourly = series([60,100], period: .fiveHours)
        expect(alerts(hourly + weekly).count == 2, "weekly and five-hour signals independent")
        expect(alerts([hourly[0]] + weekly).count == 1, "never mix windows")
        let signal = alerts(weekly)[0]
        let tag = signal.cycle.reset.timeIntervalSince1970
        expect(signal.shouldNotify(lastReset: nil, now: now), "first live alert")
        expect(!signal.shouldNotify(lastReset: tag, now: now), "deduplicate after restart")
        expect(!signal.shouldNotify(lastReset: tag - 59, now: now), "reset jitter")
        expect(signal.shouldNotify(lastReset: tag - week, now: now), "new cycle can alert")
        let stale = signal.cycle.progress!.lastTime.addingTimeInterval(1801)
        expect(!signal.shouldNotify(lastReset: nil, now: stale), "stale observation")
        expect(ProgressSignal.active(in: rows, threshold: 25, now: stale).isEmpty, "stale progress hides banner")
        expect(ProgressSignal.active(in: rows, threshold: 25, now: now.addingTimeInterval(week)).isEmpty, "no historical notification")

        let readings = [(0, 0.0), (30, 3.0), (40, 5.0), (50, 4.0), (60, 5.0), (70, 8.2), (80, 10.9), (90, 12.0)]
        let ev = [event(base, 10), event(base.addingTimeInterval(30), 20), event(base.addingTimeInterval(55), 17)]
        let progress = QuotaProgress.build(readings: readings.map { (base.addingTimeInterval(Double($0.0)), $0.1) },
                                         usage: ev[...], start: base, shared: [])
        expect(progress?.points[3]?.total == 30 && progress?.points[5]?.total == 47, "reset inclusive and recovered crossing")
        expect(progress?.points[2] == nil && progress?.points[6] == nil && progress?.points[10] == nil, "no interpolation")
        expect(progress?.points[8]?.percent == 8.2, "fractional reading preserved")
        expect(progress?.points[12]?.confirmed == false, "no alert for unconfirmed last sample")
        let drop = QuotaProgress.build(readings: [(base,0),(now.addingTimeInterval(-10),18),(now,1)],
                                       usage: ev[...], start: base, shared: [])
        expect(drop?.eligible == false, "in-cycle major reversal")
        let text = String(decoding: try QuotaHistory.export(weekly), as: UTF8.self)
        expect(text.contains("progress") && !text.contains("never-export") && !text.contains("private"), "export only aggregate checkpoints")
    }
}
