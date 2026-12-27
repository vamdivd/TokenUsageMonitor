import CryptoKit
import Darwin
import Foundation

extension RateLimitSnapshot {
    // Applies only to the shared Codex allowance. Google also uses the name Pro.
    var isCodexPro: Bool {
        let plan = planType.lowercased().filter { $0.isLetter || $0.isNumber }
        return ["pro", "prolite", "pro100", "pro200", "pro500"].contains(plan)
    }

    var currentCodexQuota: Self? {
        guard isCodexPro else { return self }
        guard let week = window(.weekly) else { return nil }
        return Self(observedAt: week.observedAt ?? observedAt, planType: planType,
                    limitName: limitName, primary: week, secondary: nil)
    }
}

/// Keep just the most recent successful account read, separate from token events.
/// No account identifiers, authentication material or other limit pools are stored.
struct CodexQuotaCache {
    let url: URL

    init(home: String = UsageCollectorEngine.codexHome) {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let suffix = SHA256.hash(data: Data(home.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        url = root.appendingPathComponent("TokenUsageMonitor/codex-quota-\(suffix).json")
    }

    func save(_ snapshot: RateLimitSnapshot) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        guard let current = Self.latest(log: load(now: snapshot.observedAt), poll: snapshot, now: snapshot.observedAt)
        else { throw CodexQuotaClient.Failure.invalidResponse }
        try JSONEncoder().encode(current).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func load(now: Date = Date()) -> RateLimitSnapshot? {
        guard let data = try? Data(contentsOf: url), data.count < 8192,
              let value = try? JSONDecoder().decode(RateLimitSnapshot.self, from: data),
              value.observedAt <= now, now.timeIntervalSince(value.observedAt) < 8 * 86400,
              value.primary != nil else { return nil }
        for case let window? in [value.primary, value.secondary] {
            let observed = window.observedAt ?? value.observedAt
            guard let period = QuotaPeriod(rawValue: window.windowMinutes), observed <= value.observedAt,
                  (0...100).contains(window.usedPercent) else { return nil }
            if let reset = window.resetsAt, !(0...period.duration + 60).contains(reset.timeIntervalSince(observed)) {
                return nil
            }
        }
        return value.currentCodexQuota
    }

    /// A log entry written during a poll can be newer. Keep original observation
    /// times when an unexpired second window was reported separately.
    static func latest(log: RateLimitSnapshot?, poll: RateLimitSnapshot?, now: Date = Date()) -> RateLimitSnapshot? {
        guard let poll else { return log }
        guard let log else { return poll.currentCodexQuota }
        let (new, old) = log.observedAt > poll.observedAt ? (log, poll) : (poll, log)
        let plan = ["", "unknown"].contains(new.planType.lowercased()) ? old.planType : new.planType
        var extra = new.secondary
        if plan.lowercased() == old.planType.lowercased(),
           let first = new.primary, let period = QuotaPeriod(rawValue: first.windowMinutes),
           var previous = old.window(period == .weekly ? .fiveHours : .weekly),
           let reset = previous.resetsAt, reset > now,
           extra == nil || (previous.observedAt ?? old.observedAt) > (extra?.observedAt ?? new.observedAt) {
            previous.observedAt = previous.observedAt ?? old.observedAt
            extra = previous
        }
        return RateLimitSnapshot(observedAt: new.observedAt, planType: plan, limitName: new.limitName,
                                 primary: new.primary, secondary: extra).currentCodexQuota
    }
}

struct CodexQuotaPolling {
    enum Trigger { case scheduled, menu, manual }
    static let interval: TimeInterval = 300
    private(set) var lastAttempt: Date?
    private(set) var inFlight = false

    mutating func begin(_ trigger: Trigger, current: RateLimitSnapshot?, now: Date = Date()) -> Bool {
        guard !inFlight else { return false }
        if trigger == .menu, let current, let first = current.primary {
            let windows = [first, current.secondary].compactMap { $0 }
            if windows.allSatisfy({ value in
                let age = now.timeIntervalSince(value.observedAt ?? current.observedAt)
                return (0..<Self.interval).contains(age) && (value.resetsAt.map { $0 > now } ?? true)
            }) { return false }
        }
        if trigger != .manual, let lastAttempt, (0..<30).contains(now.timeIntervalSince(lastAttempt)) { return false }
        lastAttempt = now
        inFlight = true
        return true
    }

    mutating func finish() { inFlight = false }
}

/// Read-only JSON-RPC exchange with the local Codex CLI. Never starts a thread
/// or a turn. Keep the account response out of logs, including on errors.
enum CodexQuotaClient {
    enum Failure: Error {
        case missingCLI, unavailable, timeout, invalidResponse
        var message: String {
            switch self {
            case .missingCLI: return "未找到 Codex，沿用日志读数"
            case .timeout: return "查询超时，保留上次读数"
            case .unavailable: return "查询失败，请检查 Codex 登录和网络"
            case .invalidResponse: return "未返回可用额度，保留上次读数"
            }
        }
    }

    private struct Response: Decodable {
        struct Pools: Decodable { let codex: Bucket? }
        struct Bucket: Decodable {
            let limitId: String?
            let planType: String?
            let primary: Window?
            let secondary: Window?
        }
        struct Window: Decodable {
            let windowDurationMins: Int?
            let usedPercent: Double
            let resetsAt: Double?
        }
        let rateLimitsByLimitId: Pools?
        let rateLimits: Bucket?
    }

    static func decode(_ data: Data, now: Date = Date()) throws -> RateLimitSnapshot {
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              let bucket = response.rateLimitsByLimitId?.codex ?? response.rateLimits,
              ["", "codex"].contains(bucket.limitId?.lowercased() ?? "") else { throw Failure.invalidResponse }
        var windows = [RateLimitWindowInfo]()
        for case let window? in [bucket.primary, bucket.secondary] {
            guard let minutes = window.windowDurationMins, let period = QuotaPeriod(rawValue: minutes),
                  (0...100).contains(window.usedPercent), !windows.contains(where: { $0.windowMinutes == minutes })
            else { continue }
            let reset = window.resetsAt.map { Date(timeIntervalSince1970: $0) }
            if let reset, reset <= now || reset.timeIntervalSince(now) > period.duration + 60 { continue }
            windows.append(RateLimitWindowInfo(usedPercent: window.usedPercent, windowMinutes: minutes, resetsAt: reset))
        }
        guard let first = windows.first else { throw Failure.invalidResponse }
        let result = RateLimitSnapshot(observedAt: now, planType: bucket.planType ?? "unknown", limitName: "",
                                       primary: first, secondary: windows.dropFirst().first)
        guard let snapshot = result.currentCodexQuota else { throw Failure.invalidResponse }
        return snapshot
    }

    static func executable() -> URL? {
        let home = NSHomeDirectory()
        let candidates = ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", home + "/.local/bin/codex",
                          "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
                          "/Applications/Codex.app/Contents/Resources/codex",
                          home + "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
                          home + "/Applications/Codex.app/Contents/Resources/codex"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    // Always called off the UI and scan queues. One deadline covers startup, login and read.
    static func read(using executable: URL? = executable(), timeout: TimeInterval = 15) throws -> RateLimitSnapshot {
        guard let executable else { throw Failure.missingCLI }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = executable
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = [executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin",
                       env["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
        process.environment = env
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        try process.run()
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        defer {
            try? writer.close()
            try? output.fileHandleForReading.close()
            if exited.wait(timeout: .now() + 0.4) == .timedOut, process.isRunning {
                process.terminate()
                if exited.wait(timeout: .now() + 0.4) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }
        func send(_ message: [String: Any]) throws {
            var data = try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)
            data.append(10)
            try writer.write(contentsOf: data)
        }
        var buffer = Data()
        var bytes = [UInt8](repeating: 0, count: 8192)
        let fd = output.fileHandleForReading.fileDescriptor
        func receive(_ id: Int) throws -> [String: Any] {
            while true {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else { throw Failure.timeout }
                if let newline = buffer.firstIndex(of: 10) {
                    let line = buffer.prefix(upTo: newline)
                    buffer.removeSubrange(...newline)
                    guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          obj["method"] == nil, obj["id"] as? Int == id else { continue }
                    guard let result = obj["result"] as? [String: Any] else { throw Failure.unavailable }
                    return result
                }
                var wait = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = Darwin.poll(&wait, 1, Int32(ceil(remaining * 1000)))
                if ready < 0 && errno == EINTR { continue }
                if ready == 0 { throw Failure.timeout }
                guard ready > 0 else { throw Failure.unavailable }
                let count = Darwin.read(fd, &bytes, bytes.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw Failure.unavailable }
                guard buffer.count + count <= 1_048_576 else { throw Failure.invalidResponse }
                buffer.append(contentsOf: bytes.prefix(count))
            }
        }
        try send(["id": 1, "method": "initialize", "params": ["clientInfo": [
            "name": "token_usage_monitor", "title": "Token Usage Monitor", "version": AppUpdater.currentVersion]]])
        _ = try receive(1)
        try send(["method": "initialized"])
        try send(["id": 2, "method": "account/rateLimits/read", "params": ["excludeResetCreditDetails": true]])
        let result = try receive(2)
        return try decode(JSONSerialization.data(withJSONObject: result))
    }
}
