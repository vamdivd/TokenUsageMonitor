import Foundation
import Security

// MARK: - Owner-Only Credential Store (0700 dir / 0600 file, backup-excluded)
// Avoids repeated macOS Keychain password prompts across ad-hoc-signed rebuilds & updates.

enum LocalTokenStore {
    private static let legacyService = "com.growthos.token-usage-monitor.gist"
    private static let legacyAccount = "github_pat"

    private static var appSupportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("TokenUsageMonitor", isDirectory: true)
    }

    private static var credentialFileURL: URL {
        appSupportDir.appendingPathComponent(".gist-credentials.json")
    }

    static func loadToken() -> String {
        let url = credentialFileURL
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tok = obj["token"] as? String else {
            return ""
        }
        return tok.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func saveToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let fm = FileManager.default
        var dirURL = appSupportDir
        let fileURL = credentialFileURL

        if trimmed.isEmpty {
            try? fm.removeItem(at: fileURL)
            return
        }

        try? fm.createDirectory(
            at: dirURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        var dirRes = URLResourceValues()
        dirRes.isExcludedFromBackup = true
        try? dirURL.setResourceValues(dirRes)

        guard let body = try? JSONSerialization.data(withJSONObject: ["token": trimmed], options: []) else {
            return
        }
        try? body.write(to: fileURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)

        var fileRes = fileURL
        var resValues = URLResourceValues()
        resValues.isExcludedFromBackup = true
        try? fileRes.setResourceValues(resValues)
    }

    /// Only invoked when the user explicitly clicks the one-time migration button in Settings.
    static func migrateAndDeleteLegacyKeychainItem() -> String? {
        let readQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyService,
            kSecAttrAccount as String: legacyAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(readQuery as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        let clean = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        saveToken(clean)

        let delQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyService,
            kSecAttrAccount as String: legacyAccount
        ]
        SecItemDelete(delQuery as CFDictionary)
        return clean
    }
}

// MARK: - Gist Sync Service

enum GistSyncError: LocalizedError {
    case missingToken
    case missingGistId
    case missingGistScope
    case notPrivate
    case incompletePeer
    case invalidPartnerPreference
    case invalidResponse(Int, String)
    case malformedPayload

    var errorDescription: String? {
        switch self {
        case .missingToken:
            return "未检测到有效的 GitHub Token，请先在网页点击 Generate token 并复制"
        case .missingGistId:
            return "未绑定同步 Gist"
        case .notPrivate:
            return "无法确认这是私密同步账本，已停止上传。"
        case .incompletePeer:
            return "远端设备数据不完整，已保留上次同步结果。请稍后重试。"
        case .invalidPartnerPreference:
            return "无法确认 Claude & GPT 额度开关，已保留本机设置。请稍后再同步。"
        case .missingGistScope:
            return "该 Token 未勾选 gist 权限，请点击「去 GitHub 一键生成」重新生成"
        case .invalidResponse(let code, let detail):
            if code == 401 { return "GitHub Token 无效或已过期 (401)" }
            if code == 403 { return "权限不足或触发限流，请确认勾选了 gist 权限 (403)" }
            if code == 404 { return "未找到同步 Gist，请重新连接自动匹配 (404)" }
            return "GitHub API 错误 (\(code)): \(detail)"
        case .malformedPayload:
            return "解析 GitHub 返回数据失败"
        }
    }
}

final class GistSyncService: @unchecked Sendable {
    static let filePrefix = "token-usage-device-"
    static let deviceDirectoryFilename = "02-device-directory.json"
    static let partnerPreferenceFilename = "03-antigravity-partner-quota.json"
    static let gistDescriptionMarker = "Token Usage Monitor"
    static let schemaVersion = 1
    static let tokenCreationURL = URL(
        string: "https://github.com/settings/tokens/new?description=TokenUsageMonitor%20Sync&scopes=gist"
    )!

    /// Strictly match modern prefixed GitHub PATs (`ghp_`, `github_pat_`, `gho_`, `ghu_`) for automatic clipboard pickup.
    static func extractPrefixedGitHubToken(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.range(
            of: #"^(gh[pousr]_[A-Za-z0-9_]{20,255}|github_pat_[A-Za-z0-9_]{20,255})$"#,
            options: .regularExpression
        ) != nil else {
            return nil
        }
        return s
    }

    private static var peersCacheDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("TokenUsageMonitor/gist-peers", isDirectory: true)
    }

    static func defaultDeviceId() -> String {
        let d = UserDefaults.standard
        if let saved = d.string(forKey: "syncDeviceId"), !saved.isEmpty {
            return saved
        }
        let raw = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let short = String(raw.prefix(8))
        d.set(short, forKey: "syncDeviceId")
        return short
    }

    static func defaultDeviceName() -> String {
        let d = UserDefaults.standard
        if let saved = d.string(forKey: "syncDeviceName"), !saved.trimmingCharacters(in: .whitespaces).isEmpty {
            return saved
        }
        let host = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let cleaned = host.replacingOccurrences(of: ".local", with: "")
        d.set(cleaned, forKey: "syncDeviceName")
        return cleaned
    }

    /// Extract clean Gist hex/alphanumeric ID even if the user pasted a full https://gist.github.com/... URL.
    static func normalizeGistId(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        if let url = URL(string: s), url.host != nil {
            let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            if let last = parts.last { s = last }
        } else if s.contains("/") {
            if let last = s.split(separator: "/").last { s = String(last) }
        }
        if let qIdx = s.firstIndex(of: "?") { s = String(s[..<qIdx]) }
        if let hIdx = s.firstIndex(of: "#") { s = String(s[..<hIdx]) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func sanitizeDeviceId(_ raw: String) -> String {
        let allowed = raw.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        return allowed.isEmpty ? "mac" : String(allowed.prefix(24))
    }

    static func gistFilename(for deviceId: String) -> String {
        "\(filePrefix)\(sanitizeDeviceId(deviceId)).json"
    }

    /// Redact any accidental credential-like substrings or URL query params in session titles before cloud sync.
    private static func redactTitle(_ title: String) -> String {
        var s = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = try? NSRegularExpression(pattern: #"(sk-[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9]{12,}|github_pat_[A-Za-z0-9_]{16,}|eyJ[A-Za-z0-9_-]{15,}\.[A-Za-z0-9_-]{10,})"#) {
            let range = NSRange(location: 0, length: (s as NSString).length)
            s = r.stringByReplacingMatches(in: s, range: range, withTemplate: "***")
        }
        if let r = try? NSRegularExpression(pattern: #"(\?[^\s#]+)"#) {
            let range = NSRange(location: 0, length: (s as NSString).length)
            s = r.stringByReplacingMatches(in: s, range: range, withTemplate: "")
        }
        return String(s.prefix(64))
    }

    // MARK: Build Compact Desensitized Snapshot (~25KB for 70+ sessions)

    static func buildLocalSnapshot(
        from localScan: ScanResult,
        deviceId: String,
        deviceName: String,
        monitorPartnerQuota: Bool = PartnerQuotaPreference.enabled
    ) -> DeviceSyncSnapshot {
        var syncedSessions: [SyncedSessionSummary] = []
        syncedSessions.reserveCapacity(localScan.sessions.count)

        struct BucketKey: Hashable {
            let hourEpoch: Int64
            let model: String
            let speed: String?
        }
        struct BucketAcc {
            var calls = 0
            var uncached: Int64 = 0
            var cRead: Int64 = 0
            var cWrite: Int64 = 0
            var out: Int64 = 0
            var rsn: Int64 = 0
        }

        for s in localScan.sessions where s.isLocalDevice && !s.parsed.events.isEmpty {
            var map: [BucketKey: BucketAcc] = [:]
            var peak: Int64 = 0
            var lastDate = s.parsed.fileMtime

            for ev in s.parsed.events {
                let hEpoch = Int64(floor(ev.timestamp.timeIntervalSince1970 / 3600.0)) * 3600
                let k = BucketKey(hourEpoch: hEpoch, model: ev.model, speed: ev.speed?.rawValue)
                var acc = map[k] ?? BucketAcc()
                acc.calls += max(1, ev.callCount)
                acc.uncached += ev.uncachedInput
                acc.cRead += ev.cacheRead
                acc.cWrite += ev.cacheWrite
                acc.out += ev.output
                acc.rsn += ev.reasoning
                map[k] = acc
                if ev.contextSize > peak { peak = ev.contextSize }
                if ev.timestamp > lastDate { lastDate = ev.timestamp }
            }

            let buckets = map.keys.sorted {
                ($0.hourEpoch, $0.model, $0.speed ?? "") < ($1.hourEpoch, $1.model, $1.speed ?? "")
            }.map { k -> SyncedHourBucket in
                let a = map[k]!
                return SyncedHourBucket(
                    hourEpoch: k.hourEpoch,
                    model: k.model,
                    calls: a.calls,
                    uncachedInput: a.uncached,
                    cacheRead: a.cRead,
                    cacheWrite: a.cWrite,
                    output: a.out,
                    reasoning: a.rsn, speed: k.speed
                )
            }

            // Ensure projectPath never leaks local macOS username
            var safePath = s.projectPath
            let home = NSHomeDirectory()
            if safePath.hasPrefix(home) {
                safePath = "~" + String(safePath.dropFirst(home.count))
            } else if safePath.hasPrefix("/Users/") {
                let parts = safePath.split(separator: "/")
                if parts.count >= 2 {
                    safePath = "~/" + parts.dropFirst(2).joined(separator: "/")
                }
            }

            syncedSessions.append(SyncedSessionSummary(
                provider: s.parsed.provider,
                sourceTag: s.effectiveTag,
                sessionId: s.parsed.sessionId,
                title: redactTitle(s.title),
                project: s.project,
                projectPath: safePath,
                gitBranch: s.gitBranch,
                isSubagent: s.isSubagent,
                peakContextTokens: peak,
                contextWindow: s.parsed.contextWindow,
                updatedAtEpoch: lastDate.timeIntervalSince1970,
                hourlyBuckets: buckets
            ))
        }

        func encodeSyncedRL(_ rl: RateLimitSnapshot?) -> SyncedRateLimit? {
            guard let rl, let pw = rl.primary else { return nil }
            return SyncedRateLimit(
                observedAtEpoch: rl.observedAt.timeIntervalSince1970,
                planType: rl.planType,
                usedPercent: pw.usedPercent,
                windowMinutes: pw.windowMinutes,
                resetsAtEpoch: pw.resetsAt?.timeIntervalSince1970,
                secondaryUsedPercent: rl.secondary?.usedPercent,
                secondaryWindowMinutes: rl.secondary?.windowMinutes,
                secondaryResetsAtEpoch: rl.secondary?.resetsAt?.timeIntervalSince1970,
                primaryObservedAtEpoch: pw.observedAt?.timeIntervalSince1970,
                secondaryObservedAtEpoch: rl.secondary?.observedAt?.timeIntervalSince1970
            )
        }

        return DeviceSyncSnapshot(
            schemaVersion: schemaVersion,
            deviceId: deviceId,
            deviceName: deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Mac" : deviceName,
            platform: "macOS",
            exportedAtEpoch: Date().timeIntervalSince1970,
            rateLimit: encodeSyncedRL(localScan.rateLimit?.currentCodexQuota),
            agyRateLimit: encodeSyncedRL(localScan.agyRateLimit),
            agyPartnerRateLimit: monitorPartnerQuota ? encodeSyncedRL(localScan.agyPartnerRateLimit) : nil,
            sessions: syncedSessions
        )
    }

    // MARK: Convert Cached Peer Snapshots -> EnrichedSessions

    static func loadCachedPeers(excludingDeviceId localId: String) -> [DeviceSyncSnapshot] {
        let dir = peersCacheDir
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        let decoder = JSONDecoder()
        var out: [DeviceSyncSnapshot] = []
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let snap = try? decoder.decode(DeviceSyncSnapshot.self, from: data),
                  snap.deviceId != localId else { continue }
            out.append(snap)
        }
        return out.sorted { $0.deviceName < $1.deviceName }
    }

    // Keep previously received quota observations locally. The Gist schema and payload
    // remain unchanged. Only currently connected devices contribute to the history.
    private static func readingsURL(for peer: DeviceSyncSnapshot) -> URL {
        peersCacheDir.appendingPathComponent(sanitizeDeviceId(peer.deviceId) + ".readings")
    }

    static func peerReadings(for peers: [DeviceSyncSnapshot]) -> [QuotaReading] {
        let cutoff = Date().addingTimeInterval(-180 * 86400)
        var readings: [QuotaReading] = []
        for peer in peers {
            if let data = try? Data(contentsOf: readingsURL(for: peer)),
               let history = try? JSONDecoder().decode([QuotaReading].self, from: data) {
                readings.append(contentsOf: history)
            }
            let pools: [(QuotaPool, SyncedRateLimit?)] = [
                (.codex, peer.rateLimit), (.gemini, peer.agyRateLimit), (.partner, peer.agyPartnerRateLimit)
            ]
            for (pool, rate) in pools {
                guard let rate else { continue }
                let windows: [(Int?, Double?, Double?, Double?)] = [
                    (rate.windowMinutes, rate.usedPercent, rate.resetsAtEpoch, rate.primaryObservedAtEpoch),
                    (rate.secondaryWindowMinutes, rate.secondaryUsedPercent, rate.secondaryResetsAtEpoch, rate.secondaryObservedAtEpoch)
                ]
                for (minutes, percent, reset, observed) in windows {
                    guard let minutes, let period = QuotaPeriod(rawValue: minutes),
                          let percent, (0...100).contains(percent), let reset else { continue }
                    readings.append(QuotaReading(pool: pool, period: period, plan: rate.planType,
                        timestamp: Date(timeIntervalSince1970: observed ?? rate.observedAtEpoch),
                        reset: Date(timeIntervalSince1970: reset), percent: percent, remote: true))
                }
            }
        }
        return Array(Set(readings.filter { $0.timestamp >= cutoff }))
    }

    static func saveCachedPeers(_ peers: [DeviceSyncSnapshot], excludingDeviceId localId: String,
                                monitorPartnerQuota: Bool = PartnerQuotaPreference.enabled) {
        let fm = FileManager.default
        let dir = peersCacheDir
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        var retained: Set<String> = []
        for var peer in peers where peer.deviceId != localId {
            // Keep archived observations, but do not append a new disabled pool reading.
            if !monitorPartnerQuota { peer.agyPartnerRateLimit = nil }
            let safe = sanitizeDeviceId(peer.deviceId)
            let url = dir.appendingPathComponent("\(safe).json")
            let historyURL = readingsURL(for: peer)
            retained.formUnion([url.lastPathComponent, historyURL.lastPathComponent])
            let points = peerReadings(for: [peer]).sorted { $0.timestamp < $1.timestamp }.suffix(40_000)
            if let data = try? encoder.encode(Array(points)) {
                try? data.write(to: historyURL, options: .atomic)
            }
            if let data = try? encoder.encode(peer) {
                try? data.write(to: url, options: .atomic)
            }
        }
        if let existing = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in existing where ["json", "readings"].contains(f.pathExtension) && !retained.contains(f.lastPathComponent) {
                try? fm.removeItem(at: f)
            }
        }
    }

    static func clearCachedPeers() {
        try? FileManager.default.removeItem(at: peersCacheDir)
    }

    static func toEnrichedSessions(peer: DeviceSyncSnapshot) -> [EnrichedSession] {
        peer.sessions.compactMap { s -> EnrichedSession? in
            if s.hourlyBuckets.isEmpty { return nil }
            let maxAvgIdx = s.hourlyBuckets.enumerated().max(by: { a, b in
                let aAvg = (a.element.uncachedInput + a.element.cacheRead + a.element.cacheWrite + a.element.output) / Int64(max(1, a.element.calls))
                let bAvg = (b.element.uncachedInput + b.element.cacheRead + b.element.cacheWrite + b.element.output) / Int64(max(1, b.element.calls))
                return aAvg < bAvg
            })?.offset ?? 0

            let events = s.hourlyBuckets.enumerated().map { idx, b -> UsageEvent in
                let tIn = b.uncachedInput + b.cacheRead + b.cacheWrite
                let callCnt = Int64(max(1, b.calls))
                let avgStepCtx = (tIn + b.output) / callCnt
                let ctx = (idx == maxAvgIdx && s.peakContextTokens > 0)
                    ? max(avgStepCtx, s.peakContextTokens)
                    : avgStepCtx
                return UsageEvent(
                    timestamp: Date(timeIntervalSince1970: TimeInterval(b.hourEpoch) + 1800),
                    model: b.model,
                    uncachedInput: b.uncachedInput,
                    cacheRead: b.cacheRead,
                    cacheWrite: b.cacheWrite,
                    output: b.output,
                    reasoning: b.reasoning,
                    contextSize: ctx,
                    callCount: max(1, b.calls), speed: b.speed.flatMap(CodexSpeed.init(rawValue:))
                )
            }
            let upd = Date(timeIntervalSince1970: s.updatedAtEpoch)
            let parsed = ParsedSessionFile(
                provider: s.provider,
                sourceTag: s.sourceTag,
                sessionId: s.sessionId,
                filePath: "gist://\(peer.deviceId)/\(s.sessionId)",
                fileMtime: upd,
                cwd: s.projectPath,
                gitBranch: s.gitBranch,
                firstUserSnippet: "",
                defaultModel: events.last?.model ?? "unknown",
                contextWindow: s.contextWindow,
                rateLimit: nil,
                quotaSamples: [],
                events: events
            )
            return EnrichedSession(
                parsed: parsed,
                effectiveTag: s.sourceTag,
                title: s.title,
                project: s.project,
                projectPath: s.projectPath,
                gitBranch: s.gitBranch,
                isSubagent: s.isSubagent,
                deviceId: peer.deviceId,
                deviceName: peer.deviceName,
                devicePlatform: peer.platform,
                deviceSyncedAt: Date(timeIntervalSince1970: peer.exportedAtEpoch),
                isLocalDevice: false
            )
        }
    }

    // MARK: GitHub Gist REST API

    /// One-stop setup: verify token, check `gist` scope, auto-discover existing sync Gist on this GitHub account (or create one if first device), and sync immediately.
    static func connectAndAutoSetup(
        token: String,
        preferredGistId: String = "",
        localSnapshot: DeviceSyncSnapshot
    ) async throws -> (username: String, gistId: String, peers: [DeviceSyncSnapshot], createdNew: Bool,
                       partnerChange: PartnerQuotaChange?) {
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else { throw GistSyncError.missingToken }

        // 1. Verify user & check OAuth scopes header
        let userReq = makeRequest(url: URL(string: "https://api.github.com/user")!, method: "GET", token: cleanToken)
        let (uData, uResp) = try await URLSession.shared.data(for: userReq)
        let uHttp = uResp as? HTTPURLResponse
        let uCode = uHttp?.statusCode ?? 0
        guard (200..<300).contains(uCode) else {
            throw GistSyncError.invalidResponse(uCode, extractErrorMessage(uData))
        }
        if let scopesHeader = uHttp?.value(forHTTPHeaderField: "X-OAuth-Scopes") {
            let scopes = scopesHeader.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            if !scopes.contains("gist") {
                throw GistSyncError.missingGistScope
            }
        }
        let uObj = (try? JSONSerialization.jsonObject(with: uData) as? [String: Any]) ?? [:]
        let username = (uObj["login"] as? String) ?? "GitHub 用户"

        // 2. If user explicitly supplied a Gist ID, use it; otherwise scan user's Gists to auto-discover existing sync Gist
        var targetGistId = normalizeGistId(preferredGistId)
        if targetGistId.isEmpty {
            targetGistId = try await discoverExistingSyncGist(token: cleanToken) ?? ""
        }

        // 3. Reuse discovered Gist or create a fresh secret Gist
        if !targetGistId.isEmpty {
            let result = try await syncWithGistAndReadManifest(token: cleanToken, gistId: targetGistId,
                localSnapshot: localSnapshot, partnerChange: PartnerQuotaPreference.change(for: targetGistId))
            return (username, targetGistId, result.peers, false, result.partnerChange)
        } else {
            let change = PartnerQuotaPreference.change(for: "")
            let newId = try await createSecretGist(token: cleanToken, localSnapshot: localSnapshot, partnerChange: change)
            saveCachedPeers([], excludingDeviceId: localSnapshot.deviceId)
            return (username, newId, [], true, change)
        }
    }

    /// Scan the authenticated user's Gists for an existing TokenUsageMonitor sync Gist so 2nd+ machines never have to copy-paste a Gist ID.
    static func discoverExistingSyncGist(token: String) async throws -> String? {
        let url = URL(string: "https://api.github.com/gists?per_page=100")!
        let req = makeRequest(url: url, method: "GET", token: token)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw GistSyncError.invalidResponse(code, extractErrorMessage(data))
        }
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }

        var bestId: String?
        var bestScore = -1
        var bestUpdated = ""

        for item in list {
            guard item["public"] as? Bool == false, let gid = item["id"] as? String, !gid.isEmpty else { continue }
            let desc = (item["description"] as? String) ?? ""
            if desc.contains("Private App Release Channel") { continue }
            let files = (item["files"] as? [String: Any]) ?? [:]
            let deviceFileCount = files.keys.filter { $0.hasPrefix(filePrefix) && $0.hasSuffix(".json") }.count
            let hasMarker = desc.contains(gistDescriptionMarker)
            guard deviceFileCount > 0 || hasMarker else { continue }

            let score = deviceFileCount * 10 + (hasMarker ? 1 : 0)
            let updated = (item["updated_at"] as? String) ?? ""
            if score > bestScore || (score == bestScore && updated > bestUpdated) {
                bestScore = score
                bestUpdated = updated
                bestId = gid
            }
        }
        return bestId
    }

    private static func makeRequest(url: URL, method: String, token: String, body: Data? = nil) -> URLRequest {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("TokenUsageMonitor/1.6", forHTTPHeaderField: "User-Agent")
        if let body {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        return req
    }

    static func createSecretGist(token: String, localSnapshot: DeviceSyncSnapshot,
                                 partnerChange: PartnerQuotaChange? = nil) async throws -> String {
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else { throw GistSyncError.missingToken }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var snapshot = localSnapshot
        if partnerChange?.enabled == false { snapshot.agyPartnerRateLimit = nil }
        let snapJson = String(decoding: try encoder.encode(snapshot), as: UTF8.self)
        let fname = gistFilename(for: localSnapshot.deviceId)

        let readme = """
        # Token Usage Monitor Sync Gist
        Managed automatically by TokenUsageMonitor. Contains desensitized token metrics per device (`\(filePrefix)<id>.json`). No prompts, code, or credentials are stored here.
        """

        var files = ["00-README.md": ["content": readme], fname: ["content": snapJson]]
        if let partnerChange {
            files[partnerPreferenceFilename] = ["content": String(decoding: try encoder.encode(partnerChange), as: UTF8.self)]
        }
        let payload: [String: Any] = [
            "description": "Token Usage Monitor · Multi-Device Usage Sync (Desensitized)",
            "public": false,
            "files": files
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let req = makeRequest(url: URL(string: "https://api.github.com/gists")!, method: "POST", token: cleanToken, body: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = Self.extractErrorMessage(data)
            throw GistSyncError.invalidResponse(code, msg)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newId = obj["id"] as? String, !newId.isEmpty else {
            throw GistSyncError.malformedPayload
        }
        return newId
    }

    static func partnerPreference(in files: [String: [String: Any]]) throws -> PartnerQuotaChange? {
        guard let file = files[partnerPreferenceFilename] else { return nil }
        guard file["truncated"] as? Bool != true, let content = file["content"] as? String,
              let change = try? JSONDecoder().decode(PartnerQuotaChange.self, from: Data(content.utf8)),
              change.schemaVersion == 1, (0...253_402_300_799_999).contains(change.changedAtMillis) else {
            throw GistSyncError.invalidPartnerPreference
        }
        return change
    }

    /// Push local snapshot via atomic per-filename PATCH and pull all peer device snapshots + release manifest from the same Gist.
    static func privateSyncTarget(token cleanToken: String, gistId cleanId: String,
                                  session: URLSession = .shared) async throws -> (URL, [String: Any]) {
        guard !cleanToken.isEmpty else { throw GistSyncError.missingToken }
        guard !cleanId.isEmpty else { throw GistSyncError.missingGistId }

        guard cleanId.allSatisfy({ $0.isHexDigit }),
              let url = URL(string: "https://api.github.com/gists/\(cleanId)") else { throw GistSyncError.missingGistId }
        // Check manual as well as discovered IDs before sending any usage data.
        let (meta, metaResponse) = try await session.data(for: makeRequest(url: url, method: "GET", token: cleanToken))
        let status = (metaResponse as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw GistSyncError.invalidResponse(status, extractErrorMessage(meta)) }
        guard let target = try? JSONSerialization.jsonObject(with: meta) as? [String: Any],
              target["public"] as? Bool == false,
              (target["files"] as? [String: Any])?["00-RELEASE.md"] == nil,
              (target["description"] as? String)?.contains("Private App Release Channel") != true else {
            throw GistSyncError.notPrivate
        }

        return (url, target)
    }

    static func syncWithGistAndReadManifest(
        token: String,
        gistId: String,
        localSnapshot: DeviceSyncSnapshot,
        partnerChange: PartnerQuotaChange? = nil,
        session: URLSession = .shared
    ) async throws -> (peers: [DeviceSyncSnapshot], manifest: ReleaseManifest?, directory: DeviceDirectoryConfig?,
                       partnerChange: PartnerQuotaChange?) {
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanId = normalizeGistId(gistId)
        let (url, target) = try await privateSyncTarget(token: cleanToken, gistId: cleanId, session: session)
        let localFname = gistFilename(for: localSnapshot.deviceId)
        let decoder = JSONDecoder()
        guard let currentFiles = target["files"] as? [String: [String: Any]] else {
            throw GistSyncError.malformedPayload
        }
        let remoteChange = try partnerPreference(in: currentFiles)
        var resolved = PartnerQuotaChange.latest(partnerChange, remoteChange)
        // Resolve the switch before comparing or uploading this Mac's very first snapshot.
        var outgoing = localSnapshot
        if resolved?.enabled == false { outgoing.agyPartnerRateLimit = nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var edits: [String: [String: String]] = [:]
        if let resolved, resolved != remoteChange {
            edits[partnerPreferenceFilename] = ["content": String(decoding: try encoder.encode(resolved), as: UTF8.self)]
        }
        func snapshotChanged() -> Bool {
            guard let previous = currentFiles[localFname], previous["truncated"] as? Bool != true,
                  let text = previous["content"] as? String,
                  let snapshot = try? decoder.decode(DeviceSyncSnapshot.self, from: Data(text.utf8)) else { return true }
            return outgoing.needsUpload(over: snapshot)
        }
        if snapshotChanged() {
            edits[localFname] = ["content": String(decoding: try encoder.encode(outgoing), as: UTF8.self)]
        }
        let filesDict: [String: [String: Any]]
        // Reuse the preflight GET when only the export time changed. Other devices,
        // aliases and update notifications must still be processed on every poll.
        if edits.isEmpty {
            filesDict = currentFiles
        } else {
            let body = try JSONSerialization.data(withJSONObject: ["files": edits])
            let req = makeRequest(url: url, method: "PATCH", token: cleanToken, body: body)
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else {
                throw GistSyncError.invalidResponse(code, extractErrorMessage(data))
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let files = obj["files"] as? [String: [String: Any]] else {
                throw GistSyncError.malformedPayload
            }
            filesDict = files
            let saved = try partnerPreference(in: files)
            guard PartnerQuotaChange.latest(resolved, saved) == saved else {
                throw GistSyncError.invalidPartnerPreference
            }
            resolved = saved
        }

        let includePartner = resolved?.enabled ?? PartnerQuotaPreference.enabled
        var peers: [DeviceSyncSnapshot] = []
        var releaseManifest: ReleaseManifest?
        var deviceDirectory: DeviceDirectoryConfig?

        if let mMeta = filesDict[AppUpdater.manifestFilename],
           let mContent = mMeta["content"] as? String,
           let mData = mContent.data(using: .utf8) {
            releaseManifest = try? decoder.decode(ReleaseManifest.self, from: mData)
        }

        if let dMeta = filesDict[deviceDirectoryFilename],
           let dContent = dMeta["content"] as? String,
           let dData = dContent.data(using: .utf8) {
            deviceDirectory = try? decoder.decode(DeviceDirectoryConfig.self, from: dData)
        }

        for (fname, meta) in filesDict {
            guard fname.hasPrefix(filePrefix), fname.hasSuffix(".json"), fname != localFname else { continue }
            let truncated = (meta["truncated"] as? Bool) ?? false
            var contentStr = meta["content"] as? String

            if truncated { contentStr = nil }
            if contentStr == nil, let rawUrlStr = meta["raw_url"] as? String,
               let rawUrl = URL(string: rawUrlStr), rawUrl.scheme == "https", rawUrl.host == "gist.githubusercontent.com" {
                var rawReq = URLRequest(url: rawUrl, timeoutInterval: 20)
                rawReq.setValue("TokenUsageMonitor/1.5", forHTTPHeaderField: "User-Agent")
                if let (rawData, rawResp) = try? await session.data(for: rawReq),
                   ((rawResp as? HTTPURLResponse)?.statusCode ?? 0) == 200 {
                    contentStr = String(data: rawData, encoding: .utf8)
                }
            }

            guard let text = contentStr, let jsonData = text.data(using: .utf8),
                  var peerSnap = try? decoder.decode(DeviceSyncSnapshot.self, from: jsonData),
                  peerSnap.schemaVersion == schemaVersion else { throw GistSyncError.incompletePeer }
            if !includePartner { peerSnap.agyPartnerRateLimit = nil }
            if peerSnap.deviceId != localSnapshot.deviceId { peers.append(peerSnap) }
        }

        saveCachedPeers(peers, excludingDeviceId: localSnapshot.deviceId, monitorPartnerQuota: includePartner)
        return (peers, releaseManifest, deviceDirectory, resolved)
    }

    static func patchDeviceDirectory(
        token: String,
        gistId: String,
        config: DeviceDirectoryConfig
    ) async throws {
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanId = normalizeGistId(gistId)
        let (url, _) = try await privateSyncTarget(token: cleanToken, gistId: cleanId)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonStr = String(data: try encoder.encode(config), encoding: .utf8) ?? "{}"
        let payload: [String: Any] = [
            "files": [
                deviceDirectoryFilename: ["content": jsonStr]
            ]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let req = makeRequest(url: url, method: "PATCH", token: cleanToken, body: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw GistSyncError.invalidResponse(code, extractErrorMessage(data))
        }
    }

    static func deletePeerDeviceFromGist(
        token: String,
        gistId: String,
        peerDeviceId: String
    ) async throws {
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanId = normalizeGistId(gistId)
        let (url, _) = try await privateSyncTarget(token: cleanToken, gistId: cleanId)

        let fname = gistFilename(for: peerDeviceId)
        let payload: [String: Any] = [
            "files": [
                fname: NSNull()
            ]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let req = makeRequest(url: url, method: "PATCH", token: cleanToken, body: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw GistSyncError.invalidResponse(code, extractErrorMessage(data))
        }

        let safe = sanitizeDeviceId(peerDeviceId)
        let cachedURL = peersCacheDir.appendingPathComponent("\(safe).json")
        try? FileManager.default.removeItem(at: cachedURL)
        try? FileManager.default.removeItem(at: peersCacheDir.appendingPathComponent("\(safe).readings"))
    }

    static func fetchReleaseManifestOnly(token: String, gistId: String) async throws -> ReleaseManifest? {
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanId = normalizeGistId(gistId)
        let (_, target) = try await privateSyncTarget(token: cleanToken, gistId: cleanId)
        guard let files = target["files"] as? [String: [String: Any]] else { throw GistSyncError.malformedPayload }
        guard let meta = files[AppUpdater.manifestFilename] else { return nil }
        guard meta["truncated"] as? Bool != true, let text = meta["content"] as? String else {
            throw AppUpdateError.malformedReleaseGist
        }
        guard let manifest = try? JSONDecoder().decode(ReleaseManifest.self, from: Data(text.utf8)),
              AppUpdater.validManifest(manifest) else { throw AppUpdateError.invalidManifest }
        return manifest
    }

    private static func extractErrorMessage(_ data: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let msg = obj["message"] as? String {
            return msg
        }
        return String(data: data.prefix(120), encoding: .utf8) ?? "未知错误"
    }
}
