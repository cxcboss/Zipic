import Foundation

/// The only download we offer is a verified URL for this project's Apple Silicon build.
/// No release text, asset path, arbitrary URL or downloaded binary is ever executed.
struct ZipicUpdate: Equatable, Sendable {
    let version: String
    let downloadURL: URL

    private init(version: String, downloadURL: URL) {
        self.version = version
        self.downloadURL = downloadURL
    }

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let published_at: String?
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let state: String
            let size: Int
            let browser_download_url: String
        }
    }

    private static let assetName = "Zipic-arm64.zip"
    private static let maxResponseBytes = 512 * 1024

    /// Match the three numeric components enforced by build_app.sh. A GitHub tag may
    /// additionally have a leading v. Don't guess at nonrelease versions or channels.
    private static func components(_ value: String) throws -> [Int] {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw URLError(.cannotParseResponse) }
        return try parts.map { part in
            guard (part.count == 1 || part.first != "0"),
                  part.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = Int(part) else { throw URLError(.cannotParseResponse) }
            return number
        }
    }

    static func parse(_ data: Data, installed: String) throws -> ZipicUpdate? {
        guard data.count <= maxResponseBytes else { throw URLError(.dataLengthExceedsMaximum) }
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.draft, !release.prerelease, release.published_at?.isEmpty == false
        else { throw URLError(.cannotParseResponse) }
        let tag = release.tag_name
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard try components(installed).lexicographicallyPrecedes(components(version)) else { return nil }

        let matches = release.assets.filter { $0.name == assetName }
        let expected = "https://github.com/cxcboss/Zipic/releases/download/\(tag)/\(assetName)"
        guard matches.count == 1, let asset = matches.first, asset.state == "uploaded",
              asset.size > 0, asset.browser_download_url == expected,
              let url = URL(string: expected) else { throw URLError(.badServerResponse) }
        return ZipicUpdate(version: version, downloadURL: url)
    }

    static let endpoint = URL(string: "https://api.github.com/repos/cxcboss/Zipic/releases/latest")!

    static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == endpoint, http.expectedContentLength <= Int64(maxResponseBytes)
        else { throw URLError(.badServerResponse) }
    }

    static func latest(installed: String) async throws -> ZipicUpdate? {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Zipic", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        try validate(response)

        var body = Data()
        for try await byte in bytes {
            guard body.count < maxResponseBytes else { throw URLError(.dataLengthExceedsMaximum) }
            body.append(byte)
        }
        return try parse(body, installed: installed)
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
