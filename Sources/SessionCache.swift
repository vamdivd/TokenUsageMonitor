import Foundation
import SQLite3

struct ScanStatistics {
    var cached = 0
    var resumed = 0
    var parsed = 0
    var unreadable = 0
    var diskWriteFailed = false

    var summary: String {
        var parts = ["缓存 \(cached)", "续读 \(resumed)", "重读 \(parsed)"]
        if unreadable > 0 { parts.append("待读 \(unreadable)") }
        if diskWriteFailed { parts.append("缓存未写入") }
        return parts.joined(separator: " · ")
    }
}

/// Captures only parser state that cannot be derived from ParsedSessionFile.
struct CodexCheckpoint: Codable {
    let prefixDigest: Data
    let previousTotal: Int64
    let hasUsageRecords: Bool
    let speedContext: CodexSpeedContext
}

struct AgyCheckpoint: Codable {
    let prefixDigest: Data
    let fallbackSeq: Int
    let stepKeys: [Int]
}

struct ClaudeCheckpoint: Codable {
    let prefixDigest: Data
    let fallbackSeq: Int
    let messageKeys: [String]
}

struct FileCacheRecord: Codable {
    let mtimeInterval: TimeInterval
    let fileSize: UInt64
    let fileNumber: UInt64?
    let parsed: ParsedSessionFile
    let checkpoint: CodexCheckpoint?
    var agyCheckpoint: AgyCheckpoint? = nil
    var claudeCheckpoint: ClaudeCheckpoint? = nil
}

/// One cache row per log. The application worker serializes writes and no user log
/// or provider database is ever opened for writing.
final class SessionCache {
    static let filename = "parse-cache-v10.sqlite"
    private var db: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init?() {
        let fm = FileManager.default
        guard let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TokenUsageMonitor", isDirectory: true) else { return nil }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { return nil }
        let path = dir.appendingPathComponent(Self.filename).path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 750)
        _ = execute("PRAGMA journal_mode = WAL;")
        _ = execute("PRAGMA synchronous = NORMAL;")
        guard execute("CREATE TABLE IF NOT EXISTS sessions (path TEXT PRIMARY KEY, record BLOB NOT NULL)") else { return nil }
    }

    deinit { if let db { sqlite3_close(db) } }

    private func execute(_ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        return statement
    }

    func load() -> [String: FileCacheRecord] {
        guard let stmt = prepare("SELECT path, record FROM sessions") else { return [:] }
        defer { sqlite3_finalize(stmt) }
        var result: [String: FileCacheRecord] = [:]
        let decoder = JSONDecoder()
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let key = sqlite3_column_text(stmt, 0), let blob = sqlite3_column_blob(stmt, 1) else { continue }
            let path = String(cString: key)
            let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 1)))
            guard let row = try? decoder.decode(FileCacheRecord.self, from: data),
                  row.parsed.filePath == path else { continue }
            result[path] = row
        }
        return result
    }

    func save(_ rows: [String: FileCacheRecord], removing: Set<String>, replaceAll: Bool) -> Bool {
        guard execute("BEGIN IMMEDIATE") else { return false }
        var committed = false
        defer { if !committed { _ = execute("ROLLBACK") } }
        if replaceAll && !execute("DELETE FROM sessions") { return false }
        guard let delete = prepare("DELETE FROM sessions WHERE path = ?") else { return false }
        defer { sqlite3_finalize(delete) }
        for path in removing {
            sqlite3_reset(delete)
            guard sqlite3_bind_text(delete, 1, path, -1, Self.transient) == SQLITE_OK,
                  sqlite3_step(delete) == SQLITE_DONE else { return false }
        }
        guard let insert = prepare("INSERT OR REPLACE INTO sessions(path, record) VALUES(?, ?)") else { return false }
        defer { sqlite3_finalize(insert) }
        let encoder = JSONEncoder()
        for (path, record) in rows {
            sqlite3_reset(insert)
            guard let data = try? encoder.encode(record) else { return false }
            let bound = data.withUnsafeBytes {
                sqlite3_bind_blob64(insert, 2, $0.baseAddress, UInt64($0.count), Self.transient)
            }
            guard bound == SQLITE_OK,
                  sqlite3_bind_text(insert, 1, path, -1, Self.transient) == SQLITE_OK,
                  sqlite3_step(insert) == SQLITE_DONE else { return false }
        }
        committed = execute("COMMIT")
        return committed
    }
}
