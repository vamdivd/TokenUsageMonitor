import Foundation
import SQLite3

// Standalone test executable for the same Command Line Tools used by the app.
@main enum MonitorTests {
    static let now = Date()
    static let week = TimeInterval(7 * 86400)
    static let hour = TimeInterval(3600)
    static var checked = 0

    static func expect(_ value: Bool, _ reason: String, line: Int = #line) {
        guard value else { fatalError("Line \(line): \(reason)") }
        checked += 1
    }

    static func event(_ date: Date, _ tokens: Int64, _ model: String = "gpt-5", cache: Int64 = 0, speed: CodexSpeed? = .standard) -> UsageEvent {
        UsageEvent(timestamp: date, model: model, uncachedInput: tokens - cache, cacheRead: cache,
                   cacheWrite: 0, output: 0, reasoning: 0, contextSize: tokens, speed: speed)
    }

    static func scan(_ events: [UsageEvent], _ readings: [QuotaReading], remote: Bool = false,
                     provider: String = "codex") -> ScanResult {
        let parsed = ParsedSessionFile(provider: provider, sourceTag: "test", sessionId: "s", filePath: "private",
                                       fileMtime: now, cwd: "", gitBranch: "", firstUserSnippet: "never-export",
                                       defaultModel: "gpt-5", contextWindow: 10000, rateLimit: nil, quotaSamples: [], events: events)
        let session = EnrichedSession(parsed: parsed, effectiveTag: "test", title: "never-export",
                                      project: "p", projectPath: "private", gitBranch: "", isSubagent: false,
                                      deviceId: remote ? "other" : "local", isLocalDevice: !remote)
        return ScanResult(sessions: [session], rateLimit: nil, quotaEstimate: nil, agyRateLimit: nil,
                          agyQuotaEstimate: nil, agyWeeklyQuotaEstimate: nil, agyPartnerRateLimit: nil,
                          agyPartnerQuotaEstimate: nil, agyPartnerWeeklyEstimate: nil, elapsedMs: 0, quotaReadings: readings)
    }

    static func history(_ scan: ScanResult) -> [QuotaCycle] {
        QuotaHistory.cycles(local: scan, merged: scan, now: now)
    }

    static func reading(_ start: Date, _ offset: TimeInterval, _ used: Double, jitter: Double = 0,
                        plan: String = "pro", pool: QuotaPool = .codex, period: QuotaPeriod = .weekly) -> QuotaReading {
        QuotaReading(pool: pool, period: period, plan: plan, timestamp: start.addingTimeInterval(offset),
                     reset: start.addingTimeInterval(period.duration + jitter), percent: used)
    }

    static func checkCycles() throws {
        let b = now.addingTimeInterval(-7200), a = b.addingTimeInterval(-week)
        let points = [reading(a, 10, 0, jitter: 2), reading(a, 600, 20), reading(b, 10, 0), reading(b, 600, 20)]
        let events = [event(a.addingTimeInterval(10), 5), event(a.addingTimeInterval(600), 200),
                      event(b, 70), event(b.addingTimeInterval(500), 160)]
        let rows = history(scan(events, points.reversed()))
        expect(rows.count == 2, "reset jitter grouped and cycles sorted")
        expect(rows[0].recordedTokens == 230 && rows[1].recordedTokens == 205, "half-open interval boundaries")
        expect(rows[1].sampleTokens == 200, "first sample excluded and last included")
        expect(rows[0].estimatedCapacity == 800 && rows[1].estimatedCapacity == 1000, "capacity")
        expect(abs((rows[0].changePercent ?? 0) + 20) < 0.001, "comparable 20 percent drop")
        expect(rows[1].changePercent == nil, "no invented previous cycle")
        let different = Array(events.dropLast()) + [event(b.addingTimeInterval(500), 160, "o3")]
        let c = history(scan(different, points))[0]
        expect(c.changePercent == nil && c.rawChangePercent != nil, "model change blocks conclusion")
        let cached = Array(events.dropLast()) + [event(b.addingTimeInterval(500), 160, cache: 120)]
        expect(history(scan(cached, points))[0].changePercent == nil, "cache mix change")
        let changedPlan = Array(points.prefix(2)) + [reading(b, 10, 0, plan: "Plus"), reading(b, 600, 20, plan: "Plus")]
        expect(history(scan(events, changedPlan))[0].changePercent == nil, "plan change")
        let weak = history(scan(events, [reading(b, 10, 1), reading(b, 600, 4)]))
        expect(weak.first?.estimatedCapacity == nil && weak.first?.recordedTokens == 230, "short span")
        expect(history(scan(events, [reading(b, 10, 0), reading(b, 2000, 30)]))[0].estimatedCapacity == nil, "long gap")
        expect(history(scan(events, [reading(b, 10, 0, pool: .gemini), reading(b, 2000, 0, jitter: 500, pool: .gemini)])).isEmpty, "idle drift")
        expect(history(scan(events, [reading(b, 10, 0)])).first?.recordedTokens == 230, "new Codex cycle below 1%")
        expect(history(scan(events, [reading(b, 10, 20), reading(b, 600, 1)]))[0].estimatedCapacity == nil, "falling percentage")
        let early = b.addingTimeInterval(-week / 2)
        let swapped = history(scan([event(b, 50)], [reading(early, 10, 1), reading(b, 10, 1)]))
        expect(swapped.last?.endedEarly == true && swapped.reduce(0) { $0 + $1.recordedTokens } == 50, "overlapping resets")
        let hourly = history(scan([event(b.addingTimeInterval(300), 100)], [reading(b, 5, 1), reading(b, 600, 25)], remote: true))
        expect(hourly[0].hourlyEstimate && hourly[0].estimatedCapacity == 400, "coarse peer estimate")
        let regressed = history(scan(events, [reading(b, 10, 1), reading(b, 300, 80), reading(b, 600, 20)], remote: true))
        expect(regressed[0].estimatedCapacity == nil, "ignore in-cycle resets")
        let str = String(decoding: try QuotaHistory.export(rows), as: UTF8.self)
        expect(!str.contains("never-export") && !str.contains("private") && str.contains("estimatedCapacity"), "history privacy")
        let pools: [QuotaReading] = [QuotaPool.gemini, .partner].flatMap { pool in
            [QuotaPeriod.weekly, .fiveHours].flatMap { period in
                [reading(b, 10, 0, pool: pool, period: period), reading(b, 600, 25, pool: pool, period: period)]
            }
        }
        let google = history(scan([event(b.addingTimeInterval(100), 123, "gemini-4"),
                                   event(b.addingTimeInterval(310), 456, "claude-opus")], pools, provider: "antigravity"))
        expect(google.count == 4 && google.allSatisfy { $0.recordedTokens == ($0.pool == .gemini ? 123 : 456) }, "four independent Google buckets")
    }

    static func checkAggregation() {
        let day = Formatters.calendarUTC8.startOfDay(for: now)
        let engine = UsageCollectorEngine()
        let events = [event(day.addingTimeInterval(-31 * 86400), 1),
                      event(day.addingTimeInterval(-29 * 86400), 2),
                      event(day.addingTimeInterval(-6 * 86400), 4),
                      event(day.addingTimeInterval(-0.5), 8), event(day, 16)]
        let raw = scan(events, [])
        let one = engine.aggregate(raw, daysWindow: .d1, providerFilter: .all, search: "")
        expect(one.summary.totalTokens == 16 && one.todayHourly[0].total == 16, "UTC+8 midnight")
        expect(one.last7Days.totalTokens == 28 && one.last30Days.totalTokens == 30, "broader summaries still available")
        let all = engine.aggregate(raw, daysWindow: .all, providerFilter: .codex, hourFilter: 23, search: "")
        expect(all.summary.totalTokens == 31 && all.sessions.first?.totalTokens == 8, "hour filter")
        expect(all.hourly[23].total == 8 && all.dailySeries.count == 32, "last hour and missing days")
        let peer = GistSyncService.buildLocalSnapshot(from: raw, deviceId: "peer", deviceName: "peer")
        let merged = engine.mergeWithPeers(localScan: raw, localDeviceId: "local", localDeviceName: "local", peers: [peer])
        expect(merged.sessions.count == 1 && merged.sessions[0].isLocalDevice, "preserve exact local copy")
        let older = GistSyncService.buildLocalSnapshot(from: scan([event(now, 1)], []), deviceId: "a", deviceName: "A")
        let newer = GistSyncService.buildLocalSnapshot(from: scan([event(now.addingTimeInterval(1), 2)], []), deviceId: "b", deviceName: "B")
        for order in [[newer, older], [older, newer]] {
            let combined = engine.mergeWithPeers(localScan: scan([], []), localDeviceId: "local",
                                                 localDeviceName: "local", peers: order)
            expect(combined.sessions.count == 1 && combined.sessions.first?.deviceId == "b", "stable peer tie-break")
        }
    }

    static func checkFiles() throws {
        let dir = URL(fileURLWithPath: UsageCollectorEngine.codexHome).appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("test.jsonl")
        let t = Int(now.timeIntervalSince1970) - 600
        let text = """
        {"type":"turn_context","payload":{"model":"gpt-5"}}
        {"type":"event_msg","timestamp":\(t),"payload":{"type":"token_count","rate_limits":{"plan_type":"plus","primary":{"used_percent":1,"window_minutes":300,"resets_at":\(t+17000)},"secondary":{"used_percent":20,"window_minutes":10080,"resets_at":\(t+600000)}}}}
        {"type":"event_msg","timestamp":\(t+100),"payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":300},"last_token_usage":{"input_tokens":250,"cached_input_tokens":100,"output_tokens":50}},"rate_limits":{"plan_type":"plus","primary":{"used_percent":25,"window_minutes":300,"resets_at":\(t+17001)},"secondary":{"used_percent":40,"window_minutes":10080,"resets_at":\(t+600000)}}}}
        {"type":"event_msg","timestamp":\(t+120),"payload":{"type":"token_count","rate_limits":{"limit_id":"other","primary":{"used_percent":90,"window_minutes":300,"resets_at":\(t+17000)}}}}
        """
        try text.write(to: f, atomically: true, encoding: .utf8)
        let engine = UsageCollectorEngine()
        let raw = engine.scan()
        expect(raw.sessions.count == 1 && raw.sessions[0].parsed.events.count == 1, "custom CODEX_HOME")
        expect(raw.sessions[0].parsed.quotaSamples.count == 4, "both window samples, no unrelated pools")
        expect(raw.rateLimit?.window(.weekly)?.usedPercent == 40 && raw.rateLimit?.window(.fiveHours)?.usedPercent == 25, "independent windows")
        expect(raw.quotaEstimate?.localExactTokens == 300, "secondary not added to primary")
        let primary = raw.rateLimit!.primary!
        let selected = QuotaHistory.current(in: history(raw), pool: .codex, window: primary)
        expect(selected?.period == .fiveHours && selected?.recordedTokens == 300, "menu links to exact active window")
        expect(QuotaHistory.current(in: history(raw), pool: .gemini, window: primary) == nil &&
               QuotaHistory.current(in: history(raw), pool: .codex, window: primary, now: primary.resetsAt!) == nil,
               "menu excludes other pools and expired cycles")
        let rows = history(raw)
        expect(rows.count == 2 && rows.allSatisfy { $0.recordedTokens == 300 }, "dual history without double counting")
        expect(history(UsageCollectorEngine().scan()).map(\.recordedTokens) == [300, 300], "disk cache round-trip")
        let summary = engine.aggregate(raw, daysWindow: .d30, providerFilter: .all, search: "")
        let groups = QuotaGroup.available(summary, cycles: rows, now: now)
        expect(groups.count == 1 && groups.first?.windows.map(\.id) == [300, 10080], "sort windows without duplicates")
        let weeklyPoll = #"{"type":"event_msg","timestamp":\#(t+140),"payload":{"type":"token_count","rate_limits":{"plan_type":"plus","secondary":{"used_percent":42,"window_minutes":10080,"resets_at":\#(t+600000)}}}}"#
        try (text + "\n" + weeklyPoll).write(to: f, atomically: true, encoding: .utf8)
        let update = engine.scan()
        let latest = engine.aggregate(update, daysWindow: .d30, providerFilter: .all, search: "")
        let shown = QuotaGroup.available(latest, cycles: history(update), now: now)
        expect(shown[0].windows.map(\.value.usedPercent) == [25, 42], "weekly-only poll keeps valid five-hour reading")
        expect(shown[0].windows.first?.estimate == nil && update.rateLimit?.secondary == nil,
               "do not transfer weekly estimates or rewrite the underlying observations")
        let analysis = QuotaTrace.analyze(local: update, merged: update, overview: latest, now: now)
        let statuses = QuotaStatus.prioritized(groups: shown, traces: analysis.traces, now: now)
        expect(analysis.traces.count == 2 && statuses.first?.points.count == 3 &&
               statuses.last?.points.count == 2, "both period curves keep only real readings")
        expect(statuses.last?.reading.observedAt == Date(timeIntervalSince1970: Double(t + 100)) &&
               statuses.first?.reading.observedAt == Date(timeIntervalSince1970: Double(t + 140)),
               "new weekly poll cannot refresh missing short window")
        let exported = try QuotaHistory.export(analysis.cycles)
        expect(exported == (try? QuotaHistory.export(history(update))), "curve data stays out of history export")
        let expired = QuotaGroup.available(latest, cycles: history(update), now: now.addingTimeInterval(18000))
        expect(expired[0].windows.map(\.id) == [10080], "expired historical observations excluded")
        let changed = history(scan([], [reading(now.addingTimeInterval(-1000), 100, 45, plan: "business", period: .fiveHours)]))
        expect(QuotaGroup.available(latest, cycles: changed, now: now)[0].windows.map(\.id) == [10080],
               "do not restore a different plan's quota")
    }

    static func checkIncrementalScan() throws {
        let dir = URL(fileURLWithPath: UsageCollectorEngine.codexHome).appendingPathComponent("sessions")
        let file = dir.appendingPathComponent("live.jsonl")
        let t = Int(now.timeIntervalSince1970) - 60
        let header = """
        {"type":"session_meta","payload":{"id":"active","cwd":"/test","git":{"branch":"dev"}}}
        {"type":"turn_context","payload":{"model":"gpt-5"}}
        {"type":"event_msg","payload":{"type":"user_message","message":"Start"}}
        """ + "\n"
        func count(_ total: Int) -> String {
            #"{"type":"event_msg","timestamp":\#(t),"payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total)},"last_token_usage":{"input_tokens":90,"output_tokens":10}},"rate_limits":{"primary":{"used_percent":3,"window_minutes":300,"resets_at":\#(t+12000)}}}}"# + "\n"
        }
        func record(_ n: Int) -> String {
            #"{"type":"token_usage_record","timestamp":\#(t),"payload":{"usage":{"input_tokens":\#(n)}}}"# + "\r\n"
        }
        func append(_ text: String) throws {
            let writer = try FileHandle(forWritingTo: file)
            defer { try? writer.close() }
            try writer.seekToEnd()
            try writer.write(contentsOf: Data(text.utf8))
        }
        func current(_ raw: ScanResult) -> ParsedSessionFile {
            guard let match = raw.sessions.first(where: { $0.parsed.filePath.hasSuffix("/live.jsonl") }) else {
                fatalError("Missing session among \(raw.sessions.map { $0.parsed.filePath })")
            }
            return match.parsed
        }
        try (header + count(100)).write(to: file, atomically: true, encoding: .utf8)
        let first = UsageCollectorEngine().scan()
        expect(first.statistics.cached == 1 && first.statistics.parsed == 1 && !first.statistics.diskWriteFailed,
               "one new session with a cached neighbor")
        try append(count(100) + count(200))
        let engine = UsageCollectorEngine()
        let second = engine.scan()
        expect(second.statistics.resumed == 1 && current(second).events.count == 2, "resume after restart, skip repeated total")
        expect(current(second).quotaSamples.count == 3 && current(second).events.last?.model == "gpt-5",
               "preserve model and old quota samples")
        try append(#"{"type":"turn_context","payload":{"model":"o3"}}"# + "\n" + record(45))
        let third = engine.scan()
        expect(third.statistics.resumed == 1 && current(third).events.map(\.totalTokens) == [45],
               "explicit usage supersedes fallback across appends")
        try append(record(50) + count(300))
        let fourth = engine.scan()
        let parsed = current(fourth)
        expect(fourth.statistics.resumed == 1 && parsed.events.map(\.totalTokens) == [45, 50] &&
               parsed.quotaSamples.count == 4 && parsed.events.last?.model == "o3", "continued explicit usage and quotas")
        expect(parsed.sessionId == "active" && parsed.cwd == "/test" && parsed.gitBranch == "dev" &&
               parsed.firstUserSnippet == "Start", "metadata survives restarts")
        let full = engine.scan(forceReloadAll: true)
        let json = JSONEncoder()
        json.outputFormatting = [.sortedKeys]
        let same = try json.encode(parsed) == json.encode(current(full))
        expect(full.statistics.parsed == 2 && same, "incremental result matches full parse")
        let pending = record(78)
        try append(String(pending.prefix(30)))
        expect(current(engine.scan()).events.count == 2, "unflushed partial row")
        try append(String(pending.dropFirst(30)))
        let complete = engine.scan()
        expect(complete.statistics.parsed == 1 && current(complete).events.map(\.totalTokens) == [45, 50, 78],
               "split line completed without counting twice")
        let writer = try FileHandle(forWritingTo: file)
        try writer.truncate(atOffset: 0)
        try writer.write(contentsOf: Data((header + String(repeating: record(1), count: 30)).utf8))
        try writer.close()
        let rewritten = engine.scan()
        expect(rewritten.statistics.parsed == 1 && current(rewritten).events.count == 30, "larger same-inode rewrite")
        try Data(record(12).utf8).write(to: file)
        let short = engine.scan()
        expect(short.statistics.parsed == 1 && current(short).events.map(\.totalTokens) == [12], "truncated log")
        try Data(record(13).utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: current(short).fileMtime], ofItemAtPath: file.path)
        expect(current(engine.scan()).events.map(\.totalTokens) == [13], "replacement with matching mtime and size")
        try FileManager.default.removeItem(at: file)
        expect(engine.scan().sessions.count == 1 && SessionCache()?.load()[parsed.filePath] == nil, "cache row deleted")
    }

    static func checkRecordedUsage() throws {
        let root = URL(fileURLWithPath: UsageCollectorEngine.codexHome).appendingPathComponent("sessions")
        let file = root.appendingPathComponent("test.jsonl")
        let t = Int(now.timeIntervalSince1970) - 300
        func poll(_ percent: Int, _ offset: Int) -> String {
            #"{"type":"event_msg","timestamp":\#(t + offset),"payload":{"type":"token_count","rate_limits":{"plan_type":"pro","primary":{"used_percent":\#(percent),"window_minutes":300,"resets_at":\#(t+11000)}}}}"# + "\n"
        }
        func call(_ amount: Int, _ offset: Int) -> String {
            #"{"type":"token_usage_record","timestamp":\#(t + offset),"payload":{"model":"gpt-5","usage":{"input_tokens":\#(amount)}}}"# + "\n"
        }
        let source = call(70, -1) + poll(5, 0) + call(250, 1) + poll(30, 2) + call(40, 3)
        try Data(source.utf8).write(to: file, options: .atomic)
        let engine = UsageCollectorEngine()
        let raw = engine.scan()
        let row = history(raw).first
        expect(raw.quotaEstimate?.localExactTokens == 360 && row?.localTokens == 360,
               "include calls that did not report rate limits")
        expect(raw.quotaEstimate?.tokensPerPercent == 10 && row?.estimatedCapacity == 1000,
               "only the 250 measured tokens inform the 25 percentage points")
        try Data((source + call(60, 4)).utf8).write(to: file, options: .atomic)
        let peer = GistSyncService.buildLocalSnapshot(from: engine.scan(), deviceId: "other", deviceName: "Mac")
        let combined = engine.mergeWithPeers(localScan: raw, localDeviceId: "local", localDeviceName: "A", peers: [peer])
        let combinedRow = QuotaHistory.cycles(local: raw, merged: combined, now: now).first
        expect(combined.quotaEstimate?.localExactTokens == 0 && combined.quotaEstimate?.syncedPeersExactTokens == 420 &&
               combinedRow?.recordedTokens == 420, "richer peer must replace partial local count in both views")
        expect(combined.quotaEstimate?.tokensPerPercent == nil, "hourly overlap excluded from local calibration")
        for (folder, count) in [("antigravity", 2), ("antigravity-cli", 1)] {
            let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
                ".gemini/\(folder)/brain/test/.system_generated/logs/transcript.jsonl")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let lines = (1...count).map { #"{"step_index":\#($0),"input_tokens":5}"# }.joined(separator: "\n")
            try Data(lines.utf8).write(to: url)
        }
        let next = engine.scan()
        expect(next.sessions.count == 2 && next.sessions.first { $0.parsed.provider == "antigravity" }?.parsed.events.count == 2,
               "match desktop and CLI by session id within provider")
    }

    static func checkCacheRecovery() throws {
        let fm = FileManager.default
        let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = dir.appendingPathComponent("TokenUsageMonitor/parse-cache-v9.sqlite")
        guard url.path.contains("TokenUsageTests.") else { fatalError("unexpected test cache path") }
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            fatalError("missing test database")
        }
        defer { sqlite3_close(db) }
        func run(_ sql: String) {
            precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        run("UPDATE sessions SET record = X'00' WHERE path LIKE '%/test.jsonl'")
        // If a normal scan rewrites either healthy row, the transaction fails.
        run("""
            CREATE TRIGGER protect_healthy_rows BEFORE INSERT ON sessions
            WHEN NEW.path LIKE '%/transcript.jsonl'
            BEGIN SELECT RAISE(ABORT, 'test failure'); END
            """)
        let engine = UsageCollectorEngine()
        let repaired = engine.scan()
        expect(repaired.statistics.cached == 2 && repaired.statistics.parsed == 1 &&
               !repaired.statistics.diskWriteFailed && SessionCache()?.load().count == 3,
               "a corrupt row is repaired without rewriting neighbors")
        let interrupted = engine.scan(forceReloadAll: true)
        expect(interrupted.statistics.diskWriteFailed && interrupted.sessions.count == 2 &&
               SessionCache()?.load().count == 3, "failed full replacement rolls back and preserves live results")
        run("DROP TRIGGER protect_healthy_rows")
        let recovered = engine.scan()
        expect(!recovered.statistics.diskWriteFailed && recovered.statistics.cached == 3 &&
               UsageCollectorEngine().scan().statistics.cached == 3, "retry after storage becomes writable")
    }

    static func checkSync() async throws {
        let peer = GistSyncService.buildLocalSnapshot(from: scan([], []), deviceId: "peer", deviceName: "other")
        let local = GistSyncService.buildLocalSnapshot(from: scan([], []), deviceId: "local", deviceName: "local")
        GistSyncService.saveCachedPeers([peer], excludingDeviceId: "local")
        let timestamp = Date().timeIntervalSince1970 - 30
        let synced = SyncedRateLimit(observedAtEpoch: timestamp, planType: "Ultra", usedPercent: 3,
                                     windowMinutes: 300, resetsAtEpoch: timestamp + 15000,
                                     secondaryUsedPercent: 10, secondaryWindowMinutes: 10080,
                                     secondaryResetsAtEpoch: timestamp + 500000)
        var distinct = synced
        distinct.secondaryObservedAtEpoch = timestamp - 3600
        var independent = peer
        independent.agyRateLimit = distinct
        let captures = GistSyncService.peerReadings(for: [independent])
        expect(captures.first { $0.period == .weekly }?.timestamp == Date(timeIntervalSince1970: timestamp - 3600),
               "preserve peer bucket observation dates")
        expect(captures.first { $0.period == .fiveHours }?.timestamp == Date(timeIntervalSince1970: timestamp),
               "legacy snapshot falls back to common observation date")
        var reporting = peer
        reporting.agyRateLimit = synced
        GistSyncService.saveCachedPeers([reporting], excludingDeviceId: "local")
        GistSyncService.saveCachedPeers([reporting], excludingDeviceId: "local")
        expect(GistSyncService.peerReadings(for: [peer]).count == 2, "historical dual windows persisted once")
        expect(GistSyncService.peerReadings(for: []).isEmpty, "disconnected peer history excluded")
        let short = scan([event(now, 11, "gemini-4")], [], provider: "antigravity")
        let long = scan([event(now, 11, "gemini-4"), event(now, 19, "gemini-4")], [], provider: "antigravity")
        var fuller = GistSyncService.buildLocalSnapshot(from: long, deviceId: "peer", deviceName: "Mac")
        fuller.agyRateLimit = synced
        let joined = UsageCollectorEngine().mergeWithPeers(localScan: short, localDeviceId: "local",
                                                          localDeviceName: "A", peers: [fuller])
        expect(joined.agyQuotaEstimate?.localExactTokens == 0 && joined.agyQuotaEstimate?.syncedPeersExactTokens == 30,
               "Gemini window excludes superseded local copy")
        expect(joined.agyWeeklyQuotaEstimate?.syncedPeersExactTokens == 30, "independent weekly peer count")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        func sync() async throws {
            _ = try await GistSyncService.syncWithGist(token: "test", gistId: "abc",
                                                                       localSnapshot: local, session: session)
        }
        do { try await sync(); fatalError("public Gist accepted") } catch GistSyncError.notPrivate {}
        expect(StubProtocol.patches == 0, "no upload to public Gist")
        StubProtocol.privateTarget = true
        do { try await sync(); fatalError("partial peer accepted") } catch GistSyncError.incompletePeer {}
        expect(StubProtocol.patches == 1, "private Gist reached")
        expect(GistSyncService.loadCachedPeers(excludingDeviceId: "local").count == 1, "failed sync keeps previous cache")
        StubProtocol.peer = String(decoding: try JSONEncoder().encode(peer), as: UTF8.self)
        try await sync()
        expect(GistSyncService.loadCachedPeers(excludingDeviceId: "local").first?.deviceId == "peer", "valid peer decoded")
        func previous(_ age: Double, rate: SyncedRateLimit? = nil) throws -> String {
            let snap = DeviceSyncSnapshot(schemaVersion: local.schemaVersion, deviceId: local.deviceId,
                    deviceName: local.deviceName, platform: local.platform, exportedAtEpoch: local.exportedAtEpoch - age,
                    rateLimit: rate, sessions: local.sessions)
            return String(decoding: try JSONEncoder().encode(snap), as: UTF8.self)
        }
        StubProtocol.local = try previous(60)
        let refreshed = try await GistSyncService.syncWithGist(token: "test", gistId: "abc",
                                                                              localSnapshot: local, session: session)
        expect(StubProtocol.patches == 2 && refreshed.peers.first?.deviceId == "peer", "unchanged uses GET only")
        StubProtocol.local = try previous(3600)
        try await sync()
        expect(StubProtocol.patches == 3, "hourly heartbeat")
        StubProtocol.local = try previous(60, rate: synced)
        try await sync()
        expect(StubProtocol.patches == 4, "changed quota sent immediately")
    }

    static func checkPartnerSync() async throws {
        let suite = "TokenUsageTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let ledger = "abc"
        func localChoice() -> PartnerQuotaChange? {
            PartnerQuotaPreference.change(for: ledger, defaults: defaults)
        }
        expect(localChoice() == nil, "default on is not a user edit")
        defaults.set(true, forKey: PartnerQuotaPreference.key)
        expect(localChoice() == nil, "an older Mac with monitoring enabled cannot reset the ledger")
        defaults.set(false, forKey: PartnerQuotaPreference.key)
        let legacyOff = PartnerQuotaChange(enabled: false, changedAtMillis: 0)
        expect(localChoice() == legacyOff, "migrate the existing opt-out without inventing an edit time")
        let on = PartnerQuotaChange.edit(true, after: legacyOff, now: now)
        let off = PartnerQuotaChange.edit(false, after: on, now: now.addingTimeInterval(-5))
        expect(off.changedAtMillis > on.changedAtMillis, "consecutive local edits advance even when the clock goes back")
        let tie = PartnerQuotaChange(enabled: true, changedAtMillis: off.changedAtMillis)
        expect(PartnerQuotaChange.latest(tie, off) == off && PartnerQuotaChange.latest(off, tie) == off,
               "equal-time conflict resolves consistently")
        PartnerQuotaPreference.save(off, for: ledger, defaults: defaults)
        expect(localChoice() == off && PartnerQuotaPreference.hasChecked(ledger, defaults: defaults),
               "persist the original edit time across restarts and offline retries")
        expect(PartnerQuotaPreference.change(for: "def", defaults: defaults) == nil,
               "a different ledger must not inherit this edit")

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubProtocol.ledger = nil }
        let key = GistSyncService.partnerPreferenceFilename
        let localKey = GistSyncService.gistFilename(for: "local")
        let peerKey = GistSyncService.gistFilename(for: "peer")
        func file<T: Encodable>(_ value: T) throws -> [String: String] {
            ["content": String(decoding: try JSONEncoder().encode(value), as: UTF8.self)]
        }
        let reading = SyncedRateLimit(observedAtEpoch: now.timeIntervalSince1970, planType: "Ultra",
                                      usedPercent: 82, windowMinutes: 300, resetsAtEpoch: now.timeIntervalSince1970 + 900)
        let raw = scan([event(now, 123, "claude-opus")], [], provider: "antigravity")
        var local = GistSyncService.buildLocalSnapshot(from: raw, deviceId: "local", deviceName: "Mac")
        local.agyRateLimit = reading
        var peer = GistSyncService.buildLocalSnapshot(from: raw, deviceId: "peer", deviceName: "Second Mac")
        peer.agyRateLimit = reading
        peer.agyPartnerRateLimit = reading
        let dir = DeviceDirectoryConfig(aliases: ["peer": "Other"])
        let legacyKey = "01-release-manifest.json"
        let legacyRelease = ["content": #"{"schemaVersion":1,"version":"1.15.0","build":22}"#]
        StubProtocol.ledger = [localKey: try file(local), peerKey: try file(peer),
            GistSyncService.deviceDirectoryFilename: try file(dir), legacyKey: legacyRelease]
        func sync(_ choice: PartnerQuotaChange?) async throws -> PartnerQuotaChange? {
            StubProtocol.edits = []
            let result = try await GistSyncService.syncWithGist(token: "test", gistId: ledger,
                localSnapshot: local, partnerChange: choice, session: session)
            expect(result.directory == dir && !StubProtocol.edits.contains(legacyKey) &&
                   StubProtocol.ledger?[legacyKey]?["content"] as? String == legacyRelease["content"],
                   "preserve aliases and leave older clients' update file untouched")
            if result.partnerChange?.enabled == false {
                expect(result.peers.first?.agyPartnerRateLimit == nil && result.peers.first?.agyRateLimit == reading,
                       "filter partner readings from older peers before caching")
            }
            return result.partnerChange
        }
        let initial = try await sync(nil)
        expect(initial == nil && StubProtocol.edits.isEmpty, "no preference file for untouched defaults")
        let seeded = try await sync(legacyOff)
        expect(seeded == legacyOff && StubProtocol.edits == [key], "upload only the switch when usage is unchanged")
        local.agyPartnerRateLimit = reading
        let inherited = try await sync(nil)
        expect(inherited == legacyOff && StubProtocol.edits.isEmpty, "newly upgraded default-on Mac pulls off before upload")
        PartnerQuotaPreference.save(inherited, for: ledger, defaults: defaults)
        expect(!defaults.bool(forKey: PartnerQuotaPreference.key) && localChoice() == legacyOff, "received off persists")
        StubProtocol.ledger?[localKey] = try file(local)
        _ = try await sync(nil)
        let uploaded = try JSONDecoder().decode(DeviceSyncSnapshot.self,
            from: Data((StubProtocol.ledger![localKey]!["content"] as! String).utf8))
        expect(StubProtocol.edits == [localKey] && uploaded.agyPartnerRateLimit == nil &&
               uploaded.agyRateLimit == reading && uploaded.sessions == local.sessions,
               "remove previously shared partner readings without removing Token totals or Gemini")
        let reenabled = try await sync(on)
        expect(reenabled == on && StubProtocol.edits == [key, localKey], "reenable and update snapshot in one PATCH")
        let replay = try await sync(legacyOff)
        expect(replay == on && StubProtocol.edits.isEmpty, "an older opt-out cannot undo a later user edit")
        let offline = try await sync(off)
        expect(offline == off && StubProtocol.edits == [key, localKey], "newer offline change wins")
        let old = try await sync(on)
        expect(old == off && StubProtocol.edits.isEmpty, "stale enabled setting cannot overwrite a newer off")
        for invalid in [["content": "{"] as [String: Any], ["content": "{}", "truncated": true],
                        try file(PartnerQuotaChange(schemaVersion: 2, enabled: true, changedAtMillis: 100))] {
            StubProtocol.ledger?[key] = invalid
            do { _ = try await sync(on); fatalError("invalid preference accepted") }
            catch GistSyncError.invalidPartnerPreference {
                expect(StubProtocol.edits.isEmpty, "never overwrite unavailable or unknown preference data")
            }
        }
    }

    static func main() async throws {
        guard NSHomeDirectory().contains("TokenUsageTests."),
              UsageCollectorEngine.codexHome == NSHomeDirectory() + "/custom-codex" else { fatalError("Run scripts/test.sh") }
        try checkCycles()
        checkQuotaBoard()
        try checkCodexQuota()
        try checkProgress()
        try checkSpeeds()
        checkAggregation()
        try checkFiles()
        try checkIncrementalScan()
        try checkRecordedUsage()
        try checkCacheRecovery()
        try checkSpeedLogs()
        try await checkSync()
        try await checkPartnerSync()
        try checkPartnerToggle()
        try await checkUpdates()
        try checkSwap()
        print("Swift: \(checked) checks passed")
    }
}

private final class StubProtocol: URLProtocol {
    static var privateTarget = false
    static var patches = 0
    static var peer: String?
    static var local: String?
    static var ledger: [String: [String: Any]]?
    static var edits: Set<String> = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var result: [String: Any] = ["public": !Self.privateTarget, "files": [:]]
        if var files = Self.ledger {
            if request.httpMethod == "PATCH" {
                let stream = request.httpBodyStream ?? InputStream(data: request.httpBody!)
                stream.open()
                defer { stream.close() }
                let body = try! JSONSerialization.jsonObject(with: stream) as! [String: Any]
                let changed = body["files"] as! [String: [String: Any]]
                Self.edits = Set(changed.keys)
                files.merge(changed) { _, new in new }
                Self.ledger = files
            }
            result["files"] = files
        } else if request.httpMethod == "PATCH" {
            Self.patches += 1
            let meta: [String: Any] = ["content": Self.peer ?? "{", "truncated": Self.peer == nil]
            result["files"] = ["token-usage-device-peer.json": meta]
        } else if let local = Self.local {
            result["files"] = ["token-usage-device-local.json": ["content": local],
                               "token-usage-device-peer.json": ["content": Self.peer ?? "{}"]]
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: result))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
