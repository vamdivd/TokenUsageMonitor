import AppKit
import CryptoKit
import Foundation

enum AppUpdateError: LocalizedError {
    case notRunningFromAppBundle
    case parentDirectoryNotWritable(String)
    case missingToken
    case missingSyncGist
    case httpError(Int, String)
    case invalidManifest
    case unexpectedBundle
    case malformedReleaseGist
    case checksumMismatch(expected: String, actual: String)
    case unpackFailed
    case signatureInvalid

    var errorDescription: String? {
        switch self {
        case .notRunningFromAppBundle:
            return "当前非 .app 应用包运行模式，无法执行原地替换"
        case .parentDirectoryNotWritable(let dir):
            return "无权写入安装目录（\(dir)），请将应用放在 /Applications 或 ~/Applications"
        case .missingToken:
            return "尚未绑定 GitHub 同步凭证，请先在设置中完成一键连接"
        case .missingSyncGist:
            return "尚未关联私密同步账本"
        case .httpError(let code, let msg):
            return "下载更新包失败 (\(code)): \(msg)"
        case .invalidManifest:
            return "更新清单缺失、已撤回或格式异常，请重新检查更新"
        case .unexpectedBundle:
            return "应用标识、版本或处理器架构与当前更新不符，已停止安装"
        case .malformedReleaseGist:
            return "云端更新包分片不完整或格式异常"
        case .checksumMismatch(let exp, let act):
            return "安装包 SHA-256 校验不一致（期望 \(exp.prefix(8))…，实际 \(act.prefix(8))…），已安全中止"
        case .unpackFailed:
            return "解压更新包失败，未改动当前应用"
        case .signatureInvalid:
            return "更新包代码签名校验未通过，已安全中止"
        }
    }
}

enum AppUpdater {
    static let manifestFilename = "01-release-manifest.json"
    static let releaseGistMarker = "Token Usage Monitor · Private App Release Channel"
    static let chunkPrefix = "release-part-"
    static let chunkSizeChars = 850_000

    static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    static var currentBuild: Int {
        Int((Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "1") ?? 1
    }

    static let maxZipBytes = 60 * 1024 * 1024

    private static func versionParts(_ version: String) -> [Int]? {
        let fields = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(fields.count), fields.allSatisfy({ field in
            !field.isEmpty && field.allSatisfy { $0.isASCII && $0.isNumber }
        }) else { return nil }
        let parts = fields.compactMap { Int($0) }
        return parts.count == fields.count ? parts : nil
    }

    static func validManifest(_ manifest: ReleaseManifest) -> Bool {
        guard manifest.schemaVersion == 1, versionParts(manifest.version) != nil, manifest.build > 0,
              (1...maxZipBytes).contains(manifest.zipSizeBytes),
              !manifest.releaseGistId.isEmpty, manifest.releaseGistId.allSatisfy({ $0.isHexDigit }),
              manifest.sha256.count == 64, manifest.sha256.allSatisfy({ $0.isHexDigit }) else { return false }
        let encodedLength = ((manifest.zipSizeBytes + 2) / 3) * 4
        return manifest.chunkCount == (encodedLength + chunkSizeChars - 1) / chunkSizeChars
    }

    static func isRemoteNewer(_ manifest: ReleaseManifest) -> Bool {
        guard validManifest(manifest), let curParts = versionParts(currentVersion),
              let remParts = versionParts(manifest.version) else { return false }
        for i in 0..<max(curParts.count, remParts.count) {
            let c = i < curParts.count ? curParts[i] : 0
            let r = i < remParts.count ? remParts[i] : 0
            if r != c { return r > c }
        }
        return manifest.build > currentBuild
    }

    static func matchesBundle(_ url: URL, manifest: ReleaseManifest) -> Bool {
        guard let bundle = Bundle(url: url), let info = bundle.infoDictionary,
              info["CFBundleIdentifier"] as? String == "com.growthos.token-usage-monitor",
              info["CFBundleExecutable"] as? String == "TokenUsageMonitor",
              info["CFBundleShortVersionString"] as? String == manifest.version,
              info["CFBundleVersion"] as? String == String(manifest.build),
              let executable = bundle.executableURL,
              executable.resolvingSymlinksInPath().path == url.deletingLastPathComponent().resolvingSymlinksInPath()
                .appendingPathComponent("TokenUsageMonitor.app/Contents/MacOS/TokenUsageMonitor").path,
              FileManager.default.isExecutableFile(atPath: executable.path) else { return false }
        #if arch(arm64)
        let arch = CPU_TYPE_ARM64
        #else
        let arch = CPU_TYPE_X86_64
        #endif
        return bundle.executableArchitectures?.contains(NSNumber(value: arch)) == true
    }

    private static func isPrivateRelease(_ obj: [String: Any]) -> Bool {
        let description = obj["description"] as? String ?? ""
        let files = obj["files"] as? [String: Any] ?? [:]
        return obj["public"] as? Bool == false &&
            (description.contains(releaseGistMarker) || files["00-RELEASE.md"] != nil) &&
            !files.keys.contains { $0.hasPrefix("token-usage-device-") }
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func makeGitHubRequest(url: URL, method: String, token: String, body: Data? = nil) -> URLRequest {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        req.httpMethod = method
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("TokenUsageMonitor-Updater/1.6", forHTTPHeaderField: "User-Agent")
        if let body {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        return req
    }

    // MARK: Download, Verify SHA-256 + Codesign, Atomic Swap & Relaunch

    static func downloadVerifyAndInstall(
        manifest: ReleaseManifest,
        token: String,
        onStage: @Sendable @escaping (String) -> Void
    ) async throws {
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else { throw AppUpdateError.missingToken }

        guard isRemoteNewer(manifest) else { throw AppUpdateError.invalidManifest }
        let targetAppURL = Bundle.main.bundleURL
        guard targetAppURL.pathExtension == "app" else {
            throw AppUpdateError.notRunningFromAppBundle
        }
        let parentDir = targetAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            throw AppUpdateError.parentDirectoryNotWritable(parentDir.path)
        }

        onStage("正在从私密 Gist 下载 v\(manifest.version) 更新分片…")
        let zipData = try await downloadAndAssembleZip(manifest: manifest, token: cleanToken)

        onStage("正在校验 SHA-256 完整性摘要…")
        let actualHash = sha256Hex(zipData).lowercased()
        let expectedHash = manifest.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !expectedHash.isEmpty, actualHash == expectedHash else {
            throw AppUpdateError.checksumMismatch(expected: expectedHash, actual: actualHash)
        }

        onStage("正在解压并验证应用包签名…")
        let fm = FileManager.default
        // Keep both app bundles on the same volume for the two renames.
        let workDir = parentDir.appendingPathComponent(".TokenUsageMonitor-Update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var handedOff = false
        defer { if !handedOff { try? fm.removeItem(at: workDir) } }

        let zipURL = workDir.appendingPathComponent("update.zip")
        let unpackDir = workDir.appendingPathComponent("unpacked", isDirectory: true)
        try fm.createDirectory(at: unpackDir, withIntermediateDirectories: true)
        try zipData.write(to: zipURL, options: .atomic)

        guard runTool("/usr/bin/ditto", ["-x", "-k", zipURL.path, unpackDir.path]) == 0 else {
            throw AppUpdateError.unpackFailed
        }

        let stagedAppURL = unpackDir.appendingPathComponent("TokenUsageMonitor.app", isDirectory: true)
        guard matchesBundle(stagedAppURL, manifest: manifest) else { throw AppUpdateError.unexpectedBundle }
        guard runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", "--all-architectures", stagedAppURL.path]) == 0 else {
            throw AppUpdateError.signatureInvalid
        }

        onStage("校验通过，正在替换应用并自动重启…")
        try launchDetachedSwapAndRestart(
            currentPID: ProcessInfo.processInfo.processIdentifier,
            targetAppPath: targetAppURL.path,
            stagedAppPath: stagedAppURL.path,
            workDirPath: workDir.path
        )

        handedOff = true
        await MainActor.run {
            NSApp.terminate(nil)
        }
    }

    static func downloadAndAssembleZip(manifest: ReleaseManifest, token: String,
                                       session: URLSession = .shared) async throws -> Data {
        guard validManifest(manifest),
              let url = URL(string: "https://api.github.com/gists/\(manifest.releaseGistId)") else {
            throw AppUpdateError.invalidManifest
        }
        let req = makeGitHubRequest(url: url, method: "GET", token: token)
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = String(data: data.prefix(160), encoding: .utf8) ?? "HTTP \(code)"
            throw AppUpdateError.httpError(code, msg)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              isPrivateRelease(obj), let files = obj["files"] as? [String: [String: Any]],
              files.keys.filter({ $0.hasPrefix(chunkPrefix) && $0.hasSuffix(".b64") }).count == manifest.chunkCount else {
            throw AppUpdateError.malformedReleaseGist
        }

        // The publisher splits Base64 at a multiple of four. Decode each chunk
        // directly into the ZIP buffer instead of retaining a second full string.
        let totalChars = ((manifest.zipSizeBytes + 2) / 3) * 4
        var zip = Data()
        zip.reserveCapacity(manifest.zipSizeBytes)
        for index in 0..<manifest.chunkCount {
            let name = String(format: "%@%02d.b64", chunkPrefix, index)
            let expected = min(chunkSizeChars, totalChars - index * chunkSizeChars)
            guard let meta = files[name], (meta["size"] as? Int ?? expected) == expected else {
                throw AppUpdateError.malformedReleaseGist
            }
            let encoded: Data
            if meta["truncated"] as? Bool != true,
               let text = meta["content"] as? String, text.utf8.count == expected {
                encoded = Data(text.utf8)
            } else {
                guard let raw = meta["raw_url"] as? String, let url = URL(string: raw),
                      url.scheme == "https", url.host == "gist.githubusercontent.com" else {
                    throw AppUpdateError.malformedReleaseGist
                }
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                request.setValue("TokenUsageMonitor-Updater/1.7", forHTTPHeaderField: "User-Agent")
                let (bytes, response) = try await session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200, bytes.count == expected else {
                    throw AppUpdateError.malformedReleaseGist
                }
                encoded = bytes
            }
            guard let chunk = Data(base64Encoded: encoded) else { throw AppUpdateError.malformedReleaseGist }
            zip.append(chunk)
        }
        guard zip.count == manifest.zipSizeBytes else { throw AppUpdateError.malformedReleaseGist }
        return zip
    }

    // MARK: Publish Current Local .app Bundle to Private Release Gist (One-Click Push from Dev Mac)

    static func publishCurrentBundleToGistChannel(
        token: String,
        syncGistId: String,
        existingReleaseGistId: String?,
        deviceName: String,
        notes: String,
        onStage: @Sendable @escaping (String) -> Void
    ) async throws -> ReleaseManifest {
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSyncId = GistSyncService.normalizeGistId(syncGistId)
        guard !cleanToken.isEmpty else { throw AppUpdateError.missingToken }
        guard !cleanSyncId.isEmpty else { throw AppUpdateError.missingSyncGist }

        let appURL = Bundle.main.bundleURL
        guard appURL.pathExtension == "app" else {
            throw AppUpdateError.notRunningFromAppBundle
        }

        let (syncURL, _) = try await GistSyncService.privateSyncTarget(token: cleanToken, gistId: cleanSyncId)
        onStage("正在打包当前应用并计算 SHA-256…")
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("TokenUsageMonitor-Publish-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let zipURL = workDir.appendingPathComponent("TokenUsageMonitor.zip")
        guard runTool("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", appURL.path, zipURL.path]) == 0,
              let zipData = try? Data(contentsOf: zipURL), (1...maxZipBytes).contains(zipData.count) else {
            throw AppUpdateError.unpackFailed
        }

        let digest = sha256Hex(zipData)
        let b64 = zipData.base64EncodedString()
        var chunks: [String] = []
        var idx = b64.startIndex
        while idx < b64.endIndex {
            let end = b64.index(idx, offsetBy: chunkSizeChars, limitedBy: b64.endIndex) ?? b64.endIndex
            chunks.append(String(b64[idx..<end]))
            idx = end
        }

        onStage("正在上传 \(chunks.count) 个分片至私密更新 Gist…")
        var releaseGistId = GistSyncService.normalizeGistId(existingReleaseGistId ?? "")
        if releaseGistId.isEmpty {
            releaseGistId = (try? await discoverExistingReleaseGist(token: cleanToken)) ?? ""
        }

        let finalReleaseId = try await upsertReleaseGist(
            token: cleanToken,
            existingGistId: releaseGistId,
            version: currentVersion,
            sha256: digest,
            chunks: chunks
        )

        let manifest = ReleaseManifest(
            schemaVersion: 1,
            version: currentVersion,
            build: currentBuild,
            releaseGistId: finalReleaseId,
            sha256: digest,
            zipSizeBytes: zipData.count,
            chunkCount: chunks.count,
            publishedAtEpoch: Date().timeIntervalSince1970,
            publishedBy: deviceName,
            notes: notes
        )

        onStage("正在写入版本清单至同步账本…")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestJSON = String(data: try encoder.encode(manifest), encoding: .utf8) ?? "{}"
        let patchPayload: [String: Any] = [
            "files": [
                manifestFilename: ["content": manifestJSON]
            ]
        ]
        let patchBody = try JSONSerialization.data(withJSONObject: patchPayload)
        let req = makeGitHubRequest(url: syncURL, method: "PATCH", token: cleanToken, body: patchBody)
        let (rData, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = String(data: rData.prefix(160), encoding: .utf8) ?? "HTTP \(code)"
            throw AppUpdateError.httpError(code, msg)
        }
        return manifest
    }

    private static func discoverExistingReleaseGist(token: String) async throws -> String? {
        let req = makeGitHubRequest(url: URL(string: "https://api.github.com/gists?per_page=100")!, method: "GET", token: token)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard ((resp as? HTTPURLResponse)?.statusCode ?? 0) == 200,
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        for item in list {
            let desc = (item["description"] as? String) ?? ""
            if isPrivateRelease(item), desc.contains(releaseGistMarker), let gid = item["id"] as? String, !gid.isEmpty {
                return gid
            }
        }
        return nil
    }

    private static func upsertReleaseGist(
        token: String,
        existingGistId: String,
        version: String,
        sha256: String,
        chunks: [String]
    ) async throws -> String {
        var filesPayload: [String: Any] = [
            "00-RELEASE.md": [
                "content": "# Token Usage Monitor Private Release Channel\nLatest: v\(version)\nSHA-256: `\(sha256)`\nChunks: \(chunks.count)\n"
            ]
        ]
        for (i, c) in chunks.enumerated() {
            let name = String(format: "%@%02d.b64", chunkPrefix, i)
            filesPayload[name] = ["content": c]
        }

        if !existingGistId.isEmpty {
            guard existingGistId.allSatisfy({ $0.isHexDigit }),
                  let releaseURL = URL(string: "https://api.github.com/gists/\(existingGistId)") else {
                throw AppUpdateError.malformedReleaseGist
            }
            let getReq = makeGitHubRequest(url: releaseURL, method: "GET", token: token)
            let (gData, gResp) = try await URLSession.shared.data(for: getReq)
            guard (gResp as? HTTPURLResponse)?.statusCode == 200,
                  let gObj = try? JSONSerialization.jsonObject(with: gData) as? [String: Any],
                  isPrivateRelease(gObj), let oldFiles = gObj["files"] as? [String: Any] else {
                throw AppUpdateError.malformedReleaseGist
            }
            for oldKey in oldFiles.keys where oldKey.hasPrefix(chunkPrefix) && filesPayload[oldKey] == nil {
                filesPayload[oldKey] = NSNull()
            }

            let body = try JSONSerialization.data(withJSONObject: ["files": filesPayload])
            let req = makeGitHubRequest(url: releaseURL, method: "PATCH", token: token, body: body)
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else {
                let msg = String(data: data.prefix(160), encoding: .utf8) ?? "HTTP \(code)"
                throw AppUpdateError.httpError(code, msg)
            }
            return existingGistId
        } else {
            let payload: [String: Any] = [
                "description": releaseGistMarker,
                "public": false,
                "files": filesPayload
            ]
            let body = try JSONSerialization.data(withJSONObject: payload)
            let req = makeGitHubRequest(url: URL(string: "https://api.github.com/gists")!, method: "POST", token: token, body: body)
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let newId = obj["id"] as? String, !newId.isEmpty else {
                let msg = String(data: data.prefix(160), encoding: .utf8) ?? "HTTP \(code)"
                throw AppUpdateError.httpError(code, msg)
            }
            return newId
        }
    }

    // MARK: Process Helpers

    private static func runTool(_ launchPath: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        } catch {
            return -1
        }
    }

    // Keep the old app until Launch Services accepts the new one. If the restore
    // itself fails, leave the backup in the staging directory for manual recovery.
    static let swapScript = """
        OLD_PID="$1"
        TARGET="$2"
        STAGED="$3"
        WORK="$4"
        OPEN="$5"
        BACKUP="$WORK/previous.app"
        i=0
        while kill -0 "$OLD_PID" 2>/dev/null; do
            if [ "$i" -ge 100 ]; then
                /bin/rm -rf "$WORK"
                exit 1
            fi
            /bin/sleep 0.1
            i=$((i + 1))
        done
        if ! /bin/mv "$TARGET" "$BACKUP"; then
            /bin/rm -rf "$WORK"
            exit 1
        fi
        if /bin/mv "$STAGED" "$TARGET"; then
            if "$OPEN" "$TARGET"; then
                /bin/rm -rf "$WORK"
                exit 0
            fi
            /bin/mv "$TARGET" "$WORK/failed.app" || exit 1
        fi
        if /bin/mv "$BACKUP" "$TARGET"; then
            "$OPEN" "$TARGET"
            /bin/rm -rf "$WORK"
        fi
        exit 1
        """

    private static func launchDetachedSwapAndRestart(
        currentPID: Int32,
        targetAppPath: String,
        stagedAppPath: String,
        workDirPath: String
    ) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", swapScript, "updater", "\(currentPID)", targetAppPath, stagedAppPath, workDirPath, "/usr/bin/open"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }
}
