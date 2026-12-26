import Foundation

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

    static func event(_ date: Date, _ tokens: Int64, _ model: String = "gpt-5", cache: Int64 = 0) -> UsageEvent {
        UsageEvent(timestamp: date, model: model, uncachedInput: tokens - cache, cacheRead: cache,
                   cacheWrite: 0, output: 0, reasoning: 0, contextSize: tokens)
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
    }

    static func checkFiles() throws {
        let dir = URL(fileURLWithPath: UsageCollectorEngine.codexHome).appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("test.jsonl")
        let t = Int(now.timeIntervalSince1970) - 600
        let text = """
        {"type":"turn_context","payload":{"model":"gpt-5"}}
        {"type":"event_msg","timestamp":\(t),"payload":{"type":"token_count","rate_limits":{"plan_type":"pro","primary":{"used_percent":1,"window_minutes":300,"resets_at":\(t+17000)},"secondary":{"used_percent":20,"window_minutes":10080,"resets_at":\(t+600000)}}}}
        {"type":"event_msg","timestamp":\(t+100),"payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":300},"last_token_usage":{"input_tokens":250,"cached_input_tokens":100,"output_tokens":50}},"rate_limits":{"plan_type":"pro","primary":{"used_percent":25,"window_minutes":300,"resets_at":\(t+17001)},"secondary":{"used_percent":40,"window_minutes":10080,"resets_at":\(t+600000)}}}}
        {"type":"event_msg","timestamp":\(t+120),"payload":{"type":"token_count","rate_limits":{"limit_id":"other","primary":{"used_percent":90,"window_minutes":300,"resets_at":\(t+17000)}}}}
        """
        try text.write(to: f, atomically: true, encoding: .utf8)
        let engine = UsageCollectorEngine()
        let raw = engine.scan()
        expect(raw.sessions.count == 1 && raw.sessions[0].parsed.events.count == 1, "custom CODEX_HOME")
        expect(raw.sessions[0].parsed.quotaSamples.count == 4, "both window samples, no unrelated pools")
        expect(raw.rateLimit?.window(.weekly)?.usedPercent == 40 && raw.rateLimit?.window(.fiveHours)?.usedPercent == 25, "independent windows")
        expect(raw.quotaEstimate?.localExactTokens == 300, "secondary not added to primary")
        let rows = history(raw)
        expect(rows.count == 2 && rows.allSatisfy { $0.recordedTokens == 300 }, "dual history without double counting")
        expect(history(UsageCollectorEngine().scan()).map(\.recordedTokens) == [300, 300], "disk cache round-trip")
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
        var reporting = peer
        reporting.agyRateLimit = synced
        GistSyncService.saveCachedPeers([reporting], excludingDeviceId: "local")
        GistSyncService.saveCachedPeers([reporting], excludingDeviceId: "local")
        expect(GistSyncService.peerReadings(for: [peer]).count == 2, "historical dual windows persisted once")
        expect(GistSyncService.peerReadings(for: []).isEmpty, "disconnected peer history excluded")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        func sync() async throws {
            _ = try await GistSyncService.syncWithGistAndReadManifest(token: "test", gistId: "abc",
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
    }

    static func main() async throws {
        guard NSHomeDirectory().contains("TokenUsageTests."),
              UsageCollectorEngine.codexHome == NSHomeDirectory() + "/custom-codex" else { fatalError("Run scripts/test.sh") }
        try checkCycles()
        checkAggregation()
        try checkFiles()
        try await checkSync()
        print("Swift: \(checked) checks passed")
    }
}

private final class StubProtocol: URLProtocol {
    static var privateTarget = false
    static var patches = 0
    static var peer: String?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var result: [String: Any] = ["public": !Self.privateTarget]
        if request.httpMethod == "PATCH" {
            Self.patches += 1
            let meta: [String: Any] = ["content": Self.peer ?? "{", "truncated": Self.peer == nil]
            result["files"] = ["token-usage-device-peer.json": meta]
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: result))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
