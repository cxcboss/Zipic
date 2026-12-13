import AppKit
import Foundation
import Testing
@testable import Zipic

/// This fixture has the shape of the public GitHub latest-release response.
private func release(_ tag: String = "v1.10.0", draft: Bool = false, prerelease: Bool = false,
                     name: String = "Zipic-arm64.zip", state: String = "uploaded", size: Int = 321,
                     download: String? = nil, duplicates: Int = 1) throws -> Data {
    let asset: [String: Any] = [
        "name": name, "state": state, "size": size,
        "browser_download_url": download ?? "https://github.com/cxcboss/Zipic/releases/download/\(tag)/\(name)"
    ]
    let checksum: [String: Any] = [
        "name": name + ".sha256", "state": "uploaded", "size": 96,
        "browser_download_url": "https://github.com/cxcboss/Zipic/releases/download/\(tag)/\(name).sha256"
    ]
    return try JSONSerialization.data(withJSONObject: [
        "tag_name": tag, "draft": draft, "prerelease": prerelease,
        "published_at": "2026-12-09T08:34:00Z",
        "assets": [checksum] + Array(repeating: asset, count: duplicates)
    ] as [String: Any])
}

private actor FakeFeed {
    var calls = 0
    let data: Data?
    init(_ data: Data?) { self.data = data }

    func fetch(_ version: String) throws -> ZipicUpdate? {
        calls += 1
        guard let data else { throw URLError(.notConnectedToInternet) }
        return try ZipicUpdate.parse(data, installed: version)
    }
}

@Suite("Update checks without network or browser")
@MainActor
struct UpdateTests {
    @Test func numericallyNewerAndOnlyCorrectAsset() throws {
        let parsed = try ZipicUpdate.parse(release(), installed: "1.9.99")
        let new = try #require(parsed)
        #expect(new.version == "1.10.0")
        #expect(new.downloadURL.absoluteString == "https://github.com/cxcboss/Zipic/releases/download/v1.10.0/Zipic-arm64.zip")
        #expect(try ZipicUpdate.parse(release("2.0.0"), installed: "1.99.99")?.version == "2.0.0")
        #expect(try ZipicUpdate.parse(release(), installed: "1.10.0") == nil)
        #expect(try ZipicUpdate.parse(release(duplicates: 0), installed: "1.10.0") == nil)
        #expect(try ZipicUpdate.parse(release(), installed: "2.0.0") == nil)
    }

    @Test func missingWrongAmbiguousOrUnpublishedPackagesNeverPrompt() throws {
        let base = "https://github.com/cxcboss/Zipic/releases/download/v1.10.0/Zipic-arm64.zip"
        let bad = try [
            release(draft: true), release(prerelease: true), release("v1.10.0-beta.1"),
            release("v1.10"), release("v1..0"), release("v1.02.3"), release("v1.+2.1"),
            release("v1.2.0/other"), release("v1.2.\n"), release("v1.2.０"),
            release("v999999999999999999999.0.0"), release(name: "Zipic-x86_64.zip"),
            release(name: "Zipic-arm64.zip.pkg"), release(state: "starter"), release(size: 0),
            release(duplicates: 0), release(duplicates: 2), release(download: "file:///tmp/app"),
            release(download: base + "?url=elsewhere"), release(download: base + "#fragment"),
            release(download: base.replacingOccurrences(of: "github.com", with: "github.com.invalid")),
            release(download: base.replacingOccurrences(of: "github.com", with: "name@github.com")),
            release(download: base.replacingOccurrences(of: "github.com", with: "github.com:444")),
            release(download: base.replacingOccurrences(of: "download/", with: "download/../")),
            release(download: base.replacingOccurrences(of: "Zipic/releases", with: "Other/releases")),
            release(download: base.replacingOccurrences(of: "github.com", with: "github.com@else.invalid")),
            release(download: base.replacingOccurrences(of: "https:", with: "http:")),
            release(download: base.replacingOccurrences(of: "cxcboss", with: "someone")),
            release(download: base.replacingOccurrences(of: "v1.10.0", with: "v1.11.0")),
            Data(repeating: 0x20, count: 524_289), Data([0xff])
        ]
        for payload in bad {
            #expect(throws: (any Error).self) {
                _ = try ZipicUpdate.parse(payload, installed: "1.0.0")
            }
        }
    }

    @Test func passiveChecksWaitForIdleAndDoNotRepeatAcrossLaunches() async throws {
        let id = "test.Zipic.Update." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let data = try release()
        let parsed = try ZipicUpdate.parse(data, installed: "1.2.0")
        let update = try #require(parsed)
        let feed = FakeFeed(data)
        func make() -> UpdateChecker {
            UpdateChecker(defaults: defaults, installed: "1.2.0") { try await feed.fetch($0) }
        }
        let checker = make()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var notices = [UpdateChecker.Notice]()
        var canPresentCalls = 0
        await checker.check(manual: false, now: now, canPresent: { false }) { notices.append($0) }
        #expect(await feed.calls == 0)
        // A compression starts between the request and response.
        await checker.check(manual: false, now: now, canPresent: {
            canPresentCalls += 1
            return canPresentCalls == 1
        }) { notices.append($0) }
        #expect(notices.isEmpty)
        #expect(await feed.calls == 1)
        await checker.check(manual: false, now: now, canPresent: { true }) { notices.append($0) }
        #expect(notices == [.available(update)])
        let restart = make()
        await restart.check(manual: false, now: now.addingTimeInterval(86_399), canPresent: { true }) { notices.append($0) }
        #expect(await feed.calls == 1)
        await restart.check(manual: false, now: now.addingTimeInterval(86_400), canPresent: { true }) { notices.append($0) }
        #expect(await feed.calls == 2)
        #expect(notices == [.available(update), .available(update)])
    }

    @Test func failedOrCurrentResultsSilentUnlessRequested() async throws {
        let id = "test.Zipic.Update." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let samples: [(Data?, UpdateChecker.Notice)] = [
            (nil, .failed), (try release(duplicates: 0), .failed), (try release("v1.2.0"), .current)
        ]
        for (data, expected) in samples {
            defaults.removePersistentDomain(forName: id)
            let feed = FakeFeed(data)
            let checker = UpdateChecker(defaults: defaults, installed: "1.2.0") { try await feed.fetch($0) }
            var notices = [UpdateChecker.Notice]()
            for _ in 0..<2 {
                await checker.check(manual: false, canPresent: { true }) { notices.append($0) }
            }
            #expect(notices.isEmpty)
            #expect(await feed.calls == 1)
            await checker.check(manual: true, canPresent: { false }) { notices.append($0) }
            #expect(notices == [expected])
            #expect(await feed.calls == 2)
        }
    }

    @Test func limitedOrRedirectedRequestsBackOffAndManualChecksGiveFeedback() async throws {
        let id = "test.Zipic.Update." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        for code in [302, 403, 429, 500] {
            defaults.removePersistentDomain(forName: id)
            let checker = UpdateChecker(defaults: defaults, installed: "1.2.0") { _ in
                let response = try #require(HTTPURLResponse(url: ZipicUpdate.endpoint,
                    statusCode: code, httpVersion: nil, headerFields: nil))
                try ZipicUpdate.validate(response)
                return nil
            }
            var notices = [UpdateChecker.Notice]()
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            await checker.check(manual: false, now: now, canPresent: { true }) { notices.append($0) }
            await checker.check(manual: false, now: now.addingTimeInterval(3600), canPresent: { true }) {
                notices.append($0)
            }
            #expect(defaults.double(forKey: "Zipic.UpdateCheck.attemptedAt") == now.timeIntervalSince1970)
            #expect(notices.isEmpty)
            await checker.check(manual: true, now: now, canPresent: { true }) { notices.append($0) }
            #expect(notices == [.failed])
        }
    }

    @Test func onlyUpdateNowHandsOffTheVerifiedDownloadOnce() async throws {
        let parsed = try ZipicUpdate.parse(release(), installed: "1.0.0")
        let update = try #require(parsed)
        var opened = [URL]()
        for notice in [UpdateChecker.Notice.current, .failed, .browserFailed] {
            await UpdateChecker.respond(to: notice, prompt: { _ in .alertFirstButtonReturn }) {
                opened.append($0); return true
            }
        }
        await UpdateChecker.respond(to: .available(update), prompt: { _ in .alertSecondButtonReturn }) {
            opened.append($0); return true
        }
        #expect(opened.isEmpty)
        await UpdateChecker.respond(to: .available(update), prompt: { _ in .alertFirstButtonReturn }) {
            opened.append($0); return true
        }
        #expect(opened == [update.downloadURL])
        var prompts = [UpdateChecker.Notice]()
        await UpdateChecker.respond(to: .available(update), prompt: {
            prompts.append($0); return .alertFirstButtonReturn
        }) {
            opened.append($0); return false
        }
        #expect(opened == [update.downloadURL, update.downloadURL])
        #expect(prompts == [.available(update), .browserFailed])
    }
}
