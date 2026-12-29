import CryptoKit
import Foundation

/// The only input to the updater is the public, stable Release of this repository.
/// No release body, arbitrary download URL, device identifier or Gist token is needed.
struct GitHubRelease: Equatable, Sendable {
    let version: String
    let assetID: Int64
    let size: Int
    let sha256: String

    static let repository = "vamdivd/TokenUsageMonitor"
    static let api = "https://api.github.com/repos/\(repository)/releases"
    static let maxSize = 64 * 1024 * 1024

    private struct Metadata: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
        struct Asset: Decodable {
            let name: String
            let id: Int64
            let size: Int
            let digest: String?
            let state: String
        }
    }

    private static func parts(_ text: String) -> [Int]? {
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3, fields.allSatisfy({ part in
            !part.isEmpty && part.count <= 9 && (part == "0" || part.first != "0") &&
            part.allSatisfy { $0.isASCII && $0.isNumber }
        }) else { return nil }
        return fields.compactMap { Int($0) }
    }

    static func newer(_ version: String, than local: String) -> Bool {
        guard let remote = parts(version), let installed = parts(local) else { return false }
        return installed.lexicographicallyPrecedes(remote)
    }

    static func decode(_ data: Data, installed: String) throws -> Self? {
        guard let meta = try? JSONDecoder().decode(Metadata.self, from: data),
              !meta.draft, !meta.prerelease, meta.tag_name.hasPrefix("v") else {
            throw AppUpdateError.invalidRelease
        }
        let version = String(meta.tag_name.dropFirst())
        guard parts(version) != nil, parts(installed) != nil else { throw AppUpdateError.invalidRelease }
        guard newer(version, than: installed) else { return nil }
        let files = meta.assets.filter { $0.name == "TokenUsageMonitor-\(version)-Universal.dmg" }
        guard files.count == 1, let file = files.first, file.state == "uploaded", file.id > 0,
              (1...maxSize).contains(file.size), let hash = file.digest, hash.hasPrefix("sha256:") else {
            throw AppUpdateError.missingAsset
        }
        let digest = hash.dropFirst(7)
        guard digest.count == 64, digest.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw AppUpdateError.invalidRelease
        }
        return Self(version: version, assetID: file.id, size: file.size, sha256: digest.lowercased())
    }

    func matches(_ data: Data) -> Bool {
        data.count == size && SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256
    }
}

/// Use an isolated anonymous session even on Macs connected to private device sync.
private final class ReleaseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, ReleaseClient.allowed(url) else { completionHandler(nil); return }
        completionHandler(request)
    }
}

struct ReleaseClient: Sendable {
    static func allowed(_ url: URL) -> Bool {
        let allowedHosts = ["api.github.com", "github.com", "release-assets.githubusercontent.com",
                            "objects.githubusercontent.com"]
        return url.scheme == "https" && url.user == nil && url.password == nil &&
            (url.port == nil || url.port == 443) && allowedHosts.contains(url.host?.lowercased() ?? "")
    }

    private static let anonymous: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 180
        return URLSession(configuration: config, delegate: ReleaseRedirects(), delegateQueue: nil)
    }()

    private let session: URLSession
    init(session: URLSession? = nil) { self.session = session ?? Self.anonymous }

    private func fetch(_ endpoint: String, accept: String, limit: Int) async throws -> Data {
        let url = URL(string: GitHubRelease.api + endpoint)!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("TokenUsageMonitor/\(AppUpdater.currentVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, let final = http.url, Self.allowed(final) else {
            throw AppUpdateError.invalidRelease
        }
        guard http.statusCode == 200 else { throw AppUpdateError.httpError(http.statusCode) }
        guard response.expectedContentLength <= Int64(limit) else { throw AppUpdateError.wrongSize }
        var data = Data()
        if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
        for try await byte in bytes {
            guard data.count < limit else { throw AppUpdateError.wrongSize }
            data.append(byte)
        }
        return data
    }

    func latest(installed: String) async throws -> GitHubRelease? {
        let data = try await fetch("/latest", accept: "application/vnd.github+json", limit: 2 * 1024 * 1024)
        return try GitHubRelease.decode(data, installed: installed)
    }

    func download(_ release: GitHubRelease) async throws -> Data {
        let data = try await fetch("/assets/\(release.assetID)", accept: "application/octet-stream", limit: release.size)
        guard release.matches(data) else { throw AppUpdateError.checksumMismatch }
        return data
    }
}
