// Copied by compare.py into disposable, identical Release test targets.
// This driver never ships inside Zipic.app and reads only generated fixtures.
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import Testing
import TuyaCore
@testable import Zipic

private func uptime() -> Double { ProcessInfo.processInfo.systemUptime }

private func digest(_ file: URL) throws -> String {
    let data = try Data(contentsOf: file)
    return Data(SHA256.hash(data: data)).base64EncodedString()
}

private struct Measurement: Encodable {
    let name: String
    let seconds: Double
    let admission: Double
    let longestMainTick: Double
    let fingerprints: [String]
}

@Test @MainActor
func zipicQueueProfile() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let job = env["ZIPIC_COMPARISON_DIRECTORY"] else { return }
    let work = URL(fileURLWithPath: job)
    let photos = work.appendingPathComponent("photos", isDirectory: true)
    let inputs = (0..<8).map { photos.appendingPathComponent("frame-\($0)." + ($0.isMultiple(of: 2) ? "jpg" : "png")) }
    let original = try inputs.map(digest)
    let suite = "zipic.fixture." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var result: [Measurement] = []

    for (name, indices, settings) in [
        ("single", [0], CompressionSettings()),
        ("batch", Array(0..<8), CompressionSettings(outputFormat: .jpg)),
        ("target", [1], CompressionSettings(compressionMode: .targetSize, targetSizeKB: 64, outputFormat: .jpg))
    ] {
        defaults.set(try JSONEncoder().encode(settings), forKey: AppState.settingsKey)
        let state = AppState(defaults: defaults, temporaryDirectory: work)
        let files = indices.map { inputs[$0] }
        let start = uptime()
        state.importFiles(with: files)
        let submitted = uptime()
        var tick = submitted, worst = 0.0
        while state.isBusy {
            try #require(tick - start < 90)
            try await Task.sleep(for: .milliseconds(3))
            let now = uptime()
            worst = max(worst, now - tick)
            tick = now
        }
        let end = uptime()
        try #require(state.jobs.count == files.count && state.finishedCount == files.count)
        var marks: [String] = []
        for (i, item) in state.jobs.enumerated() {
            try #require(item.sourceURL == files[i])
            try #require(item.state == .completed || item.state == .kept)
            let destination = try #require(item.outputURL)
            let source = try #require(CGImageSourceCreateWithURL(destination as CFURL, nil))
            let pixels = try #require(CGImageSourceCreateImageAtIndex(source, 0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary))
            try #require(CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete)
            let uti = try #require(CGImageSourceGetType(source))
            try #require(uti as String == "public.jpeg")
            if name != "target" { try #require(pixels.width == 2048 && pixels.height == 1360) }
            let bytes = try Data(contentsOf: destination).count
            if name == "target" { try #require(bytes <= 64 * 1024) }
            let mode = (item.state == .kept) ? "kept" : "written"
            marks.append("\(mode):\(pixels.width)x\(pixels.height):\(bytes):" + (try digest(destination)))
            if destination != files[i] {
                try #require(destination.deletingLastPathComponent().standardizedFileURL == photos.standardizedFileURL)
                try #require(destination.lastPathComponent == files[i].deletingPathExtension().lastPathComponent + "-compressed.jpg")
                try FileManager.default.removeItem(at: destination)
            }
        }
        let retained = try inputs.map(digest)
        try #require(retained == original)
        result.append(.init(name: name, seconds: end - start, admission: submitted - start,
                            longestMainTick: worst, fingerprints: marks))
    }

    // An interaction-only timing, deliberately excluded from compression speed.
    // Pre-populate 512 distinct paths and re-drop the last path 50 times on
    // the same actor before the first background job is submitted.
    let queue = AppState(defaults: defaults, temporaryDirectory: work, preview: { _ in nil })
    let copies = (0..<512).map { work.appendingPathComponent("duplicates/\($0).jpg") }
    queue.importFiles(with: copies)
    let start = uptime()
    for _ in 0..<50 { queue.importFiles(with: [copies[511]]) }
    let elapsed = uptime() - start
    try #require(queue.jobs.count == 512)
    queue.stop()
    result.append(.init(name: "duplicate-50", seconds: elapsed, admission: 0, longestMainTick: 0, fingerprints: []))

    var usage = rusage()
    let status = getrusage(0, &usage)
    try #require(status == 0)
    let record = try JSONEncoder().encode(result)
    try record.write(to: work.appendingPathComponent("run.json"), options: .atomic)
    try String(usage.ru_maxrss).write(to: work.appendingPathComponent("maxrss.txt"), atomically: true, encoding: .utf8)
}
