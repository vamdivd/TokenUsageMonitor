import CryptoKit
import Darwin
import Foundation
import SQLite3

// MARK: - Pricing Resolver

struct ModelRate {
    var input: Double
    var cachedInput: Double
    var cacheWrite: Double
    var output: Double
}

final class PricingResolver {
    private var defaultRate = ModelRate(input: 2.50, cachedInput: 0.25, cacheWrite: 3.125, output: 10.00)
    private var models: [String: ModelRate] = [:]
    private var resolved: [String: ModelRate] = [:]
    private var loadedSignature: String = ""
    private let lock = NSLock()

    init() {
        _ = reloadIfNeeded()
    }

    @discardableResult
    func reloadIfNeeded() -> Bool {
        let userPluginPath = NSString(string: "~/.gemini/config/plugins/token-usage-monitor/pricing.json").expandingTildeInPath
        var st = Darwin.stat()
        let hasUserFile = stat(userPluginPath, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
        let sig: String
        if hasUserFile {
            sig = "user:\(st.st_ino):\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec):\(st.st_size)"
        } else {
            sig = "bundle"
        }

        lock.lock()
        if sig == loadedSignature {
            lock.unlock()
            return false
        }
        lock.unlock()

        var data: Data?
        if hasUserFile {
            data = try? Data(contentsOf: URL(fileURLWithPath: userPluginPath))
        }
        if data == nil, let bundleURL = Bundle.main.url(forResource: "pricing", withExtension: "json") {
            data = try? Data(contentsOf: bundleURL)
        }
        guard let raw = data,
              let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            return false
        }
        lock.lock()
        defer { lock.unlock() }
        loadedSignature = sig
        resolved.removeAll(keepingCapacity: true)
        if let defDict = json["default"] as? [String: Any] {
            defaultRate = Self.parseRate(defDict, fallback: defaultRate)
        }
        if let mDict = json["models"] as? [String: [String: Any]] {
            var next: [String: ModelRate] = [:]
            for (k, v) in mDict {
                next[k.lowercased()] = Self.parseRate(v, fallback: defaultRate)
            }
            models = next
        }
        return true
    }

    func reload() {
        lock.lock()
        loadedSignature = ""
        lock.unlock()
        _ = reloadIfNeeded()
    }

    private static func parseRate(_ d: [String: Any], fallback: ModelRate) -> ModelRate {
        let inp = (d["input"] as? NSNumber)?.doubleValue ?? fallback.input
        let cr = (d["cached_input"] as? NSNumber)?.doubleValue ?? (inp * 0.1)
        let cw = (d["cache_write"] as? NSNumber)?.doubleValue ?? inp
        let out = (d["output"] as? NSNumber)?.doubleValue ?? fallback.output
        return ModelRate(input: inp, cachedInput: cr, cacheWrite: cw, output: out)
    }

    func rate(for modelName: String) -> ModelRate {
        lock.lock()
        defer { lock.unlock() }
        if let hit = resolved[modelName] { return hit }
        let rate = resolve(modelName)
        resolved[modelName] = rate
        return rate
    }

    private func resolve(_ modelName: String) -> ModelRate {
        let m = modelName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if m.isEmpty { return defaultRate }
        if let exact = models[m] { return exact }
        var bestKey = ""
        var bestRate: ModelRate?
        for (k, r) in models {
            if m.contains(k) && k.count > bestKey.count {
                bestKey = k
                bestRate = r
            }
        }
        return bestRate ?? defaultRate
    }

    func estimate(model: String, uncachedIn: Int64, cacheRead: Int64, cacheWrite: Int64, output: Int64) -> (cost: Double, savings: Double) {
        rate(for: model).estimate(uncachedIn: uncachedIn, cacheRead: cacheRead, cacheWrite: cacheWrite, output: output)
    }
}

extension ModelRate {
    func estimate(uncachedIn: Int64, cacheRead: Int64, cacheWrite: Int64, output: Int64) -> (cost: Double, savings: Double) {
        let r = self
        let cost = (
            Double(uncachedIn) * r.input +
            Double(cacheRead) * r.cachedInput +
            Double(cacheWrite) * r.cacheWrite +
            Double(output) * r.output
        ) / 1_000_000.0
        let writeSurcharge = max(0.0, r.cacheWrite - r.input) * Double(cacheWrite) / 1_000_000.0
        let readDiscount = max(0.0, r.input - r.cachedInput) * Double(cacheRead) / 1_000_000.0
        let savings = max(0.0, readDiscount - writeSurcharge)
        return (cost, savings)
    }
}

// MARK: - Core Collector Engine

final class UsageCollectorEngine: @unchecked Sendable {
    private struct CodexThreadMeta {
        let title: String
        let cwd: String
        let gitBranch: String
        let model: String
    }

    private struct AgyConvMeta {
        let title: String
        let workspaceUris: String
        let source: String
        let parentId: String
        let nestingDepth: Int
    }

    // The regular scan and a background CLI poll can finish after the switch changes.
    private let preferenceLock = NSLock()
    private var partnerEnabled = PartnerQuotaPreference.enabled
    private var claudeSourceEnabled = ExtraSourcePreference.claudeEnabled
    private var geminiCLISourceEnabled = ExtraSourcePreference.geminiCLIEnabled
    private var lastDaemonSuccessDate: Date?
    private var cachedDaemonPlan: (pid: Int32, port: Int, plan: String, fetchedAt: Date)?

    var monitorPartnerQuota: Bool {
        get { preferenceLock.withLock { partnerEnabled } }
        set { preferenceLock.withLock { partnerEnabled = newValue } }
    }
    var monitorClaudeCode: Bool {
        get { preferenceLock.withLock { claudeSourceEnabled } }
        set { preferenceLock.withLock { claudeSourceEnabled = newValue } }
    }
    var monitorGeminiCLI: Bool {
        get { preferenceLock.withLock { geminiCLISourceEnabled } }
        set { preferenceLock.withLock { geminiCLISourceEnabled = newValue } }
    }
    var lastLiveAgyDaemonSuccessAt: Date? {
        preferenceLock.withLock { lastDaemonSuccessDate }
    }

    private struct FastStat: Equatable {
        let mtime: Date
        let mtimeSec: TimeInterval
        let size: UInt64
        let inode: UInt64
        let isRegular: Bool
    }

    private static func fastStat(_ path: String) -> FastStat? {
        var st = Darwin.stat()
        guard stat(path, &st) == 0 else { return nil }
        let sec = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) * 1e-9
        return FastStat(
            mtime: Date(timeIntervalSince1970: sec),
            mtimeSec: sec,
            size: UInt64(max(0, st.st_size)),
            inode: st.st_ino,
            isRegular: (st.st_mode & S_IFMT) == S_IFREG
        )
    }

    private static func sqliteFileSignature(_ dbPath: String) -> String {
        guard let main = fastStat(dbPath) else { return "\(dbPath):missing" }
        let wal = fastStat(dbPath + "-wal")
        return "\(dbPath):\(main.inode):\(main.mtimeSec):\(main.size):\(wal?.mtimeSec ?? 0):\(wal?.size ?? 0)"
    }

    private var cachedCodexMetaSig: [String] = []
    private var cachedCodexMeta: [String: CodexThreadMeta] = [:]
    private var cachedAgyMetaSig: [String] = []
    private var cachedAgyMeta: [String: AgyConvMeta] = [:]

    private struct CachedSessionState {
        let enriched: [EnrichedSession]
        let codexFiles: [ParsedSessionFile]
        let agyFiles: [ParsedSessionFile]
        let latestLogRL: RateLimitSnapshot?
        let flags: (partner: Bool, claude: Bool, gemini: Bool)
    }
    private var cachedSessionState: CachedSessionState?

    private struct CachedScanReuse {
        let result: ScanResult
        let scanAt: Date
        let dayStart: Date
        let nextTransition: Date?
        let includePartner: Bool
    }
    private var cachedScanReuse: CachedScanReuse?
    private var currentDataRevision: UInt64 = 0

    private var diskCache: SessionCache?
    private var retryCacheWrite = false
    private var fileCache: [String: FileCacheRecord] = [:]
    private let pricing = PricingResolver()
    private let isoFormatterFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private let isoFormatterBasic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private let uuidRegex = try! NSRegularExpression(
        pattern: "([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})",
        options: [.caseInsensitive]
    )

    private struct PersistedAgyBucketPoint: Codable {
        let bucketId: String // "gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"
        let timestamp: Date
        let planType: String
        let usedPercent: Double
        let windowMinutes: Int
        let resetsAt: Date
    }

    private static var agyQuotaHistoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("TokenUsageMonitor/agy-quota-history-v2.json")
    }

    static func isAgyPartnerModel(_ model: String) -> Bool {
        let m = model.lowercased()
        return m.contains("claude") || m.contains("gpt") || m.contains("sonnet")
            || m.contains("opus") || m.contains("haiku") || m.contains("o1-")
            || m.contains("o3-") || m.contains("o4-")
    }

    private var hasLoadedCache = false

    func parseISODate(_ raw: Any?, fallback: Date) -> Date {
        if let num = raw as? NSNumber {
            let v = num.doubleValue
            if v > 0 {
                return Date(timeIntervalSince1970: v > 1e11 ? v / 1000.0 : v)
            }
        }
        if let s = raw as? String, !s.isEmpty {
            if let d = isoFormatterFractional.date(from: s) { return d }
            if let d = isoFormatterBasic.date(from: s) { return d }
        }
        return fallback
    }

    static func normalizeProject(_ rawPath: String) -> (short: String, full: String) {
        var p = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.isEmpty { return ("未关联项目", "") }

        if p.hasPrefix("["),
           let d = p.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: d) as? [String],
           let first = arr.first {
            p = first
        }
        if p.hasPrefix("file://") {
            if let url = URL(string: p) {
                p = url.path
            } else {
                p = String(p.dropFirst("file://".count)).removingPercentEncoding ?? p
            }
        } else {
            p = p.removingPercentEncoding ?? p
        }
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        if p.isEmpty { return ("未关联项目", "") }

        if p.range(of: #"^(/private)?/tmp/gr-[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil {
            return ("Gemini 代码评审", "/tmp/gr-*")
        }
        // Codex desktop auto-creates one folder per ad-hoc chat: ~/Documents/Codex/<yyyy-mm-dd>/<slug>
        if p.range(of: #"/Documents/Codex/\d{4}-\d{2}-\d{2}(/|$)"#, options: .regularExpression) != nil {
            return ("Codex 临时对话", "~/Documents/Codex/<日期>/*")
        }
        if p.contains("/.gemini/antigravity/brain/") && p.hasSuffix("/scratch") {
            return ("未关联项目", "")
        }
        if p.hasSuffix("/.gemini/antigravity/scratch") {
            return ("Antigravity Scratch", "~/.gemini/antigravity/scratch")
        }

        let home = NSHomeDirectory()
        if p == home { return ("主目录", "~") }
        let displayPath = p.hasPrefix(home) ? "~" + String(p.dropFirst(home.count)) : p
        let parts = p.split(separator: "/").map(String.init)
        guard let last = parts.last else { return ("根目录", displayPath) }

        let genericLeafs: Set<String> = ["work", "src", "main", "master", "app", "repo", "trunk"]
        if parts.count >= 2 && genericLeafs.contains(last.lowercased()) {
            return ("\(parts[parts.count - 2])/\(last)", displayPath)
        } else if parts.count >= 3 && parts[parts.count - 2].lowercased() == "work" {
            return ("\(parts[parts.count - 3])/\(last)", displayPath)
        }
        return (last, displayPath)
    }

    // MARK: File Enumeration & Incremental Parsing

    private func findJsonlFiles(in rootDir: String) -> [String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootDir),
              let enumerator = fm.enumerator(
                at: URL(fileURLWithPath: rootDir),
                includingPropertiesForKeys: [.isRegularFileKey],
                options: []
              ) else {
            return []
        }
        var results: [String] = []
        for case let fileURL as URL in enumerator {
            // File providers sometimes mark every child of ~/.codex as hidden.
            if fileURL.lastPathComponent.hasPrefix(".") {
                enumerator.skipDescendants()
                continue
            }
            if fileURL.pathExtension == "jsonl",
               (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                results.append(fileURL.path)
            }
        }
        return results.sorted()
    }

    private func findAgyTranscripts(in agyHome: String) -> [String] {
        let brainPath = (agyHome as NSString).appendingPathComponent("brain")
        let fm = FileManager.default
        guard let convDirs = try? fm.contentsOfDirectory(atPath: brainPath) else { return [] }
        var results: [String] = []
        for cid in convDirs {
            let tf = ((brainPath as NSString)
                .appendingPathComponent(cid) as NSString)
                .appendingPathComponent(".system_generated/logs/transcript.jsonl")
            if fm.fileExists(atPath: tf) {
                results.append(tf)
            }
        }
        return results.sorted()
    }

    private func extractUUID(from text: String) -> String? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let match = uuidRegex.firstMatch(in: text, options: [], range: range) {
            return ns.substring(with: match.range(at: 1))
        }
        return nil
    }

    private static let needleTokenUsageRecord = Data("\"token_usage_record\"".utf8)
    private static let needleSettings = Data("\"thread_settings_applied\"".utf8)
    private static let needleTokenCount = Data("\"token_count\"".utf8)
    private static let needleTurnContext = Data("\"turn_context\"".utf8)
    private static let needleSessionMeta = Data("\"session_meta\"".utf8)
    private static let needleResponseItem = Data("\"response_item\"".utf8)
    private static let needleUserMessage = Data("\"user_message\"".utf8)
    private static let needleInputTokens = Data("\"input_tokens\"".utf8)
    private static let needleUserInput = Data("\"USER_INPUT\"".utf8)
    private static let needleUsage = Data("\"usage\"".utf8)
    private static let needleSummary = Data("\"summary\"".utf8)
    private static let needleRoleUser = Data("\"user\"".utf8)

    private static func extractCleanCodexPrompt(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let skipPrefixes = [
            "# AGENTS.md", "<INSTRUCTIONS", "<environment_context",
            "<permissions", "<user_instructions", "<subagent_notification",
            "<system", "<collaboration_mode", "<command-message", "<local-command",
            "<command-name", "<caveat"
        ]
        for pref in skipPrefixes where trimmed.hasPrefix(pref) {
            return nil
        }
        for line in trimmed.components(separatedBy: .newlines) {
            let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && !clean.hasPrefix("<") && !clean.hasPrefix("```") {
                return String(clean.prefix(60))
            }
        }
        return nil
    }

    static func isAutomatedSession(isSubagent: Bool, project: String, title: String, model: String) -> Bool {
        if isSubagent { return true }
        if project == "Gemini 代码评审" { return true }
        if model.lowercased().contains("auto-review") { return true }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if t == "Guardian review"
            || t.hasPrefix("只读纯文本代码审查")
            || t.hasPrefix("你是独立代码审查员")
            || t.hasPrefix("直接给结论，禁止调用工具") {
            return true
        }
        return false
    }

    /// Fast byte-level newline scanner avoiding expensive Unicode grapheme segmentation on multi-MB JSONL lines.
    private static func scanJSONLLines(_ fileData: Data, from offset: Int = 0, handler: (Data) -> Void) {
        fileData.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let count = rawBuf.count
            var lineStart = offset
            var i = offset
            while i < count {
                if base[i] == 0x0A { // '\n'
                    var len = i - lineStart
                    if len > 0 && base[lineStart + len - 1] == 0x0D { len -= 1 }
                    if len > 2 {
                        let slice = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base.advanced(by: lineStart)), count: len, deallocator: .none)
                        handler(slice)
                    }
                    lineStart = i + 1
                }
                i += 1
            }
            if lineStart < count {
                var len = count - lineStart
                if len > 0 && base[lineStart + len - 1] == 0x0D { len -= 1 }
                if len > 2 {
                    let slice = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base.advanced(by: lineStart)), count: len, deallocator: .none)
                    handler(slice)
                }
            }
        }
    }

    private func parseCodexFile(path: String, sourceTag: String, mtime: Date, data: Data,
                                previous: FileCacheRecord?) -> (ParsedSessionFile, CodexCheckpoint?, Bool) {
        // Check the complete cached prefix. Same-inode rewrites or rotations must
        // never splice old counts into a different log with a similar tail.
        var digest = SHA256()
        let prefixSize = previous.map { $0.fileSize < UInt64(data.count) && $0.checkpoint != nil ? Int($0.fileSize) : 0 } ?? 0
        var offset = 0
        if prefixSize > 0, let checkpoint = previous?.checkpoint {
            digest.update(data: data.prefix(prefixSize))
            if Data(digest.finalize()) == checkpoint.prefixDigest {
                offset = prefixSize
            }
        }
        digest.update(data: data.dropFirst(prefixSize))
        let seed = offset > 0 ? previous : nil
        let parsed = seed?.parsed
        let baseName = (path as NSString).lastPathComponent
        var sessionId = parsed?.sessionId ?? extractUUID(from: baseName) ?? (baseName as NSString).deletingPathExtension
        var cwd = parsed?.cwd ?? ""
        var gitBranch = parsed?.gitBranch ?? ""
        var currentModel = parsed?.defaultModel ?? ""
        var firstSnippet = parsed?.firstUserSnippet ?? ""
        var contextWindow: Int64 = parsed?.contextWindow ?? 0
        var latestRL = parsed?.rateLimit
        let usageRecords = seed?.checkpoint?.hasUsageRecords == true
        var turEvents: [UsageEvent] = usageRecords ? (parsed?.events ?? []) : []
        var tcEvents: [UsageEvent] = usageRecords ? [] : (parsed?.events ?? [])
        var quotaSamples = parsed?.quotaSamples ?? []
        var speeds = seed?.checkpoint?.speedContext ?? CodexSpeedContext()
        var prevTcTotal: Int64 = seed?.checkpoint?.previousTotal ?? 0
        // A partial last line may change after the writer flushes. If the log uses
        // mtime instead of timestamps its earlier events also need re-dating.
        var canResume = data.last == 0x0A

        Self.scanJSONLLines(data, from: offset) { lineData in
            let needPrompt = firstSnippet.isEmpty
                && (lineData.range(of: Self.needleResponseItem) != nil || lineData.range(of: Self.needleUserMessage) != nil)
            if !needPrompt
                && lineData.range(of: Self.needleTokenUsageRecord) == nil
                && lineData.range(of: Self.needleTokenCount) == nil
                && lineData.range(of: Self.needleTurnContext) == nil
                && lineData.range(of: Self.needleSettings) == nil
                && lineData.range(of: Self.needleSessionMeta) == nil {
                return
            }
            guard let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                return
            }
            let otype = obj["type"] as? String ?? ""
            let timestamp = self.parseISODate(obj["timestamp"], fallback: .distantPast)
            let evDate = timestamp == .distantPast ? mtime : timestamp
            let payload = obj["payload"] as? [String: Any]
            if timestamp == .distantPast &&
                (otype == "token_usage_record" || (payload?["type"] as? String) == "token_count") {
                canResume = false
            }

            if firstSnippet.isEmpty {
                if otype == "event_msg", let p = payload, (p["type"] as? String) == "user_message",
                   let msg = p["message"] as? String,
                   let clean = Self.extractCleanCodexPrompt(msg) {
                    firstSnippet = clean
                } else if otype == "response_item", let p = payload, (p["role"] as? String) == "user",
                          let items = p["content"] as? [[String: Any]] {
                    for it in items {
                        if let txt = it["text"] as? String, let clean = Self.extractCleanCodexPrompt(txt) {
                            firstSnippet = clean
                            break
                        }
                    }
                }
            }

            if otype == "session_meta", let p = payload {
                if let sid = p["id"] as? String, !sid.isEmpty { sessionId = sid }
                if let c = p["cwd"] as? String, !c.isEmpty, cwd.isEmpty { cwd = c }
                if let git = p["git"] as? [String: Any], let br = git["branch"] as? String, !br.isEmpty, gitBranch.isEmpty {
                    gitBranch = br
                }
            } else if otype == "event_msg", let p = payload, p["type"] as? String == "thread_settings_applied" {
                let thread = p["thread_id"] as? String ?? sessionId
                let fields = p["thread_settings"] as? [String: Any] ?? [:]
                speeds.apply(fields, thread: thread, at: timestamp)
                if thread == sessionId, let m = fields["model"] as? String, !m.isEmpty { currentModel = m }
            } else if otype == "turn_context", let p = payload {
                if p["service_tier"] != nil {
                    speeds.apply(p, thread: p["thread_id"] as? String ?? sessionId, at: timestamp)
                }
                if let m = p["model"] as? String, !m.isEmpty { currentModel = m }
                if let c = p["cwd"] as? String, !c.isEmpty, cwd.isEmpty { cwd = c }
            } else if otype == "token_usage_record", let p = payload, let u = p["usage"] as? [String: Any] {
                let model = (p["model"] as? String) ?? (currentModel.isEmpty ? "codex-unknown" : currentModel)
                let rawIn = (u["input_tokens"] as? NSNumber)?.int64Value ?? 0
                let cRead = (u["cached_input_tokens"] as? NSNumber)?.int64Value ?? 0
                let cWrite = (u["cache_write_input_tokens"] as? NSNumber)?.int64Value ?? 0
                let rawOut = (u["output_tokens"] as? NSNumber)?.int64Value ?? 0
                let reasoning = (u["reasoning_output_tokens"] as? NSNumber)?.int64Value ?? 0

                let uncachedIn = max(0, rawIn - cRead - cWrite)
                let totalIn = uncachedIn + cRead + cWrite
                if totalIn + rawOut > 0 {
                    turEvents.append(UsageEvent(
                        timestamp: evDate,
                        model: model,
                        uncachedInput: uncachedIn,
                        cacheRead: cRead,
                        cacheWrite: cWrite,
                        output: rawOut,
                        reasoning: reasoning,
                        contextSize: totalIn + rawOut,
                        speed: speeds.resolve(p, usage: u, session: sessionId, model: model, at: evDate)
                    ))
                }
            } else if otype == "event_msg", let p = payload, (p["type"] as? String) == "token_count" {
                let activeModel = currentModel.isEmpty ? "codex-unknown" : currentModel

                if let info = p["info"] as? [String: Any] {
                    let cw = (info["model_context_window"] as? NSNumber)?.int64Value ?? 0
                    if cw > contextWindow { contextWindow = cw }
                    if let totU = info["total_token_usage"] as? [String: Any],
                       let lastU = info["last_token_usage"] as? [String: Any] {
                        let totVal = (totU["total_tokens"] as? NSNumber)?.int64Value ?? 0
                        if totVal > prevTcTotal {
                            prevTcTotal = totVal
                            let rawIn = (lastU["input_tokens"] as? NSNumber)?.int64Value ?? 0
                            let cRead = (lastU["cached_input_tokens"] as? NSNumber)?.int64Value ?? 0
                            let cWrite = (lastU["cache_write_input_tokens"] as? NSNumber)?.int64Value ?? 0
                            let rawOut = (lastU["output_tokens"] as? NSNumber)?.int64Value ?? 0
                            let reasoning = (lastU["reasoning_output_tokens"] as? NSNumber)?.int64Value ?? 0
                            let uncachedIn = max(0, rawIn - cRead - cWrite)
                            let totalIn = uncachedIn + cRead + cWrite
                            if totalIn + rawOut > 0 {
                                tcEvents.append(UsageEvent(
                                    timestamp: evDate,
                                    model: activeModel,
                                    uncachedInput: uncachedIn,
                                    cacheRead: cRead,
                                    cacheWrite: cWrite,
                                    output: rawOut,
                                    reasoning: reasoning,
                                    contextSize: totalIn + rawOut,
                                    speed: speeds.resolve(p, usage: lastU, session: sessionId, model: activeModel, at: evDate)
                                ))
                            }
                        }
                    }
                }

                if let rl = p["rate_limits"] as? [String: Any] {
                    // Separate named limits must not alter the account-wide history.
                    if let id = rl["limit_id"] as? String, !id.isEmpty, id.lowercased() != "codex" { return }
                    let planType = (rl["plan_type"] as? String) ?? "unknown"
                    let prim = Self.parseRLWindow(rl["primary"] as? [String: Any])
                    let sec = Self.parseRLWindow(rl["secondary"] as? [String: Any])
                    if (prim != nil || sec != nil) && (latestRL == nil || evDate >= latestRL!.observedAt) {
                        latestRL = RateLimitSnapshot(
                            observedAt: evDate,
                            planType: planType,
                            limitName: (rl["limit_name"] as? String) ?? "",
                            primary: prim ?? sec,
                            secondary: prim != nil ? sec : nil
                        )
                    }
                    var seenWindows: Set<Int> = []
                    for case let pw? in [prim, sec] {
                        guard let resetDate = pw.resetsAt, seenWindows.insert(pw.windowMinutes).inserted else { continue }
                        quotaSamples.append(QuotaSamplePoint(
                            timestamp: evDate,
                            planType: planType,
                            usedPercent: pw.usedPercent,
                            windowMinutes: pw.windowMinutes,
                            resetsAt: resetDate
                        ))
                    }
                }
            }
        }

        let checkpoint = canResume ? CodexCheckpoint(prefixDigest: Data(digest.finalize()),
                                                     previousTotal: prevTcTotal,
                                                     hasUsageRecords: !turEvents.isEmpty, speedContext: speeds) : nil
        let file = ParsedSessionFile(
            provider: "codex",
            sourceTag: sourceTag,
            sessionId: sessionId,
            filePath: path,
            fileMtime: mtime,
            cwd: cwd,
            gitBranch: gitBranch,
            firstUserSnippet: firstSnippet,
            defaultModel: currentModel,
            contextWindow: contextWindow,
            rateLimit: latestRL,
            quotaSamples: quotaSamples,
            events: turEvents.isEmpty ? tcEvents : turEvents
        )
        return (file, checkpoint, offset > 0)
    }

    private static func parseRLWindow(_ d: [String: Any]?) -> RateLimitWindowInfo? {
        guard let d = d else { return nil }
        guard let pct = (d["used_percent"] as? NSNumber)?.doubleValue, (0...100).contains(pct) else { return nil }
        let wMin = (d["window_minutes"] as? NSNumber)?.intValue ?? 0
        var resetDate: Date?
        if let rEpoch = (d["resets_at"] as? NSNumber)?.doubleValue, rEpoch > 0 {
            resetDate = Date(timeIntervalSince1970: rEpoch)
        }
        return RateLimitWindowInfo(usedPercent: pct, windowMinutes: wMin, resetsAt: resetDate)
    }

    private func parseAgyFile(path: String, sourceTag: String, mtime: Date, data: Data,
                              previous: FileCacheRecord?) -> (ParsedSessionFile, AgyCheckpoint?, Bool) {
        // .../<agyHome>/brain/<conv-id>/.system_generated/logs/transcript.jsonl
        var digest = SHA256()
        let prefixSize: Int = {
            guard let prev = previous, let cp = prev.agyCheckpoint,
                  prev.fileSize < UInt64(data.count),
                  cp.stepKeys.count == prev.parsed.events.count else { return 0 }
            return Int(prev.fileSize)
        }()
        var offset = 0
        if prefixSize > 0, let cp = previous?.agyCheckpoint {
            digest.update(data: data.prefix(prefixSize))
            if Data(digest.finalize()) == cp.prefixDigest {
                offset = prefixSize
            }
        }
        digest.update(data: data.dropFirst(prefixSize))

        let convDir = (((path as NSString).deletingLastPathComponent as NSString)
            .deletingLastPathComponent as NSString)
            .deletingLastPathComponent
        let sessionId = (convDir as NSString).lastPathComponent

        let seed = offset > 0 ? previous : nil
        var firstSnippet = seed?.parsed.firstUserSnippet ?? ""
        var defaultModel = seed?.parsed.defaultModel ?? ""
        var stepMap: [Int: UsageEvent] = [:]
        if let seed, let cp = seed.agyCheckpoint {
            stepMap.reserveCapacity(cp.stepKeys.count + 8)
            for (k, ev) in zip(cp.stepKeys, seed.parsed.events) {
                stepMap[k] = ev
            }
        }
        var fallbackSeq = seed?.agyCheckpoint?.fallbackSeq ?? 1_000_000
        var canResume = data.last == 0x0A

        Self.scanJSONLLines(data, from: offset) { lineData in
            let hasInputTok = lineData.range(of: Self.needleInputTokens) != nil
            let needSnippet = firstSnippet.isEmpty && lineData.range(of: Self.needleUserInput) != nil
            if !hasInputTok && !needSnippet { return }

            guard let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                return
            }

            if firstSnippet.isEmpty, (obj["type"] as? String) == "USER_INPUT", let rawC = obj["content"] as? String {
                var body = rawC
                if let r1 = body.range(of: "<USER_REQUEST>"), let r2 = body.range(of: "</USER_REQUEST>"), r1.upperBound < r2.lowerBound {
                    body = String(body[r1.upperBound..<r2.lowerBound])
                }
                if let firstLine = body.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first, !firstLine.isEmpty {
                    firstSnippet = String(firstLine.prefix(60))
                }
            }

            let inTok = (obj["input_tokens"] as? NSNumber)?.int64Value ?? 0
            let crTok = (obj["cache_read_tokens"] as? NSNumber)?.int64Value ?? 0
            let cwTok = (obj["cache_write_tokens"] as? NSNumber)?.int64Value ?? 0
            let outTok = (obj["output_tokens"] as? NSNumber)?.int64Value ?? 0
            let thinkTok = (obj["thinking_tokens"] as? NSNumber)?.int64Value ?? 0

            if inTok + crTok + cwTok + outTok <= 0 { return }

            let parsedDate = self.parseISODate(obj["created_at"] ?? obj["timestamp"], fallback: .distantPast)
            if parsedDate == .distantPast { canResume = false }
            let evDate = parsedDate == .distantPast ? mtime : parsedDate
            let model = (obj["model"] as? String) ?? (defaultModel.isEmpty ? "antigravity-unknown" : defaultModel)
            defaultModel = model

            let key: Int
            if let sIdx = (obj["step_index"] as? NSNumber)?.intValue {
                key = sIdx
            } else {
               fallbackSeq += 1
               key = fallbackSeq
            }

            let totalIn = inTok + crTok + cwTok
            stepMap[key] = UsageEvent(
                timestamp: evDate,
                model: model,
                uncachedInput: inTok,
                cacheRead: crTok,
                cacheWrite: cwTok,
                output: outTok,
                reasoning: thinkTok,
                contextSize: totalIn + outTok
            )
        }

        let sortedKeys = stepMap.keys.sorted()
        let orderedEvents = sortedKeys.compactMap { stepMap[$0] }
        let checkpoint = canResume ? AgyCheckpoint(
            prefixDigest: Data(digest.finalize()),
            fallbackSeq: fallbackSeq,
            stepKeys: sortedKeys
        ) : nil
        let file = ParsedSessionFile(
            provider: "antigravity",
            sourceTag: sourceTag,
            sessionId: sessionId,
            filePath: path,
            fileMtime: mtime,
            cwd: "",
            gitBranch: "",
            firstUserSnippet: firstSnippet,
            defaultModel: defaultModel,
            contextWindow: 1_000_000,
            rateLimit: nil,
            quotaSamples: [],
            events: orderedEvents
        )
        return (file, checkpoint, offset > 0)
    }

    // MARK: Claude Code & Gemini CLI Parsers

    private func findGeminiCLIChats(in geminiHome: String) -> [(path: String, projectRoot: String)] {
        let tmpDir = (geminiHome as NSString).appendingPathComponent("tmp")
        let fm = FileManager.default
        guard let projectDirs = try? fm.contentsOfDirectory(atPath: tmpDir) else { return [] }

        var invertedProjects: [String: String] = [:]
        let projectsJsonPath = (geminiHome as NSString).appendingPathComponent("projects.json")
        if let raw = try? Data(contentsOf: URL(fileURLWithPath: projectsJsonPath)),
           let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
           let map = obj["projects"] as? [String: String] {
            for (projPath, slug) in map where !projPath.isEmpty && !slug.isEmpty {
                invertedProjects[slug] = projPath
            }
        }

        var results: [(path: String, projectRoot: String)] = []
        for slug in projectDirs.sorted() where !slug.hasPrefix(".") {
            let slugPath = (tmpDir as NSString).appendingPathComponent(slug)
            let chatsDir = (slugPath as NSString).appendingPathComponent("chats")
            guard let chatFiles = try? fm.contentsOfDirectory(atPath: chatsDir) else { continue }

            let rootMarkerPath = (slugPath as NSString).appendingPathComponent(".project_root")
            var resolvedRoot = ""
            if let rootData = try? Data(contentsOf: URL(fileURLWithPath: rootMarkerPath)),
               let rootStr = String(data: rootData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rootStr.isEmpty {
                resolvedRoot = rootStr
            } else if let mapped = invertedProjects[slug] {
                resolvedRoot = mapped
            }

            for name in chatFiles.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
                results.append(((chatsDir as NSString).appendingPathComponent(name), resolvedRoot))
            }
        }
        return results
    }

    private func parseClaudeFile(path: String, mtime: Date, data: Data,
                                 previous: FileCacheRecord?) -> (ParsedSessionFile, ClaudeCheckpoint?, Bool) {
        var digest = SHA256()
        let prefixSize: Int = {
            guard let prev = previous, let cp = prev.claudeCheckpoint,
                  prev.fileSize < UInt64(data.count),
                  cp.messageKeys.count == prev.parsed.events.count else { return 0 }
            return Int(prev.fileSize)
        }()
        var offset = 0
        if prefixSize > 0, let cp = previous?.claudeCheckpoint {
            digest.update(data: data.prefix(prefixSize))
            if Data(digest.finalize()) == cp.prefixDigest {
                offset = prefixSize
            }
        }
        digest.update(data: data.dropFirst(prefixSize))

        let seed = offset > 0 ? previous : nil
        let baseName = (path as NSString).lastPathComponent
        var sessionId = seed?.parsed.sessionId ?? extractUUID(from: baseName) ?? (baseName as NSString).deletingPathExtension
        var cwd = seed?.parsed.cwd ?? ""
        var gitBranch = seed?.parsed.gitBranch ?? ""
        var defaultModel = seed?.parsed.defaultModel ?? ""
        var firstSnippet = seed?.parsed.firstUserSnippet ?? ""
        var isSidechain = path.contains("/subagents/") || seed?.parsed.sourceTag == "claude-subagent"
        var fallbackSeq = seed?.claudeCheckpoint?.fallbackSeq ?? 0

        var orderedKeys: [String] = []
        var eventByKey: [String: UsageEvent] = [:]
        if let seed, let cp = seed.claudeCheckpoint {
            orderedKeys = cp.messageKeys
            eventByKey.reserveCapacity(cp.messageKeys.count + 8)
            for (k, ev) in zip(cp.messageKeys, seed.parsed.events) {
                eventByKey[k] = ev
            }
        }
        var canResume = data.last == 0x0A

        Self.scanJSONLLines(data, from: offset) { lineData in
            let hasUsage = lineData.range(of: Self.needleUsage) != nil
            let needPrompt = firstSnippet.isEmpty
                && (lineData.range(of: Self.needleRoleUser) != nil || lineData.range(of: Self.needleSummary) != nil)
            if !hasUsage && !needPrompt { return }

            guard let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                return
            }

            if let sid = obj["sessionId"] as? String, !sid.isEmpty, !path.contains("/subagents/") {
                sessionId = sid
            }
            if cwd.isEmpty, let c = obj["cwd"] as? String, !c.isEmpty {
                cwd = c
            }
            if gitBranch.isEmpty, let br = obj["gitBranch"] as? String, !br.isEmpty {
                gitBranch = br
            }
            if (obj["isSidechain"] as? Bool) == true {
                isSidechain = true
            }

            let otype = (obj["type"] as? String) ?? ""
            if otype == "summary", let sum = obj["summary"] as? String,
               let clean = Self.extractCleanCodexPrompt(sum) {
                firstSnippet = clean
            } else if firstSnippet.isEmpty && otype == "user" {
                let msg = obj["message"] as? [String: Any]
                let content = msg?["content"] ?? obj["content"]
                if let text = content as? String, let clean = Self.extractCleanCodexPrompt(text) {
                    firstSnippet = clean
                } else if let items = content as? [[String: Any]] {
                    for it in items {
                        if (it["type"] as? String ?? "text") == "text",
                           let txt = it["text"] as? String,
                           let clean = Self.extractCleanCodexPrompt(txt) {
                            firstSnippet = clean
                            break
                        }
                    }
                }
            }

            guard hasUsage else { return }
            let msg = obj["message"] as? [String: Any]
            guard let u = (msg?["usage"] as? [String: Any]) ?? (obj["usage"] as? [String: Any]) else {
                return
            }

            let uncachedIn = max(0, (u["input_tokens"] as? NSNumber)?.int64Value ?? 0)
            let cRead = max(0, (u["cache_read_input_tokens"] as? NSNumber)?.int64Value ?? 0)
            var cWrite = max(0, (u["cache_creation_input_tokens"] as? NSNumber)?.int64Value ?? 0)
            if cWrite == 0, let cc = u["cache_creation"] as? [String: Any] {
                let e5 = (cc["ephemeral_5m_input_tokens"] as? NSNumber)?.int64Value ?? 0
                let e1h = (cc["ephemeral_1h_input_tokens"] as? NSNumber)?.int64Value ?? 0
                cWrite = max(0, e5 + e1h)
            }
            let outTok = max(0, (u["output_tokens"] as? NSNumber)?.int64Value ?? 0)
            if uncachedIn + cRead + cWrite + outTok <= 0 { return }

            let rawModel = (msg?["model"] as? String) ?? (obj["model"] as? String) ?? ""
            if rawModel == "<synthetic>" { return }
            let model = !rawModel.isEmpty ? rawModel : (defaultModel.isEmpty ? "claude-sonnet-4" : defaultModel)
            defaultModel = model

            let parsedDate = self.parseISODate(obj["timestamp"] ?? obj["createdAt"], fallback: .distantPast)
            if parsedDate == .distantPast { canResume = false }
            let evDate = parsedDate == .distantPast ? mtime : parsedDate

            let key: String
            if let mid = msg?["id"] as? String, !mid.isEmpty {
                key = mid
            } else if let uid = obj["uuid"] as? String, !uid.isEmpty {
                key = "u:" + uid
            } else {
                fallbackSeq += 1
                key = "seq:\(fallbackSeq)"
            }

            if let existing = eventByKey[key] {
                let mergedIn = max(existing.uncachedInput, uncachedIn)
                let mergedRead = max(existing.cacheRead, cRead)
                let mergedWrite = max(existing.cacheWrite, cWrite)
                let mergedOut = max(existing.output, outTok)
                eventByKey[key] = UsageEvent(
                    timestamp: max(existing.timestamp, evDate),
                    model: model,
                    uncachedInput: mergedIn,
                    cacheRead: mergedRead,
                    cacheWrite: mergedWrite,
                    output: mergedOut,
                    reasoning: max(existing.reasoning, 0),
                    contextSize: mergedIn + mergedRead + mergedWrite + mergedOut
                )
            } else {
                orderedKeys.append(key)
                let totIn = uncachedIn + cRead + cWrite
                eventByKey[key] = UsageEvent(
                    timestamp: evDate,
                    model: model,
                    uncachedInput: uncachedIn,
                    cacheRead: cRead,
                    cacheWrite: cWrite,
                    output: outTok,
                    reasoning: 0,
                    contextSize: totIn + outTok
                )
            }
        }

        let orderedEvents = orderedKeys.compactMap { eventByKey[$0] }
        let ctxWin: Int64 = defaultModel.lowercased().contains("1m") ? 1_000_000 : 200_000
        let checkpoint = canResume ? ClaudeCheckpoint(
            prefixDigest: Data(digest.finalize()),
            fallbackSeq: fallbackSeq,
            messageKeys: orderedKeys
        ) : nil
        let file = ParsedSessionFile(
            provider: "claude",
            sourceTag: isSidechain ? "claude-subagent" : "claude-code",
            sessionId: sessionId,
            filePath: path,
            fileMtime: mtime,
            cwd: cwd,
            gitBranch: gitBranch,
            firstUserSnippet: firstSnippet,
            defaultModel: defaultModel,
            contextWindow: ctxWin,
            rateLimit: nil,
            quotaSamples: [],
            events: orderedEvents
        )
        return (file, checkpoint, offset > 0)
    }

    private func parseGeminiCLIFile(path: String, projectRoot: String, mtime: Date, data: Data) -> ParsedSessionFile {
        let baseName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ParsedSessionFile(
                provider: "gemini-cli", sourceTag: "gemini-cli", sessionId: baseName,
                filePath: path, fileMtime: mtime, cwd: projectRoot, gitBranch: "",
                firstUserSnippet: "", defaultModel: "", contextWindow: 1_048_576,
                rateLimit: nil, quotaSamples: [], events: []
            )
        }

        let sessionId = (root["sessionId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? baseName
        let kind = ((root["kind"] as? String) ?? "").lowercased()
        let isSub = kind == "subagent"
        let fallbackSessionDate = parseISODate(root["lastUpdated"] ?? root["startTime"], fallback: mtime)
        let messages = (root["messages"] as? [[String: Any]]) ?? []

        var firstSnippet = ""
        var defaultModel = ""
        var events: [UsageEvent] = []

        for m in messages {
            let mtype = ((m["type"] as? String) ?? "").lowercased()
            if firstSnippet.isEmpty && mtype == "user" {
                if let text = m["content"] as? String, let clean = Self.extractCleanCodexPrompt(text) {
                    firstSnippet = clean
                } else if let parts = m["content"] as? [[String: Any]] {
                    for part in parts {
                        if let txt = part["text"] as? String, let clean = Self.extractCleanCodexPrompt(txt) {
                            firstSnippet = clean
                            break
                        }
                    }
                }
            }

            guard let tok = m["tokens"] as? [String: Any] else { continue }
            let rawIn = max(0, (tok["input"] as? NSNumber)?.int64Value ?? 0)
            let cached = max(0, (tok["cached"] as? NSNumber)?.int64Value ?? 0)
            let toolTok = max(0, (tok["tool"] as? NSNumber)?.int64Value ?? 0)
            let candOut = max(0, (tok["output"] as? NSNumber)?.int64Value ?? 0)
            let thoughts = max(0, (tok["thoughts"] as? NSNumber)?.int64Value ?? 0)

            let promptTotal = rawIn + toolTok
            let cRead = min(promptTotal, cached)
            let uncachedIn = max(0, promptTotal - cRead)
            let billedOut = candOut + thoughts
            if uncachedIn + cRead + billedOut <= 0 { continue }

            let evDate = parseISODate(m["timestamp"], fallback: fallbackSessionDate)
            let model = (m["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (defaultModel.isEmpty ? "gemini-2.5-pro" : defaultModel)
            defaultModel = model
            events.append(UsageEvent(
                timestamp: evDate,
                model: model,
                uncachedInput: uncachedIn,
                cacheRead: cRead,
                cacheWrite: 0,
                output: billedOut,
                reasoning: thoughts,
                contextSize: uncachedIn + cRead + billedOut
            ))
        }

        return ParsedSessionFile(
            provider: "gemini-cli",
            sourceTag: isSub ? "gemini-cli-subagent" : "gemini-cli",
            sessionId: sessionId,
            filePath: path,
            fileMtime: mtime,
            cwd: projectRoot,
            gitBranch: "",
            firstUserSnippet: firstSnippet,
            defaultModel: defaultModel,
            contextWindow: 1_048_576,
            rateLimit: nil,
            quotaSamples: [],
            events: events
        )
    }

    // MARK: Read-Only SQLite Metadata Readers

    private func loadCodexSQLiteMeta(homes: [String], force: Bool = false) -> (meta: [String: CodexThreadMeta], changed: Bool) {
        let fm = FileManager.default
        var dbPaths: [String] = []
        var sigs: [String] = []
        for home in homes {
            guard let items = try? fm.contentsOfDirectory(atPath: home) else { continue }
            for dbName in items.filter({ $0.hasPrefix("state_") && $0.hasSuffix(".sqlite") }).sorted() {
                let dbPath = (home as NSString).appendingPathComponent(dbName)
                dbPaths.append(dbPath)
                sigs.append(Self.sqliteFileSignature(dbPath))
            }
        }
        if !force && sigs == cachedCodexMetaSig {
            return (cachedCodexMeta, false)
        }
        var result: [String: CodexThreadMeta] = [:]
        for dbPath in dbPaths {
            var db: OpaquePointer?
            if sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db = db {
                sqlite3_busy_timeout(db, 1000)
                let sql = "SELECT id, title, cwd, git_branch, model FROM threads;"
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt {
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let tid = Self.colString(stmt, 0)
                        if tid.isEmpty { continue }
                        result[tid] = CodexThreadMeta(
                            title: Self.colString(stmt, 1),
                            cwd: Self.colString(stmt, 2),
                            gitBranch: Self.colString(stmt, 3),
                            model: Self.colString(stmt, 4)
                        )
                    }
                    sqlite3_finalize(stmt)
                }
                sqlite3_close(db)
            } else if let db = db {
                sqlite3_close(db)
            }
        }
        cachedCodexMetaSig = sigs
        cachedCodexMeta = result
        return (result, true)
    }

    private func loadAgySQLiteMeta(homes: [(path: String, tag: String)], force: Bool = false) -> (meta: [String: AgyConvMeta], changed: Bool) {
        var sigs: [String] = []
        for (home, _) in homes {
            let dbPath = (home as NSString).appendingPathComponent("conversation_summaries.db")
            sigs.append(Self.sqliteFileSignature(dbPath))
        }
        if !force && sigs == cachedAgyMetaSig {
            return (cachedAgyMeta, false)
        }
        var result: [String: AgyConvMeta] = [:]
        for (home, defaultTag) in homes {
            let dbPath = (home as NSString).appendingPathComponent("conversation_summaries.db")
            if Self.fastStat(dbPath) == nil { continue }
            var db: OpaquePointer?
            if sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db = db {
                sqlite3_busy_timeout(db, 1000)
                let sql = "SELECT conversation_id, title, workspace_uris, source, parent_conversation_id, nesting_depth FROM conversation_summaries;"
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt {
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let cid = Self.colString(stmt, 0)
                        if cid.isEmpty { continue }
                        let prev = result[cid]
                        let title = Self.colString(stmt, 1)
                        let ws = Self.colString(stmt, 2)
                        let src = Self.colString(stmt, 3)
                        let pid = Self.colString(stmt, 4)
                        let depth = Int(sqlite3_column_int(stmt, 5))
                        result[cid] = AgyConvMeta(
                            title: title.isEmpty ? (prev?.title ?? "") : title,
                            workspaceUris: ws.isEmpty ? (prev?.workspaceUris ?? "") : ws,
                            source: src.isEmpty ? (prev?.source ?? defaultTag) : src,
                            parentId: pid.isEmpty ? (prev?.parentId ?? "") : pid,
                            nestingDepth: max(depth, prev?.nestingDepth ?? 0)
                        )
                    }
                    sqlite3_finalize(stmt)
                }
                sqlite3_close(db)
            } else if let db = db {
                sqlite3_close(db)
            }
        }
        cachedAgyMetaSig = sigs
        cachedAgyMeta = result
        return (result, true)
    }

    private static func colString(_ stmt: OpaquePointer, _ idx: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: cStr).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Scan (file IO, cached & parallel)

    static var codexHome: String {
        let env = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? ""
        if !env.isEmpty { return (env as NSString).expandingTildeInPath }
        return (NSHomeDirectory() as NSString).appendingPathComponent(".codex")
    }

    static var claudeHome: String {
        let env = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] ?? ""
        if !env.isEmpty { return (env as NSString).expandingTildeInPath }
        return (NSHomeDirectory() as NSString).appendingPathComponent(".claude")
    }

    static var geminiHome: String {
        let env = ProcessInfo.processInfo.environment["GEMINI_CLI_HOME"] ?? ""
        if !env.isEmpty { return (env as NSString).expandingTildeInPath }
        return (NSHomeDirectory() as NSString).appendingPathComponent(".gemini")
    }

    func scan(forceReloadAll: Bool = false) -> ScanResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        if diskCache == nil { diskCache = SessionCache() }
        if !hasLoadedCache {
            if !forceReloadAll { fileCache = diskCache?.load() ?? [:] }
            hasLoadedCache = true
        }
        let pricingChanged = forceReloadAll ? { pricing.reload(); return true }() : pricing.reloadIfNeeded()

        let home = NSHomeDirectory()
        let codexHome = Self.codexHome
        let ducxHome = (home as NSString).appendingPathComponent(".ducxMax")
        let activeFlags = (partner: monitorPartnerQuota, claude: monitorClaudeCode, gemini: monitorGeminiCLI)

        enum SourceKind {
            case codex
            case antigravity
            case claude
            case geminiCLI(projectRoot: String)
        }

        struct Candidate {
            let path: String
            let tag: String
            let kind: SourceKind
            let mtime: Date
            let mtimeSec: TimeInterval
            let size: UInt64
            let number: UInt64?
        }

        var candidates: [Candidate] = []
        let codexRoots: [(String, String)] = [
            ((codexHome as NSString).appendingPathComponent("sessions"), "codex"),
            ((codexHome as NSString).appendingPathComponent("archived_sessions"), "codex-archived"),
            ((codexHome as NSString).appendingPathComponent("ducxMax_history_archive"), "ducxMax-archive"),
            ((ducxHome as NSString).appendingPathComponent("sessions"), "ducxMax")
        ]
        for (dir, tag) in codexRoots {
            for fp in findJsonlFiles(in: dir) {
                guard let st = Self.fastStat(fp), st.isRegular else { continue }
                candidates.append(Candidate(path: fp, tag: tag, kind: .codex, mtime: st.mtime,
                                            mtimeSec: st.mtimeSec, size: st.size, number: st.inode))
            }
        }
        let agyHomes: [(path: String, tag: String)] = [
            ((home as NSString).appendingPathComponent(".gemini/antigravity"), "agy-desktop"),
            ((home as NSString).appendingPathComponent(".gemini/antigravity-cli"), "agy-cli")
        ]
        for (dir, tag) in agyHomes {
            for fp in findAgyTranscripts(in: dir) {
                guard let st = Self.fastStat(fp), st.isRegular else { continue }
                candidates.append(Candidate(path: fp, tag: tag, kind: .antigravity, mtime: st.mtime,
                                            mtimeSec: st.mtimeSec, size: st.size, number: st.inode))
            }
        }
        if activeFlags.claude {
            let claudeProjectsDir = (Self.claudeHome as NSString).appendingPathComponent("projects")
            for fp in findJsonlFiles(in: claudeProjectsDir) {
                guard let st = Self.fastStat(fp), st.isRegular else { continue }
                candidates.append(Candidate(path: fp, tag: "claude-code", kind: .claude, mtime: st.mtime,
                                            mtimeSec: st.mtimeSec, size: st.size, number: st.inode))
            }
        }
        if activeFlags.gemini {
            for item in findGeminiCLIChats(in: Self.geminiHome) {
                guard let st = Self.fastStat(item.path), st.isRegular else { continue }
                candidates.append(Candidate(path: item.path, tag: "gemini-cli",
                                            kind: .geminiCLI(projectRoot: item.projectRoot),
                                            mtime: st.mtime, mtimeSec: st.mtimeSec,
                                            size: st.size, number: st.inode))
            }
        }

        var stats = ScanStatistics()
        var nextCache: [String: FileCacheRecord] = [:]
        nextCache.reserveCapacity(candidates.count)
        var stale: [Candidate] = []
        for c in candidates {
            if !forceReloadAll, let hit = fileCache[c.path], hit.fileNumber == c.number,
               abs(hit.mtimeInterval - c.mtimeSec) < 1e-6, hit.fileSize == c.size {
                if case .geminiCLI(let root) = c.kind, hit.parsed.cwd != root, !root.isEmpty {
                    stale.append(c)
                } else {
                    nextCache[c.path] = hit
                    stats.cached += 1
                }
            } else {
                stale.append(c)
            }
        }
        var dirty: [String: FileCacheRecord] = [:]
        let lock = NSLock()
        let previous = fileCache
        DispatchQueue.concurrentPerform(iterations: stale.count) { k in
            let c = stale[k]
            let old = previous[c.path]
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: c.path), options: .mappedIfSafe),
                  UInt64(data.count) == c.size else {
                // Keep the old metadata too, so a transient read error is retried.
                lock.lock()
                nextCache[c.path] = old
                stats.unreadable += 1
                lock.unlock()
                return
            }
            let parsed: ParsedSessionFile
            var checkpoint: CodexCheckpoint?
            var agyCheckpoint: AgyCheckpoint?
            var claudeCheckpoint: ClaudeCheckpoint?
            var resumed = false
            let reusablePrev = (!forceReloadAll && old?.fileNumber == c.number) ? old : nil
            switch c.kind {
            case .codex:
                (parsed, checkpoint, resumed) = self.parseCodexFile(
                    path: c.path, sourceTag: c.tag, mtime: c.mtime, data: data,
                    previous: reusablePrev)
            case .antigravity:
                (parsed, agyCheckpoint, resumed) = self.parseAgyFile(
                    path: c.path, sourceTag: c.tag, mtime: c.mtime, data: data,
                    previous: reusablePrev)
            case .claude:
                (parsed, claudeCheckpoint, resumed) = self.parseClaudeFile(
                    path: c.path, mtime: c.mtime, data: data,
                    previous: reusablePrev)
            case .geminiCLI(let projectRoot):
                parsed = self.parseGeminiCLIFile(
                    path: c.path, projectRoot: projectRoot, mtime: c.mtime, data: data)
            }
            let record = FileCacheRecord(mtimeInterval: c.mtimeSec, fileSize: c.size,
                                         fileNumber: c.number, parsed: parsed,
                                         checkpoint: checkpoint, agyCheckpoint: agyCheckpoint,
                                         claudeCheckpoint: claudeCheckpoint)
            lock.lock()
            nextCache[c.path] = record
            dirty[c.path] = record
            if resumed { stats.resumed += 1 } else { stats.parsed += 1 }
            lock.unlock()
        }

        let removed = Set(fileCache.keys).subtracting(nextCache.keys)
        let replace = forceReloadAll || retryCacheWrite
        if replace || !dirty.isEmpty || !removed.isEmpty {
            retryCacheWrite = diskCache?.save(replace ? nextCache : dirty, removing: removed, replaceAll: replace) != true
        }
        stats.diskWriteFailed = retryCacheWrite
        fileCache = nextCache

        let (codexMeta, codexMetaChanged) = loadCodexSQLiteMeta(homes: [codexHome, ducxHome], force: forceReloadAll)
        let (agyMeta, agyMetaChanged) = loadAgySQLiteMeta(homes: agyHomes, force: forceReloadAll)
        let flagsChanged = cachedSessionState.map { $0.flags != activeFlags } ?? true
        let sessionsNeedRebuild = forceReloadAll || !dirty.isEmpty || !removed.isEmpty || stats.unreadable > 0
            || codexMetaChanged || agyMetaChanged || flagsChanged || cachedSessionState == nil

        let enriched: [EnrichedSession]
        let codexFiles: [ParsedSessionFile]
        let agyFiles: [ParsedSessionFile]
        var latestRL: RateLimitSnapshot?

        if !sessionsNeedRebuild, let state = cachedSessionState {
            enriched = state.enriched
            codexFiles = state.codexFiles
            agyFiles = state.agyFiles
            latestRL = state.latestLogRL
        } else {
            var codexByUid: [String: ParsedSessionFile] = [:]
            var agyByUid: [String: ParsedSessionFile] = [:]
            var claudeByUid: [String: ParsedSessionFile] = [:]
            var geminiByUid: [String: ParsedSessionFile] = [:]

            func insertBest(_ map: inout [String: ParsedSessionFile], _ parsed: ParsedSessionFile) {
                if let prior = map[parsed.sessionId],
                   prior.events.count > parsed.events.count ||
                    (prior.events.count == parsed.events.count && prior.fileMtime >= parsed.fileMtime) {
                    return
                }
                map[parsed.sessionId] = parsed
            }

            for c in candidates {
                guard let parsed = nextCache[c.path]?.parsed else { continue }
                switch c.kind {
                case .codex: insertBest(&codexByUid, parsed)
                case .antigravity: insertBest(&agyByUid, parsed)
                case .claude: insertBest(&claudeByUid, parsed)
                case .geminiCLI: insertBest(&geminiByUid, parsed)
                }
            }

            var built: [EnrichedSession] = []
            built.reserveCapacity(codexByUid.count + agyByUid.count + claudeByUid.count + geminiByUid.count)
            var logRL: RateLimitSnapshot?

            for (sid, s) in codexByUid {
                if let rl = s.rateLimit, logRL == nil || rl.observedAt >= logRL!.observedAt {
                    logRL = rl
                }
                let m = codexMeta[sid]
                let cwd = !s.cwd.isEmpty ? s.cwd : (m?.cwd ?? "")
                let (pShort, pFull) = Self.normalizeProject(cwd)
                var rawTitle = Self.cleanTitle(m?.title ?? "")
                if rawTitle.isEmpty { rawTitle = Self.cleanTitle(s.firstUserSnippet) }
                let title = rawTitle.isEmpty ? "Codex · \(pShort)" : rawTitle
                let br = !s.gitBranch.isEmpty ? s.gitBranch : (m?.gitBranch ?? "")
                built.append(EnrichedSession(parsed: s, effectiveTag: s.sourceTag, title: title, project: pShort, projectPath: pFull, gitBranch: br, isSubagent: false))
            }
            for (sid, s) in agyByUid {
                let m = agyMeta[sid]
                let (pShort, pFull) = Self.normalizeProject(m?.workspaceUris ?? "")
                let isCli = (m?.source.contains("CLI") == true) || s.sourceTag == "agy-cli"
                let tag = isCli ? "agy-cli" : "agy-desktop"
                var title = Self.cleanTitle(m?.title ?? "")
                if title.isEmpty { title = Self.cleanTitle(s.firstUserSnippet) }
                if title.isEmpty { title = isCli ? "Antigravity CLI 会话" : "Antigravity 会话" }
                let isSub = !(m?.parentId ?? "").isEmpty || (m?.nestingDepth ?? 0) > 0
                built.append(EnrichedSession(parsed: s, effectiveTag: tag, title: title, project: pShort, projectPath: pFull, gitBranch: "", isSubagent: isSub))
            }
            for (_, s) in claudeByUid where !s.events.isEmpty {
                let (pShort, pFull) = Self.normalizeProject(s.cwd)
                var title = Self.cleanTitle(s.firstUserSnippet)
                if title.isEmpty { title = "Claude Code · \(pShort)" }
                let isSub = s.sourceTag == "claude-subagent" || s.filePath.contains("/subagents/")
                built.append(EnrichedSession(parsed: s, effectiveTag: s.sourceTag, title: title,
                                             project: pShort, projectPath: pFull, gitBranch: s.gitBranch, isSubagent: isSub))
            }
            for (_, s) in geminiByUid where !s.events.isEmpty {
                let (pShort, pFull) = Self.normalizeProject(s.cwd)
                var title = Self.cleanTitle(s.firstUserSnippet)
                if title.isEmpty { title = "Gemini CLI · \(pShort)" }
                let isSub = s.sourceTag == "gemini-cli-subagent"
                built.append(EnrichedSession(parsed: s, effectiveTag: s.sourceTag, title: title,
                                             project: pShort, projectPath: pFull, gitBranch: "", isSubagent: isSub))
            }

            let cFiles = Array(codexByUid.values)
            let aFiles = Array(agyByUid.values)
            cachedSessionState = CachedSessionState(
                enriched: built,
                codexFiles: cFiles,
                agyFiles: aFiles,
                latestLogRL: logRL,
                flags: activeFlags
            )
            enriched = built
            codexFiles = cFiles
            agyFiles = aFiles
            latestRL = logRL
        }

        // Account polls can update the display and reset timer, but never become
        // local token events or precise samples for progress comparisons.
        latestRL = CodexQuotaCache.latest(log: latestRL, poll: CodexQuotaCache().load())
        let (agyGeminiRL, agyPartnerRL, agyHistory, agyHistoryChanged) = fetchAndRecordAgyQuotas()

        let now = Date()
        let dayStart = Formatters.calendarUTC8.startOfDay(for: now)
        if !forceReloadAll, !sessionsNeedRebuild, !pricingChanged, !agyHistoryChanged,
           let reuse = cachedScanReuse,
           reuse.includePartner == activeFlags.partner,
           reuse.dayStart == dayStart,
           (reuse.nextTransition.map { now < $0 } ?? true),
           reuse.result.rateLimit == latestRL,
           reuse.result.agyRateLimit == agyGeminiRL,
           reuse.result.agyPartnerRateLimit == agyPartnerRL {
            let fastResult = reuse.result
            return ScanResult(
                sessions: fastResult.sessions,
                peerMetas: fastResult.peerMetas,
                rateLimit: fastResult.rateLimit,
                quotaEstimate: fastResult.quotaEstimate,
                agyRateLimit: fastResult.agyRateLimit,
                agyQuotaEstimate: fastResult.agyQuotaEstimate,
                agyWeeklyQuotaEstimate: fastResult.agyWeeklyQuotaEstimate,
                agyPartnerRateLimit: fastResult.agyPartnerRateLimit,
                agyPartnerQuotaEstimate: fastResult.agyPartnerQuotaEstimate,
                agyPartnerWeeklyEstimate: fastResult.agyPartnerWeeklyEstimate,
                elapsedMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000.0,
                quotaReadings: fastResult.quotaReadings,
                statistics: stats,
                dataRevision: fastResult.dataRevision
            )
        }

        let quotaEst = computeQuotaEstimate(codexFiles: codexFiles, latestRL: latestRL)
        var geminiEvents: [UsageEvent] = [], partnerEvents: [UsageEvent] = []
        if agyGeminiRL != nil || agyPartnerRL != nil {
            for file in agyFiles {
                for event in file.events {
                    if Self.isAgyPartnerModel(event.model) {
                        if agyPartnerRL != nil { partnerEvents.append(event) }
                    } else {
                        geminiEvents.append(event)
                    }
                }
            }
            geminiEvents.sort { $0.timestamp < $1.timestamp }
            partnerEvents.sort { $0.timestamp < $1.timestamp }
        }
        let agy5hQE = computeAgyWindowEstimate(
            poolEvents: geminiEvents, window: agyGeminiRL?.primary,
            bucketId: "gemini-5h", isPartnerPool: false, history: agyHistory
        )
        let agyWeekQE = computeAgyWindowEstimate(
            poolEvents: geminiEvents, window: agyGeminiRL?.secondary,
            bucketId: "gemini-weekly", isPartnerPool: false, history: agyHistory
        )
        let partner5hQE = computeAgyWindowEstimate(
            poolEvents: partnerEvents, window: agyPartnerRL?.primary,
            bucketId: "3p-5h", isPartnerPool: true, history: agyHistory
        )
        let partnerWeekQE = computeAgyWindowEstimate(
            poolEvents: partnerEvents, window: agyPartnerRL?.secondary,
            bucketId: "3p-weekly", isPartnerPool: true, history: agyHistory
        )
        currentDataRevision &+= 1
        let result = ScanResult(
            sessions: enriched,
            rateLimit: latestRL,
            quotaEstimate: quotaEst,
            agyRateLimit: agyGeminiRL,
            agyQuotaEstimate: agy5hQE,
            agyWeeklyQuotaEstimate: agyWeekQE,
            agyPartnerRateLimit: agyPartnerRL,
            agyPartnerQuotaEstimate: partner5hQE,
            agyPartnerWeeklyEstimate: partnerWeekQE,
            elapsedMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000.0,
            quotaReadings: agyHistory.compactMap { p in
                guard let period = QuotaPeriod(rawValue: p.windowMinutes) else { return nil }
                return QuotaReading(pool: p.bucketId.hasPrefix("3p-") ? .partner : .gemini,
                                    period: period, plan: p.planType, timestamp: p.timestamp,
                                    reset: p.resetsAt, percent: p.usedPercent)
            },
            statistics: stats,
            dataRevision: currentDataRevision
        )
        var transitions: [Date] = []
        for case let snap? in [latestRL, agyGeminiRL, agyPartnerRL] {
            for case let win? in [snap.primary, snap.secondary] {
                let obs = win.observedAt ?? snap.observedAt
                let staleAt = obs.addingTimeInterval(ReadingAge.limit)
                if staleAt > now { transitions.append(staleAt) }
                if let r = win.resetsAt, r > now { transitions.append(r) }
            }
        }
        cachedScanReuse = CachedScanReuse(
            result: result,
            scanAt: now,
            dayStart: dayStart,
            nextTransition: transitions.min(),
            includePartner: activeFlags.partner
        )
        return result
    }

    // MARK: Antigravity Dual-Pool (Gemini Native + Claude/GPT) × (5h + Weekly) Live Quota

    private let historyLock = NSLock()
    private var cachedAgyHistory: [PersistedAgyBucketPoint]?
    private var cachedAgyHistoryStat: (inode: UInt64, mtimeSec: TimeInterval, size: UInt64)?

    private func loadAgyQuotaHistoryLocked() -> [PersistedAgyBucketPoint] {
        let path = Self.agyQuotaHistoryURL.path
        guard let st = Self.fastStat(path), st.isRegular else {
            cachedAgyHistory = nil
            cachedAgyHistoryStat = nil
            return []
        }
        let key = (inode: st.inode, mtimeSec: st.mtimeSec, size: st.size)
        if let hit = cachedAgyHistory, let prev = cachedAgyHistoryStat,
           prev.inode == key.inode, abs(prev.mtimeSec - key.mtimeSec) < 1e-6, prev.size == key.size {
            return hit
        }
        guard let data = try? Data(contentsOf: Self.agyQuotaHistoryURL),
              let decoded = try? JSONDecoder().decode([PersistedAgyBucketPoint].self, from: data) else {
            return []
        }
        cachedAgyHistory = decoded
        cachedAgyHistoryStat = key
        return decoded
    }

    private func loadAgyQuotaHistory() -> [PersistedAgyBucketPoint] {
        historyLock.lock()
        defer { historyLock.unlock() }
        return loadAgyQuotaHistoryLocked()
    }

    private static func compactAgyHistory(_ pts: [PersistedAgyBucketPoint]) -> [PersistedAgyBucketPoint] {
        var byBucket: [String: [PersistedAgyBucketPoint]] = [:]
        for p in pts {
            byBucket[p.bucketId, default: []].append(p)
        }
        var keptAll: [PersistedAgyBucketPoint] = []
        for (_, stream) in byBucket {
            let sorted = stream.sorted { $0.timestamp < $1.timestamp }
            guard !sorted.isEmpty else { continue }
            var kept: [PersistedAgyBucketPoint] = [sorted[0]]
            for i in 1..<sorted.count {
                let cur = sorted[i]
                let prev = kept.last!
                let isLast = (i == sorted.count - 1)
                let newCycle = abs(cur.resetsAt.timeIntervalSince(prev.resetsAt)) > 60
                let changed = abs(cur.usedPercent - prev.usedPercent) >= 0.02
                let heartbeat = cur.timestamp.timeIntervalSince(prev.timestamp) >= 1800
                if cur.usedPercent == 0 && prev.usedPercent == 0 {
                    kept[kept.count - 1] = cur
                } else if newCycle || changed || heartbeat {
                    kept.append(cur)
                } else if isLast {
                    kept[kept.count - 1] = cur
                }
            }
            keptAll.append(contentsOf: kept)
        }
        return keptAll.sorted { $0.timestamp < $1.timestamp }
    }

    private func recordAgySnapshotsIntoHistory(
        gemini: RateLimitSnapshot?,
        partner: RateLimitSnapshot?
    ) -> (history: [PersistedAgyBucketPoint], changed: Bool) {
        historyLock.lock()
        defer { historyLock.unlock() }

        let rawHistory = loadAgyQuotaHistoryLocked()
        let preCount = rawHistory.count
        var history = Self.compactAgyHistory(rawHistory)
        var changed = (history.count != preCount)

        func maybeAppend(bucketId: String, snap: RateLimitSnapshot?, win: RateLimitWindowInfo?) {
            guard let snap, let win, let reset = win.resetsAt else { return }
            let lastForBucket = history.last(where: { $0.bucketId == bucketId })
            let shouldAppend: Bool = {
                guard let last = lastForBucket else { return true }
                if last.usedPercent == 0 && win.usedPercent == 0 {
                    return snap.observedAt.timeIntervalSince(last.timestamp) >= 1800
                }
                if abs(last.resetsAt.timeIntervalSince(reset)) > 60 { return true }
                if abs(last.usedPercent - win.usedPercent) >= 0.02 { return true }
                return snap.observedAt.timeIntervalSince(last.timestamp) >= 1800
            }()
            if shouldAppend {
                history.append(PersistedAgyBucketPoint(
                    bucketId: bucketId,
                    timestamp: snap.observedAt,
                    planType: snap.planType,
                    usedPercent: win.usedPercent,
                    windowMinutes: win.windowMinutes,
                    resetsAt: reset
                ))
                changed = true
            }
        }

        maybeAppend(bucketId: "gemini-5h", snap: gemini, win: gemini?.primary)
        maybeAppend(bucketId: "gemini-weekly", snap: gemini, win: gemini?.secondary)
        if monitorPartnerQuota {
            maybeAppend(bucketId: "3p-5h", snap: partner, win: partner?.primary)
            maybeAppend(bucketId: "3p-weekly", snap: partner, win: partner?.secondary)
        }

        if changed {
            let cutoff = Date().addingTimeInterval(-180 * 86400)
            history = Array(history.filter { $0.timestamp >= cutoff }.suffix(40_000))
            try? FileManager.default.createDirectory(at: Self.agyQuotaHistoryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let encoded = try? JSONEncoder().encode(history) {
                try? encoded.write(to: Self.agyQuotaHistoryURL, options: .atomic)
                if let st = Self.fastStat(Self.agyQuotaHistoryURL.path) {
                    cachedAgyHistory = history
                    cachedAgyHistoryStat = (st.inode, st.mtimeSec, st.size)
                } else {
                    cachedAgyHistory = history
                    cachedAgyHistoryStat = nil
                }
            }
        }
        return (history, changed)
    }

    private func fetchAndRecordAgyQuotas() -> (RateLimitSnapshot?, RateLimitSnapshot?, [PersistedAgyBucketPoint], Bool) {
        let live = queryLocalAgyDaemonQuotas()
        let includePartner = monitorPartnerQuota
        let partner = includePartner ? live.partner : nil
        let hasLiveData = live.gemini != nil || partner != nil
        let recorded = hasLiveData
            ? recordAgySnapshotsIntoHistory(gemini: live.gemini, partner: partner)
            : (history: loadAgyQuotaHistory(), changed: false)
        let stored = recorded.history
        // Filter only the in-memory view. Keep old observations on disk for re-enabling.
        let history = includePartner ? stored : stored.filter { !$0.bucketId.hasPrefix("3p-") }
        if hasLiveData { return (live.gemini, partner, history, recorded.changed) }

        // Fallback to last persisted buckets if Antigravity desktop client is currently closed
        func reconstruct(pId: String, sId: String, limitName: String) -> RateLimitSnapshot? {
            let pLast = history.last(where: { $0.bucketId == pId })
            let sLast = history.last(where: { $0.bucketId == sId })
            guard pLast != nil || sLast != nil else { return nil }
            let obs = max(pLast?.timestamp ?? .distantPast, sLast?.timestamp ?? .distantPast)
            let plan = pLast?.planType ?? sLast?.planType ?? "Pro"
            let pWin = pLast.map { RateLimitWindowInfo(usedPercent: $0.usedPercent, windowMinutes: $0.windowMinutes,
                                                  resetsAt: $0.resetsAt, observedAt: $0.timestamp) }
            let sWin = sLast.map { RateLimitWindowInfo(usedPercent: $0.usedPercent, windowMinutes: $0.windowMinutes,
                                                  resetsAt: $0.resetsAt, observedAt: $0.timestamp) }
            return RateLimitSnapshot(observedAt: obs, planType: plan, limitName: limitName, primary: pWin, secondary: sWin)
        }
        let gSnap = reconstruct(pId: "gemini-5h", sId: "gemini-weekly", limitName: "Gemini Models")
        let pSnap = reconstruct(pId: "3p-5h", sId: "3p-weekly", limitName: "Claude and GPT models")
        return (gSnap, pSnap, history, false)
    }

    /// Background non-blocking refresh via `agy usage --json` (updates both daemon cache and persisted history).
    func refreshAgyQuotasViaCLIIfAvailable() -> Bool {
        let home = NSHomeDirectory()
        let candidates = [
            (home as NSString).appendingPathComponent(".local/bin/agy"),
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy"
        ]
        guard let agyBin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return false
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: agyBin)
        proc.arguments = ["usage", "--json"]
        let outPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exited.signal() }

        do {
            try proc.run()
        } catch {
            return false
        }

        var collected = Data()
        let readDone = DispatchSemaphore(value: 0)
        let reader = outPipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            collected = reader.readDataToEndOfFile()
            readDone.signal()
        }

        if exited.wait(timeout: .now() + 6.0) == .timedOut {
            if proc.isRunning { proc.terminate() }
            if exited.wait(timeout: .now() + 0.5) == .timedOut, proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
            try? reader.close()
            _ = readDone.wait(timeout: .now() + 0.5)
            return false
        }
        _ = readDone.wait(timeout: .now() + 1.0)
        guard proc.terminationStatus == 0 else { return false }

        guard let root = try? JSONSerialization.jsonObject(with: collected) as? [String: Any],
              let cmd = root["command"] as? [String: Any],
              let cmdData = cmd["data"] as? [String: Any],
              let groups = cmdData["groups"] as? [[String: Any]] else {
            return false
        }

        let includePartner = monitorPartnerQuota
        let existingPlan = loadAgyQuotaHistory().last { includePartner || !$0.bucketId.hasPrefix("3p-") }?.planType ?? "Pro"
        let parsed = parseAgyQuotaGroups(groups, planType: existingPlan, now: Date())
        if parsed.gemini != nil || parsed.partner != nil {
            _ = recordAgySnapshotsIntoHistory(gemini: parsed.gemini, partner: parsed.partner)
            return true
        }
        return false
    }

    private static func normalizeAgyPlanName(userStatus us: [String: Any]) -> String {
        if let tier = us["userTier"] as? [String: Any] {
            let tName = ((tier["name"] as? String) ?? (tier["id"] as? String) ?? "").lowercased()
            if tName.contains("ultra") { return "Ultra" }
            if tName.contains("enterprise") { return "Enterprise" }
            if tName.contains("team") { return "Team" }
            if tName.contains("pro") { return "Pro" }
        }
        let planInfo = (us["planStatus"] as? [String: Any])?["planInfo"] as? [String: Any]
        return (planInfo?["planName"] as? String) ?? "Pro"
    }

    private func parseAgyQuotaGroups(
        _ groups: [[String: Any]],
        planType: String,
        now: Date
    ) -> (gemini: RateLimitSnapshot?, partner: RateLimitSnapshot?) {
        var gem5h: RateLimitWindowInfo?
        var gemWeek: RateLimitWindowInfo?
        var p3p5h: RateLimitWindowInfo?
        var p3pWeek: RateLimitWindowInfo?

        let includePartner = monitorPartnerQuota
        for g in groups {
            let gName = ((g["displayName"] as? String) ?? (g["name"] as? String) ?? "").lowercased()
            let buckets = (g["buckets"] as? [[String: Any]]) ?? []
            for b in buckets {
                let bid = ((b["bucketId"] as? String) ?? (b["id"] as? String) ?? "").lowercased()
                let isPartner = bid.hasPrefix("3p-") || gName.contains("claude") || gName.contains("gpt")
                if isPartner && !includePartner { continue }
                let winStr = ((b["window"] as? String) ?? "").lowercased()
                let remNum = (b["remainingFraction"] as? NSNumber) ?? (b["remaining_fraction"] as? NSNumber)
                let rem = remNum?.doubleValue ?? 1.0
                let usedPct = max(0.0, min(100.0, (1.0 - rem) * 100.0))

                let isWeekly = winStr == "weekly" || bid.hasSuffix("-weekly")
                let wMin = isWeekly ? 10080 : 300
                let rawReset = b["resetTime"] ?? b["reset_time"]
                let resetDate = rawReset != nil
                    ? parseISODate(rawReset, fallback: now.addingTimeInterval(Double(wMin * 60)))
                    : nil
                let info = RateLimitWindowInfo(usedPercent: usedPct, windowMinutes: wMin, resetsAt: resetDate)

                if isPartner {
                    if isWeekly { p3pWeek = info } else { p3p5h = info }
                } else {
                    if isWeekly { gemWeek = info } else { gem5h = info }
                }
            }
        }

        var gemSnap: RateLimitSnapshot?
        if gem5h != nil || gemWeek != nil {
            gemSnap = RateLimitSnapshot(
                observedAt: now,
                planType: planType,
                limitName: "Gemini Models",
                primary: gem5h ?? gemWeek,
                secondary: gem5h != nil ? gemWeek : nil
            )
        }
        var partSnap: RateLimitSnapshot?
        if p3p5h != nil || p3pWeek != nil {
            partSnap = RateLimitSnapshot(
                observedAt: now,
                planType: planType,
                limitName: "Claude and GPT models",
                primary: p3p5h ?? p3pWeek,
                secondary: p3p5h != nil ? p3pWeek : nil
            )
        }
        return (gemSnap, partSnap)
    }

    private func queryLocalAgyDaemonQuotas() -> (gemini: RateLimitSnapshot?, partner: RateLimitSnapshot?) {
        let home = NSHomeDirectory()
        let daemonDirs = [
            (home as NSString).appendingPathComponent(".gemini/antigravity/daemon"),
            (home as NSString).appendingPathComponent(".gemini/antigravity-cli/daemon")
        ]
        let fm = FileManager.default
        var candidateFiles: [(path: String, mtime: Date)] = []
        for dir in daemonDirs {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in names where name.hasSuffix(".json") {
                let fp = (dir as NSString).appendingPathComponent(name)
                if let attrs = try? fm.attributesOfItem(atPath: fp),
                   let mtime = attrs[.modificationDate] as? Date {
                    candidateFiles.append((fp, mtime))
                }
            }
        }
        candidateFiles.sort { $0.mtime > $1.mtime }

        guard !candidateFiles.isEmpty else { return (nil, nil) }
        let sessionCfg = URLSessionConfiguration.ephemeral
        sessionCfg.timeoutIntervalForRequest = 1.2
        sessionCfg.timeoutIntervalForResource = 1.5
        let session = URLSession(configuration: sessionCfg)
        defer { session.finishTasksAndInvalidate() }

        func postDaemonRPC(port: Int, csrf: String, method: String) -> [String: Any]? {
            guard let url = URL(string: "http://127.0.0.1:\(port)/exa.language_server_pb.LanguageServerService/\(method)") else {
                return nil
            }
            var req = URLRequest(url: url, timeoutInterval: 1.2)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(csrf, forHTTPHeaderField: "x-codeium-csrf-token")
            req.httpBody = Data("{}".utf8)

            var responseData: Data?
            let sem = DispatchSemaphore(value: 0)
            session.dataTask(with: req) { data, resp, _ in
                if ((resp as? HTTPURLResponse)?.statusCode ?? 0) == 200 {
                    responseData = data
                }
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 1.5)
            guard let rData = responseData,
                  let obj = try? JSONSerialization.jsonObject(with: rData) as? [String: Any] else {
                return nil
            }
            return obj
        }

        for item in candidateFiles {
            guard let raw = try? Data(contentsOf: URL(fileURLWithPath: item.path)),
                  let info = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
                  let port = (info["httpPort"] as? NSNumber)?.intValue, port > 0,
                  let csrf = info["csrfToken"] as? String, !csrf.isEmpty else {
                continue
            }
            if let pid = (info["pid"] as? NSNumber)?.int32Value, pid > 0 {
                if kill(pid, 0) != 0 && errno == ESRCH {
                    continue
                }
            }
            let pid = (info["pid"] as? NSNumber)?.int32Value ?? 0
            let now = Date()
            let cachedPlan: String? = preferenceLock.withLock {
                if let c = cachedDaemonPlan, c.pid == pid, c.port == port, now.timeIntervalSince(c.fetchedAt) < 600 {
                    return c.plan
                }
                return nil
            }

            // Authoritative 4-bucket endpoint: RetrieveUserQuotaSummary (Gemini 5h/weekly + Claude&GPT 5h/weekly)
            if let summaryRoot = postDaemonRPC(port: port, csrf: csrf, method: "RetrieveUserQuotaSummary") {
                let inner = (summaryRoot["response"] as? [String: Any]) ?? summaryRoot
                if let groups = inner["groups"] as? [[String: Any]], !groups.isEmpty {
                    let planName: String
                    if let cachedPlan {
                        planName = cachedPlan
                    } else {
                        let statusRoot = postDaemonRPC(port: port, csrf: csrf, method: "GetUserStatus")
                        let us = statusRoot?["userStatus"] as? [String: Any]
                        planName = us.map(Self.normalizeAgyPlanName) ?? "Pro"
                        preferenceLock.withLock { cachedDaemonPlan = (pid, port, planName, now) }
                    }
                    let parsed = parseAgyQuotaGroups(groups, planType: planName, now: now)
                    if parsed.gemini != nil || parsed.partner != nil {
                        preferenceLock.withLock { lastDaemonSuccessDate = now }
                        return parsed
                    }
                }
            }

            let statusRoot = postDaemonRPC(port: port, csrf: csrf, method: "GetUserStatus")
            let us = statusRoot?["userStatus"] as? [String: Any]
            let planName = us.map(Self.normalizeAgyPlanName) ?? "Pro"
            if us != nil {
                preferenceLock.withLock { cachedDaemonPlan = (pid, port, planName, now) }
            }

            // Legacy fallback if RetrieveUserQuotaSummary is absent on an older daemon
            if let us {
                let configs = ((us["cascadeModelConfigData"] as? [String: Any])?["clientModelConfigs"] as? [[String: Any]]) ?? []
                var geminiBestUsed = -1.0
                var geminiReset: Date?
                var partnerBestUsed = -1.0
                var partnerReset: Date?

                for cfg in configs {
                    let label = ((cfg["label"] as? String) ?? "").lowercased()
                    guard let qi = cfg["quotaInfo"] as? [String: Any] else { continue }
                    let rem = (qi["remainingFraction"] as? NSNumber)?.doubleValue ?? 1.0
                    let usedPct = max(0.0, min(100.0, (1.0 - rem) * 100.0))
                    let resetDate = qi["resetTime"] != nil ? parseISODate(qi["resetTime"], fallback: now.addingTimeInterval(18000)) : nil

                    if label.contains("claude") || label.contains("gpt") {
                        guard monitorPartnerQuota else { continue }
                        if usedPct > partnerBestUsed {
                            partnerBestUsed = usedPct
                            partnerReset = resetDate
                        }
                    } else if label.contains("gemini") || label.contains("orchestrator") {
                        if usedPct > geminiBestUsed {
                            geminiBestUsed = usedPct
                            geminiReset = resetDate
                        }
                    }
                }

                let gSnap = geminiBestUsed >= 0 ? RateLimitSnapshot(
                    observedAt: now, planType: planName, limitName: "Gemini Models",
                    primary: RateLimitWindowInfo(usedPercent: geminiBestUsed, windowMinutes: 300, resetsAt: geminiReset),
                    secondary: nil
                ) : nil
                let pSnap = partnerBestUsed >= 0 ? RateLimitSnapshot(
                    observedAt: now, planType: planName, limitName: "Claude and GPT models",
                    primary: RateLimitWindowInfo(usedPercent: partnerBestUsed, windowMinutes: 300, resetsAt: partnerReset),
                    secondary: nil
                ) : nil
                if gSnap != nil || pSnap != nil {
                    preferenceLock.withLock { lastDaemonSuccessDate = now }
                    return (gSnap, pSnap)
                }
            }
        }
        return (nil, nil)
    }

    private func computeAgyWindowEstimate(
        poolEvents: [UsageEvent],
        window pw: RateLimitWindowInfo?,
        bucketId: String,
        isPartnerPool: Bool,
        history: [PersistedAgyBucketPoint]
    ) -> QuotaTokenEstimate? {
        guard let pw else { return nil }
        let now = Date()
        let totalPct = pw.effectiveUsedPercent(now: now)
        let isWeekly = pw.windowMinutes >= 10080
        let priorFloor: Double = {
            if isPartnerPool { return isWeekly ? 0.67 : 0.335 }
            return isWeekly ? 1.55 : 0.38
        }()
        let defaultTokPerUSD: Double = isPartnerPool ? 285_000.0 : 2_750_000.0

        let bucketHistory = history.filter { $0.bucketId == bucketId }

        func calibrateFromHistory(_ pts: [PersistedAgyBucketPoint]) -> (tokPerPct: Double, costPerPct: Double, span: Double)? {
            guard pts.count >= 2 else { return nil }
            var sumDP = 0.0
            var sumTok: Int64 = 0
            var sumCost = 0.0
            for i in 1..<pts.count {
                let p0 = pts[i - 1], p1 = pts[i]
                let dt = p1.timestamp.timeIntervalSince(p0.timestamp)
                let dp = p1.usedPercent - p0.usedPercent
                guard dt > 0, dt <= 1800, dp > 0.05, abs(p1.resetsAt.timeIntervalSince(p0.resetsAt)) <= 600 else { continue }
                let sortedEvents = poolEvents[...]
                let from = sortedEvents.firstAfter(p0.timestamp)
                let to = sortedEvents.firstAfter(p1.timestamp)
                let slice = sortedEvents[from..<to]
                if slice.isEmpty { continue }
                let sTok = slice.reduce(Int64(0)) { $0 + $1.totalTokens }
                let sCost = slice.reduce(0.0) { acc, ev in
                    acc + pricing.estimate(model: ev.model, uncachedIn: ev.uncachedInput, cacheRead: ev.cacheRead, cacheWrite: ev.cacheWrite, output: ev.output).cost
                }
                if sCost > 0 {
                    sumDP += dp
                    sumTok += sTok
                    sumCost += sCost
                }
            }
            guard sumDP >= 4.0, sumCost > 0, sumTok > 0 else { return nil }
            return (Double(sumTok) / sumDP, sumCost / sumDP, sumDP)
        }

        // Idle / full-capacity rolling window (0% used, resetTime not yet started)
        guard let activeReset = pw.resetsAt, activeReset > now else {
            let histCost = poolEvents.suffix(40).reduce(0.0) { acc, ev in
                acc + pricing.estimate(model: ev.model, uncachedIn: ev.uncachedInput, cacheRead: ev.cacheRead, cacheWrite: ev.cacheWrite, output: ev.output).cost
            }
            let histTok = poolEvents.suffix(40).reduce(Int64(0)) { $0 + $1.totalTokens }
            let histCalls = poolEvents.suffix(40).reduce(0) { $0 + max(1, $1.callCount) }
            let defaultAvgTokPerCall: Double = isPartnerPool ? 310_000.0 : 250_000.0
            let avgTokPerCall = histCalls >= 3
                ? min(1_500_000.0, max(30_000.0, Double(histTok) / Double(histCalls)))
                : defaultAvgTokPerCall
            let recentTokPerUSD = histCost > 0.05 ? (Double(histTok) / histCost) : defaultTokPerUSD
            let cal = calibrateFromHistory(bucketHistory)
            let cpp = cal?.costPerPct ?? priorFloor
            let tpp = cpp * recentTokPerUSD
            let fullTok = Int64((100.0 * tpp).rounded())
            let estTurns = max(1, Int((Double(fullTok) / avgTokPerCall).rounded()))
            return QuotaTokenEstimate(
                totalUsedPercent: 0, localUsedPercent: 0, syncedPeersUsedPercent: 0, otherUsedPercent: 0,
                localExactTokens: 0, localExactCostUSD: 0, syncedPeersExactTokens: 0,
                otherEstimatedTokens: 0, otherEstimatedCostUSD: 0,
                remainingEstimatedTokens: fullTok,
                tokensPerPercent: Int64(tpp.rounded()),
                costPerPercentUSD: cpp,
                isSameCycleCalibrated: cal != nil,
                estimatedRemainingTurns: estTurns
            )
        }

        let winSec = TimeInterval(max(60, pw.windowMinutes) * 60)
        let cycleStart = activeReset.addingTimeInterval(-winSec)

        let activeEvents = poolEvents[...].between(cycleStart, activeReset)
        let localTok = activeEvents.reduce(Int64(0)) { $0 + $1.totalTokens }
        let localCost = activeEvents.reduce(0.0) { acc, ev in
            acc + pricing.estimate(model: ev.model, uncachedIn: ev.uncachedInput, cacheRead: ev.cacheRead, cacheWrite: ev.cacheWrite, output: ev.output).cost
        }

        let cycleTokPerUSD: Double = localCost > 0.05 ? (Double(localTok) / localCost) : defaultTokPerUSD

        let activePts = bucketHistory.filter { abs($0.resetsAt.timeIntervalSince(activeReset)) <= 600 }
        var slope = calibrateFromHistory(activePts)
        var sameCycle = true
        if slope == nil {
            slope = calibrateFromHistory(bucketHistory)
            sameCycle = false
        }
        if let rawSlope = slope {
            slope = (rawSlope.costPerPct * cycleTokPerUSD, rawSlope.costPerPct, rawSlope.span)
        }

        if slope == nil && totalPct > 0 {
            let baselineCostPerPct = max(priorFloor, localCost > 0 ? (localCost / totalPct) : priorFloor)
            slope = (baselineCostPerPct * cycleTokPerUSD, baselineCostPerPct, 0)
            sameCycle = false
        }
        if slope == nil {
            slope = (priorFloor * cycleTokPerUSD, priorFloor, 0)
            sameCycle = false
        }

        guard let s = slope, s.costPerPct > 0 else {
            return QuotaTokenEstimate(
                totalUsedPercent: totalPct, localUsedPercent: totalPct, syncedPeersUsedPercent: 0, otherUsedPercent: 0,
                localExactTokens: localTok, localExactCostUSD: localCost, syncedPeersExactTokens: 0,
                otherEstimatedTokens: nil, otherEstimatedCostUSD: nil, remainingEstimatedTokens: nil,
                tokensPerPercent: nil, costPerPercentUSD: nil, isSameCycleCalibrated: false
            )
        }

        let estLocalPct = min(totalPct, max(0, localCost / s.costPerPct))
        let estOtherPct = max(0, totalPct - estLocalPct)
        let otherTok = Int64((estOtherPct * s.tokPerPct).rounded())
        let remTok = Int64((max(0, 100.0 - totalPct) * s.tokPerPct).rounded())
        let sampleSlice = activeEvents.count >= 3 ? Array(activeEvents.suffix(40)) : Array(poolEvents.suffix(40))
        let sliceTok = sampleSlice.reduce(Int64(0)) { $0 + $1.totalTokens }
        let sliceCalls = sampleSlice.reduce(0) { $0 + max(1, $1.callCount) }
        let fallbackAvgTok: Double = isPartnerPool ? 310_000.0 : 250_000.0
        let avgTokPerCall = sliceCalls >= 3
            ? min(1_500_000.0, max(30_000.0, Double(sliceTok) / Double(sliceCalls)))
            : fallbackAvgTok
        let estTurns = remTok > 0 ? max(1, Int((Double(remTok) / avgTokPerCall).rounded())) : 0

        return QuotaTokenEstimate(
            totalUsedPercent: totalPct,
            localUsedPercent: estLocalPct,
            syncedPeersUsedPercent: 0,
            otherUsedPercent: estOtherPct,
            localExactTokens: localTok,
            localExactCostUSD: localCost,
            syncedPeersExactTokens: 0,
            otherEstimatedTokens: otherTok,
            otherEstimatedCostUSD: estOtherPct * s.costPerPct,
            remainingEstimatedTokens: remTok,
            tokensPerPercent: Int64(s.tokPerPct.rounded()),
            costPerPercentUSD: s.costPerPct,
            isSameCycleCalibrated: sameCycle,
            estimatedRemainingTurns: estTurns
        )
    }

    private func computeQuotaEstimate(codexFiles: [ParsedSessionFile], latestRL: RateLimitSnapshot?,
                                      mergedSessions: [EnrichedSession]? = nil) -> QuotaTokenEstimate? {
        guard let rl = latestRL, let pw = rl.primary else { return nil }
        let now = Date()
        let totalPct = pw.effectiveUsedPercent(now: now)
        guard let activeReset = pw.resetsAt, activeReset > now else {
            return QuotaTokenEstimate(
                totalUsedPercent: 0, localUsedPercent: 0, syncedPeersUsedPercent: 0, otherUsedPercent: 0,
                localExactTokens: 0, localExactCostUSD: 0, syncedPeersExactTokens: 0,
                otherEstimatedTokens: 0, otherEstimatedCostUSD: 0,
                remainingEstimatedTokens: nil, tokensPerPercent: nil, costPerPercentUSD: nil,
                isSameCycleCalibrated: true
            )
        }

        // The readings and usage events are separate streams. A turn can have
        // just an explicit usage record, and a quota poll can have no usage at all.
        let duration = Double(pw.windowMinutes) * 60
        guard duration > 0 else { return nil }
        let samples = codexFiles.flatMap(\.quotaSamples).filter {
            $0.windowMinutes == pw.windowMinutes && $0.planType.lowercased() == rl.planType.lowercased() &&
                $0.timestamp <= now && $0.timestamp < $0.resetsAt &&
                $0.resetsAt.timeIntervalSince($0.timestamp) <= duration + 60
        }.sorted { $0.resetsAt < $1.resetsAt }
        var groups: [[QuotaSamplePoint]] = []
        for point in samples {
            if let first = groups.last?.first, point.resetsAt.timeIntervalSince(first.resetsAt) <= 60 {
                groups[groups.count - 1].append(point)
            } else {
                groups.append([point])
            }
        }
        var local: [UsageEvent] = []
        var remote: [UsageEvent] = []
        if let mergedSessions {
            for session in mergedSessions where session.parsed.provider == "codex" {
                if session.isLocalDevice { local.append(contentsOf: session.parsed.events) }
                else { remote.append(contentsOf: session.parsed.events) }
            }
        } else {
            local = codexFiles.flatMap(\.events)
        }
        local.removeAll { $0.timestamp > now }
        local.sort { $0.timestamp < $1.timestamp }
        remote.sort { $0.timestamp < $1.timestamp }

        func cost(_ e: UsageEvent) -> Double {
            pricing.estimate(model: e.model, uncachedIn: e.uncachedInput, cacheRead: e.cacheRead,
                             cacheWrite: e.cacheWrite, output: e.output).cost
        }
        let activeGroup = groups.last { abs($0[0].resetsAt.timeIntervalSince(activeReset)) <= 60 }
        let reset = min(activeReset, activeGroup?.first?.resetsAt ?? activeReset)
        let cycleStart = min(reset.addingTimeInterval(-duration), activeGroup?.map(\.timestamp).min() ?? reset)
        let usage = local[...].between(cycleStart, reset)
        let synced = remote[...].between(cycleStart, reset)
        let localTok = usage.reduce(Int64(0)) { $0 + $1.totalTokens }
        let localCost = usage.reduce(0.0) { $0 + cost($1) }
        let peerTok = synced.reduce(Int64(0)) { $0 + $1.totalTokens }
        let peerCost = synced.reduce(0.0) { $0 + cost($1) }

        func calibrate(_ group: [QuotaSamplePoint]) -> (tokPerPct: Double, costPerPct: Double)? {
            let readings = group.sorted { $0.timestamp < $1.timestamp }.map { ($0.timestamp, $0.usedPercent) }
            var span = 0.0, costUSD = 0.0
            var tokens: Int64 = 0
            QuotaHistory.measureBursts(readings, events: local[...], peers: remote[...]) { delta, measured in
                span += delta
                for e in measured {
                    tokens += e.totalTokens
                    costUSD += cost(e)
                }
            }
            guard span >= 5, tokens > 0, costUSD > 0 else { return nil }
            return (Double(tokens) / span, costUSD / span)
        }

        var chosen = activeGroup.flatMap(calibrate)
        let sameCycle = chosen != nil
        if chosen == nil {
            for group in groups.reversed() where group[0].resetsAt < reset.addingTimeInterval(-60) {
                if let prior = calibrate(group) {
                    chosen = prior
                    break
                }
            }
        }

        guard let slope = chosen else {
            return QuotaTokenEstimate.observedOnly(percent: totalPct, localTokens: localTok,
                                                   localCost: localCost, peerTokens: peerTok)
        }

        let estLocalPct = min(totalPct, max(0, localCost / slope.costPerPct))
        let estPeerPct = min(max(0, totalPct - estLocalPct), peerCost / slope.costPerPct)
        let estOtherPct = max(0, totalPct - estLocalPct - estPeerPct)
        let otherTok = Int64((estOtherPct * slope.tokPerPct).rounded())
        let otherCost = estOtherPct * slope.costPerPct
        let remTok = Int64((max(0, 100.0 - totalPct) * slope.tokPerPct).rounded())
        let recentCodexEvents = local.suffix(80)
        let rcTok = recentCodexEvents.reduce(Int64(0)) { $0 + $1.totalTokens }
        let rcCalls = recentCodexEvents.reduce(0) { $0 + max(1, $1.callCount) }
        let avgCodexTok = rcCalls >= 5
            ? min(1_500_000.0, max(30_000.0, Double(rcTok) / Double(rcCalls)))
            : 145_000.0
        let estTurns = remTok > 0 ? max(1, Int((Double(remTok) / avgCodexTok).rounded())) : 0

        return QuotaTokenEstimate(
            totalUsedPercent: totalPct,
            localUsedPercent: estLocalPct,
            syncedPeersUsedPercent: estPeerPct,
            otherUsedPercent: estOtherPct,
            localExactTokens: localTok,
            localExactCostUSD: localCost,
            syncedPeersExactTokens: peerTok,
            otherEstimatedTokens: otherTok,
            otherEstimatedCostUSD: otherCost,
            remainingEstimatedTokens: remTok,
            tokensPerPercent: Int64(slope.tokPerPct.rounded()),
            costPerPercentUSD: slope.costPerPct,
            isSameCycleCalibrated: sameCycle,
            estimatedRemainingTurns: estTurns
        )
    }

    private static let titleSecretRegex = try? NSRegularExpression(
        pattern: #"(sk-[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9]{12,}|github_pat_[A-Za-z0-9_]{16,}|eyJ[A-Za-z0-9_-]{8,}(?:\.[A-Za-z0-9_-]*)*|(?:token|secret|password|apikey|api_key)\s*[:=]\s*[A-Za-z0-9._-]{12,})"#,
        options: [.caseInsensitive]
    )

    /// Decode percent-encoded titles, strip markdown escapes, redact credential substrings, and collapse whitespace.
    static func cleanTitle(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.contains("%"), let decoded = t.removingPercentEncoding { t = decoded }
        if t.hasPrefix("file://") { t = String(t.dropFirst(7)) }
        let home = NSHomeDirectory()
        if t.hasPrefix(home) { t = "~" + t.dropFirst(home.count) }
        t = t.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\\#", with: "#")
            .replacingOccurrences(of: "\\*", with: "*")
            .replacingOccurrences(of: "\\[", with: "[")
            .replacingOccurrences(of: "\\_", with: "_")
        while t.hasPrefix("#") || t.hasPrefix(" ") {
            t.removeFirst()
        }
        if let rx = titleSecretRegex {
            let range = NSRange(location: 0, length: (t as NSString).length)
            t = rx.stringByReplacingMatches(in: t, range: range, withTemplate: "[已脱敏凭证]")
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Merge Local Scan + Synced Peer Devices (Deduplicated by provider:sessionId)

    func mergeWithPeers(
        localScan: ScanResult,
        localDeviceId: String,
        localDeviceName: String,
        peers: [DeviceSyncSnapshot],
        deviceAliases: [String: String] = [:]
    ) -> ScanResult {
        var byKey: [String: EnrichedSession] = [:]
        byKey.reserveCapacity(localScan.sessions.count + peers.reduce(0) { $0 + $1.sessions.count })

        let nowSync = Date()
        for var s in localScan.sessions {
            s.deviceId = localDeviceId
            s.deviceName = localDeviceName
            s.devicePlatform = "macOS"
            s.deviceSyncedAt = nowSync
            s.isLocalDevice = true
            byKey["\(s.parsed.provider):\(s.parsed.sessionId)"] = s
        }

        var peerMetas: [PeerDeviceMeta] = []
        var mergedRL = localScan.rateLimit
        var mergedAgyRL = localScan.agyRateLimit
        let includePartner = monitorPartnerQuota
        var mergedPartnerRL = includePartner ? localScan.agyPartnerRateLimit : nil

        func decodeSyncedRL(_ srl: SyncedRateLimit, limitName: String) -> RateLimitSnapshot {
            let pWin = RateLimitWindowInfo(
                usedPercent: srl.usedPercent,
                windowMinutes: srl.windowMinutes,
                resetsAt: srl.resetsAtEpoch.map { Date(timeIntervalSince1970: $0) },
                observedAt: srl.primaryObservedAtEpoch.map { Date(timeIntervalSince1970: $0) }
            )
            var sWin: RateLimitWindowInfo?
            if let sPct = srl.secondaryUsedPercent, let sMin = srl.secondaryWindowMinutes, sMin > 0 {
                sWin = RateLimitWindowInfo(
                    usedPercent: sPct,
                    windowMinutes: sMin,
                    resetsAt: srl.secondaryResetsAtEpoch.map { Date(timeIntervalSince1970: $0) },
                    observedAt: srl.secondaryObservedAtEpoch.map { Date(timeIntervalSince1970: $0) }
                )
            }
            return RateLimitSnapshot(
                observedAt: Date(timeIntervalSince1970: srl.observedAtEpoch),
                planType: srl.planType,
                limitName: limitName,
                primary: pWin,
                secondary: sWin
            )
        }

        for peer in peers where peer.deviceId != localDeviceId {
            let customAlias = deviceAliases[peer.deviceId]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let effectivePeerName = customAlias.isEmpty ? peer.deviceName : customAlias
            peerMetas.append(PeerDeviceMeta(
                deviceId: peer.deviceId,
                deviceName: effectivePeerName,
                rawDeviceName: peer.deviceName,
                platform: peer.platform,
                exportedAt: Date(timeIntervalSince1970: peer.exportedAtEpoch)
            ))
            // Adopt fresher global Codex rate limit if peer used Codex more recently
            if let prl = peer.rateLimit {
                let peerObs = Date(timeIntervalSince1970: prl.observedAtEpoch)
                if mergedRL == nil || peerObs > mergedRL!.observedAt {
                    if let quota = decodeSyncedRL(prl, limitName: "").currentCodexQuota {
                        mergedRL = quota
                    }
                }
            }
            // Adopt fresher global Gemini native rate limit from peer if newer
            if let parl = peer.agyRateLimit {
                let peerObs = Date(timeIntervalSince1970: parl.observedAtEpoch)
                if mergedAgyRL == nil || peerObs > mergedAgyRL!.observedAt {
                    mergedAgyRL = decodeSyncedRL(parl, limitName: "Gemini Models")
                }
            }
            // Adopt fresher global Claude & GPT rate limit from peer if newer
            if includePartner, let p3rl = peer.agyPartnerRateLimit {
                let peerObs = Date(timeIntervalSince1970: p3rl.observedAtEpoch)
                if mergedPartnerRL == nil || peerObs > mergedPartnerRL!.observedAt {
                    mergedPartnerRL = decodeSyncedRL(p3rl, limitName: "Claude and GPT models")
                }
            }

            for var ps in GistSyncService.toEnrichedSessions(peer: peer) {
                if ps.parsed.provider == "claude" && !monitorClaudeCode { continue }
                if ps.parsed.provider == "gemini-cli" && !monitorGeminiCLI { continue }
                ps.deviceName = effectivePeerName
                let key = "\(ps.parsed.provider):\(ps.parsed.sessionId)"
                if let existing = byKey[key] {
                    let existingCalls = existing.parsed.events.reduce(0) { $0 + max(1, $1.callCount) }
                    let peerCalls = ps.parsed.events.reduce(0) { $0 + max(1, $1.callCount) }
                    // Preserve precise local timestamps on ties. For two hourly
                    // summaries choose deterministically, independent of Gist order.
                    let preferPeer = !existing.isLocalDevice &&
                        (ps.parsed.fileMtime, ps.deviceId) > (existing.parsed.fileMtime, existing.deviceId)
                    if peerCalls > existingCalls || (peerCalls == existingCalls && preferPeer) {
                        byKey[key] = ps
                    }
                } else {
                    byKey[key] = ps
                }
            }
        }

        let mergedSessions = Array(byKey.values)

        enum PoolFilter { case agyGemini, agyPartner }

        func reconcileWithPeers(
            baseQE: QuotaTokenEstimate?,
            window pw: RateLimitWindowInfo?,
            pool: PoolFilter
        ) -> QuotaTokenEstimate? {
            guard !peerMetas.isEmpty, let pw,
                  let activeReset = pw.resetsAt, activeReset > nowSync else {
                return baseQE
            }
            let totalPct = pw.effectiveUsedPercent()
            let winSec = Double(max(60, pw.windowMinutes)) * 60
            let cycleStart = activeReset.addingTimeInterval(-winSec)

            var localCycleTok: Int64 = 0, peerCycleTok: Int64 = 0
            var localCycleCost = 0.0, peerCycleCost = 0.0
            for s in mergedSessions where s.parsed.provider == "antigravity" {
                for ev in s.parsed.events where ev.timestamp >= cycleStart && ev.timestamp < activeReset {
                    switch pool {
                    case .agyGemini: if Self.isAgyPartnerModel(ev.model) { continue }
                    case .agyPartner: if !Self.isAgyPartnerModel(ev.model) { continue }
                    }
                    let cost = pricing.estimate(
                        model: ev.model,
                        uncachedIn: ev.uncachedInput,
                        cacheRead: ev.cacheRead,
                        cacheWrite: ev.cacheWrite,
                        output: ev.output
                    ).cost
                    if s.isLocalDevice {
                        guard ev.timestamp <= nowSync else { continue }
                        localCycleTok += ev.totalTokens
                        localCycleCost += cost
                    } else {
                        peerCycleTok += ev.totalTokens
                        peerCycleCost += cost
                    }
                }
            }

            guard let baseQE, let cpp = baseQE.costPerPercentUSD,
                  let tpp = baseQE.tokensPerPercent, cpp > 0, tpp > 0 else {
                return QuotaTokenEstimate.observedOnly(percent: totalPct, localTokens: localCycleTok,
                                                       localCost: localCycleCost, peerTokens: peerCycleTok)
            }
            let locPct = min(totalPct, max(0, localCycleCost / cpp))
            let peerPct = min(max(0, totalPct - locPct), peerCycleCost / cpp)
            let remOtherPct = max(0, totalPct - locPct - peerPct)
            let remOtherTok = Int64((remOtherPct * Double(tpp)).rounded())
            let remAvailTok = Int64((max(0, 100.0 - totalPct) * Double(tpp)).rounded())
            var scaledTurns = baseQE.estimatedRemainingTurns
            if let prevRem = baseQE.remainingEstimatedTokens, prevRem > 0, let prevTurns = baseQE.estimatedRemainingTurns {
                scaledTurns = remAvailTok > 0 ? max(1, Int((Double(prevTurns) * Double(remAvailTok) / Double(prevRem)).rounded())) : 0
            }
            return QuotaTokenEstimate(
                totalUsedPercent: totalPct,
                localUsedPercent: locPct,
                syncedPeersUsedPercent: peerPct,
                otherUsedPercent: remOtherPct,
                localExactTokens: localCycleTok,
                localExactCostUSD: localCycleCost,
                syncedPeersExactTokens: peerCycleTok,
                otherEstimatedTokens: remOtherTok,
                otherEstimatedCostUSD: remOtherPct * cpp,
                remainingEstimatedTokens: remAvailTok,
                tokensPerPercent: tpp,
                costPerPercentUSD: cpp,
                isSameCycleCalibrated: baseQE.isSameCycleCalibrated,
                estimatedRemainingTurns: scaledTurns
            )
        }

        let updatedQE = peerMetas.isEmpty ? localScan.quotaEstimate : computeQuotaEstimate(
            codexFiles: localScan.sessions.filter { $0.parsed.provider == "codex" }.map(\.parsed),
            latestRL: mergedRL, mergedSessions: mergedSessions)
        let updatedAgyQE = reconcileWithPeers(baseQE: localScan.agyQuotaEstimate, window: mergedAgyRL?.primary, pool: .agyGemini)
        let updatedAgyWeeklyQE = reconcileWithPeers(baseQE: localScan.agyWeeklyQuotaEstimate, window: mergedAgyRL?.secondary, pool: .agyGemini)
        let updatedPartnerQE = includePartner ? reconcileWithPeers(baseQE: localScan.agyPartnerQuotaEstimate, window: mergedPartnerRL?.primary, pool: .agyPartner) : nil
        let updatedPartnerWeeklyQE = includePartner ? reconcileWithPeers(baseQE: localScan.agyPartnerWeeklyEstimate, window: mergedPartnerRL?.secondary, pool: .agyPartner) : nil

        let observations = localScan.quotaReadings + GistSyncService.peerReadings(for: peers.filter { $0.deviceId != localDeviceId })
        return ScanResult(
            sessions: mergedSessions,
            peerMetas: peerMetas,
            rateLimit: mergedRL,
            quotaEstimate: updatedQE,
            agyRateLimit: mergedAgyRL,
            agyQuotaEstimate: updatedAgyQE,
            agyWeeklyQuotaEstimate: updatedAgyWeeklyQE,
            agyPartnerRateLimit: mergedPartnerRL,
            agyPartnerQuotaEstimate: updatedPartnerQE,
            agyPartnerWeeklyEstimate: updatedPartnerWeeklyQE,
            elapsedMs: localScan.elapsedMs,
            quotaReadings: includePartner ? observations : observations.filter { $0.pool != .partner },
            statistics: localScan.statistics
        )
    }

    // MARK: Aggregate (pure, cheap)

    func stepSeries(for sessionId: String, provider: String, in scanResult: ScanResult) -> [SessionStepPoint] {
        guard let item = scanResult.sessions.first(where: {
            $0.parsed.provider == provider && $0.parsed.sessionId == sessionId
        }) else {
            return []
        }
        var prevContext: Int64 = 0
        return item.parsed.events.enumerated().map { idx, ev in
            let c = pricing.estimate(
                model: ev.model,
                uncachedIn: ev.uncachedInput,
                cacheRead: ev.cacheRead,
                cacheWrite: ev.cacheWrite,
                output: ev.output
            ).cost
            let delta = idx == 0 ? ev.contextSize : (ev.contextSize - prevContext)
            prevContext = ev.contextSize
            return SessionStepPoint(
                step: idx + 1,
                timestamp: ev.timestamp,
                model: ev.model,
                contextTokens: ev.contextSize,
                contextDelta: delta,
                uncachedInput: ev.uncachedInput,
                cacheRead: ev.cacheRead,
                cacheWrite: ev.cacheWrite,
                output: ev.output,
                reasoning: ev.reasoning,
                speed: ev.speed,
                costUSD: c
            )
        }
    }

    func sessionSpeedTotals(for sessionId: String, in scanResult: ScanResult, plan: String) -> SpeedTotals? {
        guard let item = scanResult.sessions.first(where: {
            $0.parsed.provider == "codex" && $0.parsed.sessionId == sessionId
        }) else {
            return nil
        }
        var totals = SpeedTotals()
        for ev in item.parsed.events {
            totals.add(ev, plan: plan)
        }
        return totals.calls > 0 ? totals : nil
    }

    func aggregate(
        _ scanResult: ScanResult,
        daysWindow: DaysWindow,
        providerFilter: ProviderFilter,
        deviceFilter: String = "all",
        projectFilter: String? = nil,
        branchFilter: String? = nil,
        dayFilter: Date? = nil,
        hourFilter: Int? = nil,
        modelFilter: String? = nil,
        hideAutomatedSessions: Bool = false,
        search: String
    ) -> DashboardSnapshot {
        let t0 = CFAbsoluteTimeGetCurrent()
        let now = Date()
        let cal = Formatters.calendarUTC8
        let todayStart = cal.startOfDay(for: now)
        let d7Cutoff = cal.date(byAdding: .day, value: -6, to: todayStart)!
        let d30Cutoff = cal.date(byAdding: .day, value: -29, to: todayStart)!
        let windowCutoff: Date? = daysWindow.rawValue > 0
            ? cal.date(byAdding: .day, value: -(daysWindow.rawValue - 1), to: todayStart)
            : nil
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var summary = UsageBucket(), todayB = UsageBucket(), d7 = UsageBucket(), d30 = UsageBucket()
        var codexB = UsageBucket(), agyB = UsageBucket(), claudeB = UsageBucket(), geminiCLIB = UsageBucket()
        var codexSessions = 0, agySessions = 0, claudeSessions = 0, geminiCLISessions = 0
        var byDay: [Date: DailyPoint] = [:]
        var hourly = (0..<24).map { HourBin(hour: $0) }
        var todayHourly = (0..<24).map { HourBin(hour: $0) }
        var byModel: [String: (prov: String, model: String, bucket: UsageBucket)] = [:]
        var byTodayModel: [String: (prov: String, model: String, bucket: UsageBucket)] = [:]
        var byProject: [String: (path: String, provs: Set<String>, sessions: Int, codex: Int64, provTok: [String: Int64], lastUpd: Date, bucket: UsageBucket)] = [:]
        var byTodayProject: [String: (path: String, provs: Set<String>, sessions: Set<String>, codex: Int64, provTok: [String: Int64], lastUpd: Date, bucket: UsageBucket)] = [:]
        var byDevice: [String: (name: String, rawName: String, platform: String, isLocal: Bool, sessions: Int, tokens: Int64, lastUpd: Date, syncedAt: Date)] = [:]
        for pm in scanResult.peerMetas {
            byDevice[pm.deviceId] = (pm.deviceName, pm.rawDeviceName, pm.platform, false, 0, 0, pm.exportedAt, pm.exportedAt)
        }
        let targetDay: Date? = dayFilter.map { cal.startOfDay(for: $0) }
        var sessionRows: [SessionRow] = []
        var automatedCount = 0
        var firstDataDay: Date?
        let oldestNeeded = windowCutoff.map { min($0, d30Cutoff) }
        var rates: [String: ModelRate] = [:]

        func addProviderTokens(_ prov: String, _ amount: Int64, to bin: inout HourBin) {
            switch prov {
            case "codex": bin.codexTokens += amount
            case "claude": bin.claudeTokens += amount
            case "gemini-cli": bin.geminiCLITokens += amount
            default: bin.agyTokens += amount
            }
        }

        func addProviderTokens(_ prov: String, _ amount: Int64, to dp: inout DailyPoint) {
            switch prov {
            case "codex": dp.codexTokens += amount
            case "claude": dp.claudeTokens += amount
            case "gemini-cli": dp.geminiCLITokens += amount
            default: dp.agyTokens += amount
            }
        }

        for item in scanResult.sessions {
            let prov = item.parsed.provider
            if !q.isEmpty {
                let hit = item.project.lowercased().contains(q)
                    || item.projectPath.lowercased().contains(q)
                    || item.title.lowercased().contains(q)
                    || item.deviceName.lowercased().contains(q)
                    || item.gitBranch.lowercased().contains(q)
                    || item.parsed.sessionId.lowercased().contains(q)
                    || item.effectiveTag.lowercased().contains(q)
                    || prov.lowercased().contains(q)
                    || item.parsed.defaultModel.lowercased().contains(q)
                    || item.parsed.events.contains(where: { $0.model.lowercased().contains(q) })
                if !hit { continue }
            }
            if item.parsed.events.isEmpty { continue }

            var windowTokensForDevice: Int64 = 0
            var latestInWindow: Date?
            for ev in item.parsed.events {
                if let c = windowCutoff, ev.timestamp < c { continue }
                windowTokensForDevice += ev.totalTokens
                if latestInWindow == nil || ev.timestamp > latestInWindow! { latestInWindow = ev.timestamp }
            }
            let hasEventInWindow = windowTokensForDevice > 0

            // Track device counts under active time window & providerFilter (ignoring deviceFilter so sidebar device rows stay stable)
            if hasEventInWindow && (providerFilter == .all || prov == providerFilter.rawValue) {
                var de = byDevice[item.deviceId] ?? (item.deviceName, item.deviceName, item.devicePlatform, item.isLocalDevice, 0, 0, latestInWindow ?? item.parsed.fileMtime, item.deviceSyncedAt)
                de.sessions += 1
                de.tokens += windowTokensForDevice
                if let lw = latestInWindow, lw > de.lastUpd { de.lastUpd = lw }
                if item.deviceSyncedAt > de.syncedAt { de.syncedAt = item.deviceSyncedAt }
                byDevice[item.deviceId] = de
            }

            if deviceFilter != "all" && item.deviceId != deviceFilter { continue }

            // Count sessions per provider within the active time window, search & deviceFilter (ignoring providerFilter so sidebar source counts stay stable)
            if hasEventInWindow {
                switch prov {
                case "codex": codexSessions += 1
                case "claude": claudeSessions += 1
                case "gemini-cli": geminiCLISessions += 1
                default: agySessions += 1
                }
            }

            if providerFilter != .all && prov != providerFilter.rawValue { continue }

            var sb = UsageBucket()
            var drillFilteredSB = UsageBucket()
            var modelTok: [String: Int64] = [:]
            var peak: Int64 = 0
            var last: Date?
            let hasSubDrill = (targetDay != nil || hourFilter != nil || (modelFilter != nil && !modelFilter!.isEmpty))

            for ev in item.parsed.events {
                if let c = oldestNeeded, ev.timestamp < c { continue }
                // calendarUTC8 is a fixed offset (no DST). Derive day and hour from one delta.
                let seconds = ev.timestamp.timeIntervalSince(todayStart)
                let dayOffset = floor(seconds / 86_400) * 86_400
                let day = todayStart.addingTimeInterval(dayOffset)
                let hr = min(23, max(0, Int((seconds - dayOffset) / 3600)))
                let rate: ModelRate
                if let cached = rates[ev.model] {
                    rate = cached
                } else {
                    rate = pricing.rate(for: ev.model)
                    rates[ev.model] = rate
                }
                let (cost, savings) = rate.estimate(uncachedIn: ev.uncachedInput, cacheRead: ev.cacheRead,
                                                    cacheWrite: ev.cacheWrite, output: ev.output)
                if day == todayStart {
                    todayB.add(ev, cost: cost, savings: savings)
                    todayHourly[hr].bucket.add(ev, cost: cost, savings: savings)
                    addProviderTokens(prov, ev.totalTokens, to: &todayHourly[hr])

                    let tmk = "\(prov)|\(ev.model)"
                    var tme = byTodayModel[tmk] ?? (prov, ev.model, UsageBucket())
                    tme.bucket.add(ev, cost: cost, savings: savings)
                    byTodayModel[tmk] = tme

                    var tpe = byTodayProject[item.project] ?? (item.projectPath, [], [], 0, [:], .distantPast, UsageBucket())
                    if tpe.path.isEmpty { tpe.path = item.projectPath }
                    tpe.provs.insert(prov)
                    tpe.sessions.insert("\(prov):\(item.parsed.sessionId)")
                    if prov == "codex" { tpe.codex += ev.totalTokens }
                    tpe.provTok[prov, default: 0] += ev.totalTokens
                    if ev.timestamp > tpe.lastUpd { tpe.lastUpd = ev.timestamp }
                    tpe.bucket.add(ev, cost: cost, savings: savings)
                    byTodayProject[item.project] = tpe
                }
                if day >= d7Cutoff { d7.add(ev, cost: cost, savings: savings) }
                if day >= d30Cutoff { d30.add(ev, cost: cost, savings: savings) }
                if let c = windowCutoff, day < c { continue }

                if firstDataDay == nil || day < firstDataDay! { firstDataDay = day }
                summary.add(ev, cost: cost, savings: savings)
                switch prov {
                case "codex": codexB.add(ev, cost: cost, savings: savings)
                case "claude": claudeB.add(ev, cost: cost, savings: savings)
                case "gemini-cli": geminiCLIB.add(ev, cost: cost, savings: savings)
                default: agyB.add(ev, cost: cost, savings: savings)
                }

                var dp = byDay[day] ?? DailyPoint(date: day, dateString: Formatters.dayFormatter.string(from: day))
                dp.bucket.add(ev, cost: cost, savings: savings)
                addProviderTokens(prov, ev.totalTokens, to: &dp)
                byDay[day] = dp

                hourly[hr].bucket.add(ev, cost: cost, savings: savings)
                addProviderTokens(prov, ev.totalTokens, to: &hourly[hr])

                let mk = "\(prov)|\(ev.model)"
                var me = byModel[mk] ?? (prov, ev.model, UsageBucket())
                me.bucket.add(ev, cost: cost, savings: savings)
                byModel[mk] = me

                var pe = byProject[item.project] ?? (item.projectPath, [], 0, 0, [:], .distantPast, UsageBucket())
                if pe.path.isEmpty { pe.path = item.projectPath }
                pe.provs.insert(prov)
                if prov == "codex" { pe.codex += ev.totalTokens }
                pe.provTok[prov, default: 0] += ev.totalTokens
                if ev.timestamp > pe.lastUpd { pe.lastUpd = ev.timestamp }
                pe.bucket.add(ev, cost: cost, savings: savings)
                byProject[item.project] = pe

                sb.add(ev, cost: cost, savings: savings)
                if hasSubDrill {
                    let okDay = (targetDay == nil || day == targetDay!)
                    let okHour = (hourFilter == nil || hr == hourFilter!)
                    let okMod = (modelFilter == nil || modelFilter!.isEmpty || ev.model == modelFilter!)
                    if okDay && okHour && okMod {
                        drillFilteredSB.add(ev, cost: cost, savings: savings)
                    }
                }
                modelTok[ev.model, default: 0] += ev.totalTokens
                peak = max(peak, ev.contextSize)
                if last == nil || ev.timestamp > last! { last = ev.timestamp }
            }

            if sb.calls > 0 {
                byProject[item.project]?.sessions += 1
                let matchesProject = (projectFilter == nil || projectFilter!.isEmpty || item.project == projectFilter!)
                let matchesBranch = (branchFilter == nil || branchFilter!.isEmpty || item.gitBranch == branchFilter!)
                let matchesSubDrill = (!hasSubDrill || drillFilteredSB.calls > 0)
                if matchesProject && matchesBranch && matchesSubDrill {
                    let rowBucket = hasSubDrill ? drillFilteredSB : sb
                    let mainModel = modelTok.max(by: { $0.value < $1.value })?.key ?? item.parsed.defaultModel
                    let isAuto = Self.isAutomatedSession(isSubagent: item.isSubagent, project: item.project, title: item.title, model: mainModel)
                    if isAuto { automatedCount += 1 }
                    if !hideAutomatedSessions || !isAuto {
                        sessionRows.append(SessionRow(
                            sessionId: item.parsed.sessionId, provider: prov, sourceTag: item.effectiveTag,
                            title: item.title, project: item.project, projectPath: item.projectPath,
                            gitBranch: item.gitBranch, primaryModel: mainModel, isSubagent: item.isSubagent,
                            isAutomated: isAuto,
                            peakContextTokens: peak, contextWindow: item.parsed.contextWindow,
                            updatedAt: last ?? item.parsed.fileMtime,
                            deviceId: item.deviceId, deviceName: item.deviceName, isLocalDevice: item.isLocalDevice,
                            bucket: rowBucket
                        ))
                    }
                }
            }
        }

        // Daily series: always guarantee at least 7 days span on multi-day windows so 1-2 active days never stretch into a giant wide block
        var daily: [DailyPoint] = []
        if let first = firstDataDay {
            var start = first
            if let c = windowCutoff, daysWindow.rawValue <= 7 {
                start = c
            } else if daysWindow != .d1 {
                let minSpanStart = cal.date(byAdding: .day, value: -6, to: todayStart)!
                if start > minSpanStart { start = minSpanStart }
            }
            var cur = start
            while cur <= todayStart {
                daily.append(byDay[cur] ?? DailyPoint(date: cur, dateString: Formatters.dayFormatter.string(from: cur)))
                cur = cal.date(byAdding: .day, value: 1, to: cur)!
            }
        }

        let projects = byProject.map {
            ProjectRow(project: $0.key, projectPath: $0.value.path, providers: $0.value.provs.sorted(by: >),
                       sessionCount: $0.value.sessions, codexTokens: $0.value.codex,
                       providerTokens: $0.value.provTok, lastUpdated: $0.value.lastUpd, bucket: $0.value.bucket)
        }.sorted { $0.totalTokens > $1.totalTokens }
        let todayProjects = byTodayProject.map {
            ProjectRow(project: $0.key, projectPath: $0.value.path, providers: $0.value.provs.sorted(by: >),
                       sessionCount: $0.value.sessions.count, codexTokens: $0.value.codex,
                       providerTokens: $0.value.provTok, lastUpdated: $0.value.lastUpd, bucket: $0.value.bucket)
        }.sorted { $0.totalTokens > $1.totalTokens }
        let models = byModel.values.map { ModelRow(provider: $0.prov, model: $0.model, bucket: $0.bucket) }
            .sorted { $0.totalTokens > $1.totalTokens }
        let todayModels = byTodayModel.values.map { ModelRow(provider: $0.prov, model: $0.model, bucket: $0.bucket) }
            .sorted { $0.totalTokens > $1.totalTokens }
        sessionRows.sort { $0.updatedAt > $1.updatedAt }

        let devices = byDevice.map { (did, v) in
            DeviceSummaryItem(
                deviceId: did,
                deviceName: v.name,
                rawDeviceName: v.rawName,
                platform: v.platform,
                isLocal: v.isLocal,
                sessionCount: v.sessions,
                totalTokens: v.tokens,
                lastUpdated: v.lastUpd,
                lastSyncedAt: v.syncedAt
            )
        }.sorted {
            if $0.isLocal != $1.isLocal { return $0.isLocal }
            return $0.totalTokens > $1.totalTokens
        }

        return DashboardSnapshot(
            generatedAt: now,
            elapsedMs: scanResult.elapsedMs + (CFAbsoluteTimeGetCurrent() - t0) * 1000.0,
            matchedSessions: sessionRows.count,
            summary: summary, today: todayB, last7Days: d7, last30Days: d30,
            codexBucket: codexB, agyBucket: agyB, claudeBucket: claudeB, geminiCLIBucket: geminiCLIB,
            codexSessionCount: codexSessions, agySessionCount: agySessions,
            claudeSessionCount: claudeSessions, geminiCLISessionCount: geminiCLISessions,
            devices: devices,
            rateLimit: scanResult.rateLimit,
            quotaEstimate: scanResult.quotaEstimate,
            agyRateLimit: scanResult.agyRateLimit,
            agyQuotaEstimate: scanResult.agyQuotaEstimate,
            agyWeeklyQuotaEstimate: scanResult.agyWeeklyQuotaEstimate,
            agyPartnerRateLimit: scanResult.agyPartnerRateLimit,
            agyPartnerQuotaEstimate: scanResult.agyPartnerQuotaEstimate,
            agyPartnerWeeklyEstimate: scanResult.agyPartnerWeeklyEstimate,
            dailySeries: daily, hourly: hourly, todayHourly: todayHourly,
            projects: projects, todayProjects: todayProjects,
            models: models, todayModels: todayModels, sessions: sessionRows,
            automatedSessionCount: automatedCount
        )
    }
}
