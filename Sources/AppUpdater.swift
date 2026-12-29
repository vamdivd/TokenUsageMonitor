import AppKit
import Foundation

enum AppUpdateError: LocalizedError {
    case notRunningFromAppBundle, parentDirectoryNotWritable, invalidRelease, missingAsset, wrongSize
    case checksumMismatch, mountFailed, unexpectedBundle, signatureInvalid, changedRelease
    case httpError(Int)

    var errorDescription: String? {
        switch self {
        case .notRunningFromAppBundle: return "请从已安装的应用中升级"
        case .parentDirectoryNotWritable: return "安装目录不可写，请将应用放到「应用程序」后再试"
        case .invalidRelease: return "无法核实 GitHub 正式版信息"
        case .missingAsset: return "正式版安装包或校验值尚未就绪，稍后会自动重试"
        case .wrongSize: return "更新文件大小异常，已停止下载"
        case .checksumMismatch: return "安装包校验失败，请重新检查更新"
        case .mountFailed: return "无法读取或卸载更新磁盘映像，请稍后再试"
        case .unexpectedBundle: return "安装包的标识、版本或架构不匹配，已停止升级"
        case .signatureInvalid: return "应用签名校验失败，已停止升级"
        case .changedRelease: return "正式版已更改或撤回，请重新检查更新"
        case .httpError(403), .httpError(429): return "GitHub 暂时限制访问，稍后会自动重试"
        case .httpError(let code): return "无法读取 GitHub 正式版（HTTP \(code)）"
        }
    }
}

struct AppUpdater: Sendable {
    static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }
    static var currentBuild: Int {
        Int((Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "1") ?? 1
    }
    static let interval: TimeInterval = 30 * 60
    private let client: ReleaseClient
    private let installed: String
    let cache: URL

    init(client: ReleaseClient = ReleaseClient(), installed: String = AppUpdater.currentVersion, cache: URL? = nil) {
        self.client = client
        self.installed = installed
        self.cache = cache ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TokenUsageMonitor/Releases/update.dmg")
    }

    private func cached(_ release: GitHubRelease) -> Data? {
        guard let attr = try? FileManager.default.attributesOfItem(atPath: cache.path),
              attr[.type] as? FileAttributeType == .typeRegular, attr[.size] as? Int == release.size,
              let data = try? Data(contentsOf: cache), release.matches(data) else { return nil }
        return data
    }

    /// Only offer a restart after validating the entire image and the mounted app.
    /// Reuse a valid prior download even if the monitor was relaunched.
    func prepare(alreadyReady: GitHubRelease? = nil,
                 stage: @Sendable (String) async -> Void = { _ in }) async throws -> GitHubRelease? {
        let fm = FileManager.default
        guard let release = try await client.latest(installed: installed) else {
            if (try? fm.attributesOfItem(atPath: cache.path)[.type] as? FileAttributeType) == .typeRegular {
                try? fm.removeItem(at: cache)
            }
            return nil
        }
        let data: Data
        let existing = cached(release)
        if let existing {
            if alreadyReady == release { return release }
            data = existing
        } else {
            await stage("正在下载 v\(release.version)…")
            data = try await client.download(release)
        }
        await stage("正在校验 v\(release.version) 的安装包和签名…")
        try Self.verifyImage(data, release: release)
        if existing == nil {
            try fm.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try data.write(to: cache, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cache.path)
        }
        return release
    }

    /// Re-check the specific asset the user approved. Never silently substitute a
    /// later release or execute a cached binary without checking its digest again.
    func stageInstall(_ release: GitHubRelease, in work: URL) async throws -> URL {
        guard try await client.latest(installed: installed) == release else { throw AppUpdateError.changedRelease }
        guard let data = cached(release) else { throw AppUpdateError.checksumMismatch }
        let staged = work.appendingPathComponent("TokenUsageMonitor.app")
        try Self.verifyImage(data, release: release, copyTo: staged)
        return staged
    }

    func install(_ release: GitHubRelease) async throws {
        let target = Bundle.main.bundleURL
        guard target.pathExtension == "app" else { throw AppUpdateError.notRunningFromAppBundle }
        let parent = target.deletingLastPathComponent()
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: parent.path) else { throw AppUpdateError.parentDirectoryNotWritable }
        let work = parent.appendingPathComponent(".TokenUsageMonitor-Update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var handedOff = false
        defer { if !handedOff { try? fm.removeItem(at: work) } }
        let staged = try await stageInstall(release, in: work)
        try Self.launchDetachedSwapAndRestart(currentPID: ProcessInfo.processInfo.processIdentifier,
                                             targetAppPath: target.path, stagedAppPath: staged.path,
                                             workDirPath: work.path)
        handedOff = true
        await MainActor.run { NSApp.terminate(nil) }
    }

    /// Mount only a private copy of bytes verified against the GitHub release.
    /// Never launch anything from the image. The Applications alias is outside the app.
    static func verifyImage(_ data: Data, release: GitHubRelease, copyTo: URL? = nil) throws {
        guard release.matches(data) else { throw AppUpdateError.checksumMismatch }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("TokenUsageMonitor-Verify-\(UUID().uuidString)")
        let image = dir.appendingPathComponent("release.dmg")
        let mount = dir.appendingPathComponent("volume", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var mounted = false
        defer {
            if mounted { mounted = runTool("/usr/bin/hdiutil", ["detach", mount.path]) != 0 }
            // Avoid recursive cleanup if the mount is busy.
            if !mounted { try? fm.removeItem(at: dir) }
        }
        try data.write(to: image, options: .withoutOverwriting)
        try fm.createDirectory(at: mount, withIntermediateDirectories: false)
        guard runTool("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen",
                                          "-mountpoint", mount.path, image.path]) == 0 else {
            throw AppUpdateError.mountFailed
        }
        mounted = true
        let source = mount.appendingPathComponent("TokenUsageMonitor.app", isDirectory: true)
        try verifyBundle(source, version: release.version)
        if let copyTo {
            try fm.copyItem(at: source, to: copyTo)
            try verifyBundle(copyTo, version: release.version)
        }
        guard runTool("/usr/bin/hdiutil", ["detach", mount.path]) == 0 else { throw AppUpdateError.mountFailed }
        mounted = false
    }

    static func verifyBundle(_ url: URL, version: String) throws {
        let fm = FileManager.default
        guard url.lastPathComponent == "TokenUsageMonitor.app",
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let files = fm.enumerator(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey]) else {
            throw AppUpdateError.unexpectedBundle
        }
        for case let file as URL in files {
            guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
                throw AppUpdateError.unexpectedBundle
            }
        }
        #if arch(arm64)
        let arch = CPU_TYPE_ARM64
        #else
        let arch = CPU_TYPE_X86_64
        #endif
        guard let bundle = Bundle(url: url), let info = bundle.infoDictionary,
              info["CFBundleIdentifier"] as? String == "com.growthos.token-usage-monitor",
              info["CFBundleExecutable"] as? String == "TokenUsageMonitor",
              info["CFBundleShortVersionString"] as? String == version,
              let build = info["CFBundleVersion"] as? String, (Int(build) ?? 0) > 0,
              let binary = bundle.executableURL,
              binary.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath()
                .appendingPathComponent("Contents/MacOS/TokenUsageMonitor").path,
              fm.isExecutableFile(atPath: binary.path),
              bundle.executableArchitectures?.contains(NSNumber(value: arch)) == true else {
            throw AppUpdateError.unexpectedBundle
        }
        guard runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", "--all-architectures", url.path]) == 0
        else { throw AppUpdateError.signatureInvalid }
    }

    private static func runTool(_ path: String, _ args: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return -1 }
        if done.wait(timeout: .now() + 60) == .timedOut {
            if process.isRunning { process.terminate() }
            if done.wait(timeout: .now() + 2) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            return -1
        }
        return process.terminationStatus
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
