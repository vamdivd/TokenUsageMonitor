import CryptoKit
import Foundation

extension MonitorTests {
    static func checkUpdates() async throws {
        let version = "1.16.0"
        let installed = "1.15.0"
        let bytes = Data("release-binary".utf8)
        func metadata(_ data: Data, version: String = "1.16.0") -> Data {
            let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return Data("""
            {"tag_name":"v\(version)","draft":false,"prerelease":false,
             "assets":[{"id":123,"name":"TokenUsageMonitor-\(version)-Universal.dmg",
             "size":\(data.count),"state":"uploaded","digest":"sha256:\(hex)",
             "browser_download_url":"https://example.org/untrusted"},
             {"id":124,"name":"SHA256SUMS.txt","state":"uploaded","size":100}]}
            """.utf8)
        }

        let valid = metadata(bytes)
        let release = try GitHubRelease.decode(valid, installed: installed)!
        expect(release.version == version && release.size == bytes.count && release.matches(bytes), "one stable DMG")
        expect(GitHubRelease.newer("1.10.0", than: "1.9.9") &&
               GitHubRelease.newer("2.0.0", than: "1.99.99"), "numeric versions")
        for invalid in ["1.16", "1.16.0-rc1", "1.16.0/other", ".1", "1.16.0.2", "1.016.0", "1..0", "1. 17.0", "2.∞.0"] {
            expect(!GitHubRelease.newer(invalid, than: installed), "only canonical three-part release tags")
        }
        for local in ["1.16.0", "1.17.0", "2.0.0"] {
            let candidate = try GitHubRelease.decode(valid, installed: local)
            expect(candidate == nil, "never reinstall the current or an older release")
        }

        func changed(_ from: String, _ to: String) -> Data {
            Data(String(decoding: valid, as: UTF8.self).replacingOccurrences(of: from, with: to).utf8)
        }
        let bad = [
            Data(), changed("\"draft\":false", "\"draft\":true"),
            changed("\"prerelease\":false", "\"prerelease\":true"),
            changed("v1.16.0", "v1.16.0-beta"), changed("v1.16.0", "1.16.0"),
            changed("Universal.dmg", "arm64.dmg"), changed("Monitor-1.16.0", "Monitor-1.15.0"),
            changed("SHA256SUMS.txt", "TokenUsageMonitor-1.16.0-Universal.dmg"),
            changed("uploaded", "starter"), changed("sha256:", "sha512:"), changed("digest", "missing"),
            changed("sha256:", "sha256:bad"), changed("123", "-1"),
            changed("\"size\":\(bytes.count)", "\"size\":0"),
            changed("\"size\":\(bytes.count)", "\"size\":\(GitHubRelease.maxSize + 1)")
        ]
        for data in bad {
            do { _ = try GitHubRelease.decode(data, installed: installed); fatalError("accepted invalid release") }
            catch is AppUpdateError { checked += 1 }
        }
        for url in ["http://api.github.com", "https://example.org", "https://github.com.evil.invalid/a",
                    "https://github.com:8080/file", "https://x@api.github.com/foo"] {
            expect(!ReleaseClient.allowed(URL(string:url)!), "unsafe redirect")
        }
        expect(ReleaseClient.allowed(URL(string:"https://release-assets.githubusercontent.com/file")!), "asset redirect")

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpdateProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = ReleaseClient(session: session)
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Release Test")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cache = dir.appendingPathComponent("update.dmg")
        let updater = AppUpdater(client: client, installed: installed, cache: cache)
        UpdateProtocol.metadata = valid
        UpdateProtocol.raw = bytes
        let latest = try await client.latest(installed: installed)
        let downloaded = try await client.download(release)
        expect(latest == release && downloaded == bytes && UpdateProtocol.downloads == 1,
               "use the fixed repository and asset ID, never the URL in release metadata")
        expect(UpdateProtocol.anonymous, "private credentials must never be sent")
        UpdateProtocol.status = 403
        do { _ = try await client.latest(installed: installed); fatalError("accepted rejected request") }
        catch AppUpdateError.httpError(403) { checked += 1 }
        UpdateProtocol.status = 200
        UpdateProtocol.raw = Data(repeating: 65, count: bytes.count)
        do { _ = try await updater.prepare(); fatalError("accepted wrong digest") }
        catch AppUpdateError.checksumMismatch { checked += 1 }
        expect(!FileManager.default.fileExists(atPath: cache.path), "do not cache corrupt bytes")
        UpdateProtocol.raw = bytes + Data([0])
        do { _ = try await client.download(release); fatalError("oversized download") }
        catch AppUpdateError.wrongSize { checked += 1 }
        UpdateProtocol.raw = Data(bytes.dropLast())
        do { _ = try await client.download(release); fatalError("truncated download") }
        catch AppUpdateError.checksumMismatch { checked += 1 }
        UpdateProtocol.metadata = metadata(bytes, version: "1.15.0")
        let count = UpdateProtocol.downloads
        try bytes.write(to: cache)
        let ignored = try await updater.prepare()
        expect(ignored == nil && UpdateProtocol.downloads == count &&
               !FileManager.default.fileExists(atPath: cache.path), "no download or leftover image once current")
        UpdateProtocol.metadata = metadata(bytes, version: "1.17.0")
        do { _ = try await updater.stageInstall(release, in: dir); fatalError("release changed") }
        catch AppUpdateError.changedRelease { checked += 1 }
        UpdateProtocol.metadata = valid
        try Data("tampered".utf8).write(to: cache)
        do { _ = try await updater.stageInstall(release, in: dir); fatalError("tampered cache") }
        catch AppUpdateError.checksumMismatch { checked += 1 }
        expect(UpdateProtocol.downloads == count, "installation must not substitute or redownload content")
        if let path = CommandLine.arguments.dropFirst().first {
            let url = URL(fileURLWithPath: path)
            let bundle = Bundle(url: url)!
            let ver = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as! String
            try AppUpdater.verifyBundle(url, version: ver)
            checked += 1
            do { try AppUpdater.verifyBundle(url, version: "0.0.0"); fatalError("wrong bundle version") }
            catch AppUpdateError.unexpectedBundle { checked += 1 }
            let link = dir.appendingPathComponent("TokenUsageMonitor.app")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
            do { try AppUpdater.verifyBundle(link, version: ver); fatalError("bundle symlink") }
            catch AppUpdateError.unexpectedBundle { checked += 1 }
            try FileManager.default.removeItem(at: link)
            if CommandLine.arguments.count > 2 {
                let dmg = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
                UpdateProtocol.metadata = metadata(dmg, version: ver)
                UpdateProtocol.raw = dmg
                let ready = try await updater.prepare()!
                expect(ready.version == ver && UpdateProtocol.downloads == count + 1, "verified prompt after download")
                let again = try await updater.prepare(alreadyReady:ready)
                expect(again == ready && UpdateProtocol.downloads == count + 1, "cache reuse")
                let staged = try await updater.stageInstall(ready, in: dir)
                expect(FileManager.default.isExecutableFile(atPath: staged.appendingPathComponent("Contents/MacOS/TokenUsageMonitor").path),
                       "stage in isolated directory only after simulated click")
            }
        }
    }

    static func checkSwap() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Swap test")
        for (name, open, expected) in [("success", "true", "new"), ("failed open", "false", "old"),
                                       ("missing stage", "true", "old")] {
            let dir = root.appendingPathComponent(name)
            let work = dir.appendingPathComponent("work")
            let target = dir.appendingPathComponent("Target.app")
            let stage = work.appendingPathComponent("New.app")
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            try Data("old".utf8).write(to: target.appendingPathComponent("version"))
            if name != "missing stage" {
                try fm.createDirectory(at: stage, withIntermediateDirectories: true)
                try Data("new".utf8).write(to: stage.appendingPathComponent("version"))
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", AppUpdater.swapScript, "test", "2147483647", target.path,
                                 stage.path, work.path, "/usr/bin/" + open]
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            let version = try String(contentsOf: target.appendingPathComponent("version"), encoding: .utf8)
            expect(version == expected && !fm.fileExists(atPath: work.path) &&
                   process.terminationStatus == (expected == "new" ? 0 : 1), "swap outcome: " + name)
        }
    }
}

private final class UpdateProtocol: URLProtocol {
    static var metadata = Data()
    static var raw = Data()
    static var downloads = 0
    static var anonymous = true
    static var status = 200
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let asset = url.absoluteString == GitHubRelease.api + "/assets/123"
        precondition(asset || url.absoluteString == GitHubRelease.api + "/latest")
        if asset { Self.downloads += 1 }
        if request.value(forHTTPHeaderField: "Authorization") != nil ||
           request.value(forHTTPHeaderField: "Cookie") != nil { Self.anonymous = false }
        let response = HTTPURLResponse(url: url, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: asset ? Self.raw : Self.metadata)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
