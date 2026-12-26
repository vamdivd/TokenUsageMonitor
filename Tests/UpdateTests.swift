import Foundation

extension MonitorTests {
    static func checkUpdates() async throws {
        func manifest(_ size: Int = 3, count: Int = 1, version: String = "100.0.0", build: Int = 10,
                      id: String = "abc", schema: Int = 1, digest: String = String(repeating: "f", count: 64)) -> ReleaseManifest {
            ReleaseManifest(schemaVersion: schema, version: version, build: build, releaseGistId: id,
                            sha256: digest, zipSizeBytes: size, chunkCount: count, publishedAtEpoch: 1)
        }
        expect(AppUpdater.isRemoteNewer(manifest()), "valid new release")
        expect(!AppUpdater.isRemoteNewer(manifest(version: AppUpdater.currentVersion, build: AppUpdater.currentBuild)),
               "same build must not reinstall")
        expect(AppUpdater.isRemoteNewer(manifest(version: AppUpdater.currentVersion, build: AppUpdater.currentBuild + 1)),
               "new build at same version")
        let invalid = [manifest(-1), manifest(Int.max), manifest(count: 0), manifest(count: 2),
                       manifest(version: "2..0"), manifest(version: "2.x"), manifest(id: "a/b"), manifest(build: 0),
                       manifest(schema: 2), manifest(digest: String(repeating: "g", count: 64))]
        expect(invalid.allSatisfy { !AppUpdater.validManifest($0) }, "invalid sizes, versions, IDs and digests")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpdateProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        func download(_ files: [String: Any], publicGist: Bool = false,
                      spec: ReleaseManifest = manifest()) async throws -> Data {
            UpdateProtocol.metadata = try JSONSerialization.data(withJSONObject: [
                "public": publicGist, "description": AppUpdater.releaseGistMarker, "files": files
            ])
            return try await AppUpdater.downloadAndAssembleZip(manifest: spec, token: "fake", session: session)
        }
        let key = "release-part-00.b64"
        let good = [key: ["content": "YWJj"]]
        let plain = try await download(good)
        expect(plain == Data("abc".utf8), "inline archive")
        do { _ = try await download(good, publicGist: true); fatalError("public channel accepted") }
        catch AppUpdateError.malformedReleaseGist { checked += 1 }
        let bad: [[String: Any]] = [
            ["release-part-01.b64": ["content": "YWJj"]],
            [key: ["content": "!WJj"]], [key: ["content": "YQ=="]],
            [key: ["content": "YWJj", "size": 5]],
            [key: ["truncated": true, "raw_url": "https://example.org/raw"]],
            [key: ["content": "YWJj"], "token-usage-device-test.json": [:]]
        ]
        for files in bad {
            do { _ = try await download(files); fatalError("malformed release accepted") }
            catch AppUpdateError.malformedReleaseGist { checked += 1 }
        }
        let bytes = Data(repeating: 42, count: (AppUpdater.chunkSizeChars / 4) * 3 + 1)
        let all = bytes.base64EncodedString()
        UpdateProtocol.raw = Data(all.suffix(4).utf8)
        let split = try await download([
            "release-part-01.b64": ["truncated": true, "raw_url": "https://gist.githubusercontent.com/test"],
            key: ["content": String(all.prefix(AppUpdater.chunkSizeChars))]
        ], spec: manifest(bytes.count, count: 2))
        expect(split == bytes && UpdateProtocol.rawWasAnonymous, "exact part order, anonymous raw download")
        if let path = CommandLine.arguments.dropFirst().first {
            let url = URL(fileURLWithPath: path)
            let bundle = Bundle(url: url)!
            let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as! String
            let build = Int(bundle.object(forInfoDictionaryKey: "CFBundleVersion") as! String)!
            expect(AppUpdater.matchesBundle(url, manifest: manifest(version: version, build: build)), "distribution bundle")
            expect(!AppUpdater.matchesBundle(url, manifest: manifest(version: version, build: build + 1)), "wrong build")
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
    static var rawWasAnonymous = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let isRaw = request.url!.host == "gist.githubusercontent.com"
        if isRaw { Self.rawWasAnonymous = request.value(forHTTPHeaderField: "Authorization") == nil }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: isRaw ? Self.raw : Self.metadata)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
