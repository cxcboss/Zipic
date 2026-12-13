import Foundation
import Testing
import TuyaCore
@testable import Zipic

@MainActor
private struct Fixture {
    let root: URL
    let defaults: UserDefaults
    let suite: String

    init() throws {
        let id = UUID().uuidString
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Zipic-state-test-" + id)
        suite = "test.Zipic." + id
        defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }
    func dispose() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
    func svg(_ name: String, header: Bool = false) throws -> URL {
        let url = root.appendingPathComponent(name + ".svg")
        let comment = header ? "<!--" + String(repeating: "compressible ", count: 180) + "-->" : ""
        let xml = comment + "<svg width='80' height='40' xmlns='http://www.w3.org/2000/svg'><rect width='80' height='40'/></svg>"
        try Data(xml.utf8).write(to: url)
        return url
    }
    func state(compressor: @escaping SessionBackup.Compressor = { try await CompressionEngine.compress($0) }) -> AppState {
        .init(defaults: defaults, temporaryDirectory: root, compressor: compressor, preview: { _ in nil })
    }
}

private actor ThumbnailGate {
    var wait: CheckedContinuation<Void, Never>?
    func pause() async {
        await withCheckedContinuation { wait = $0 }
    }
    func resume() { wait?.resume(); wait = nil }
}

private struct ExpectedWait: Error {}
@MainActor
private func until(_ condition: @MainActor () async -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(10)
    while !(await condition()) {
        if clock.now > deadline { throw ExpectedWait() }
        try await Task.sleep(for: .milliseconds(5))
    }
}

private actor Gate {
    struct Call: Sendable {
        let name: String
        let quality: Double
    }
    private var hold: Set<String>
    private let commitBeforeWaiting: Bool
    private var waiters: [String: CheckedContinuation<Void, Never>] = [:]
    private(set) var calls: [Call] = []
    private var active = 0
    private(set) var peak = 0

    init(hold: Set<String> = [], commitBeforeWaiting: Bool = false) {
        self.hold = hold
        self.commitBeforeWaiting = commitBeforeWaiting
    }
    func run(_ req: CompressionRequest) async throws -> CompressionResult {
        let name = req.originalURL.lastPathComponent
        calls.append(.init(name: name, quality: req.settings.qualityLevel))
        active += 1; peak = max(peak, active)
        defer { active -= 1 }
        let dest = req.originalURL.deletingPathExtension().appendingPathExtension("test-copy")
        if commitBeforeWaiting { try Data("written".utf8).write(to: dest) }
        if hold.contains(name) { await withCheckedContinuation { waiters[name] = $0 } }
        if !commitBeforeWaiting { try Task.checkCancellation() }
        return .init(sourceURL: req.originalURL, destinationURL: dest, originalSize: 4096, outputSize: 1024,
                     pixelWidth: 20, pixelHeight: 10, codec: .svg, note: nil)
    }
    func release(_ name: String) {
        hold.remove(name)
        waiters.removeValue(forKey: name)?.resume()
    }
}

@MainActor
private func arm(_ state: AppState) throws {
    state.requestSaveMode(.overwriteOriginal)
    guard case .overwrite? = state.prompt else { throw ExpectedWait() }
    #expect(state.settings.saveMode != .overwriteOriginal)
    state.confirm(.overwrite)
    #expect(state.settings.saveMode == .overwriteOriginal)
}

@Suite("Native queue and session recovery")
@MainActor
struct AppStateTests {
    @Test func legacyOverwriteRequiresConfirmationEachSession() throws {
        let f = try Fixture(); defer { f.dispose() }
        #expect(f.state().settings.saveMode == .originalFolder)
        let old = CompressionSettings(qualityLevel: 8, outputFormat: .png, saveMode: .overwriteOriginal)
        f.defaults.set(try JSONEncoder().encode(old), forKey: AppState.settingsKey)
        let a = f.state()
        #expect(a.settings.saveMode == .originalFolder)
        #expect(a.settings.outputFormat == .png && a.settings.qualityLevel == 8)
        a.requestSaveMode(.overwriteOriginal)
        a.prompt = nil // dismiss native dialog
        #expect(a.settings.saveMode == .originalFolder)
        try arm(a)
        a.setting(\.qualityLevel).wrappedValue = 9
        let reopened = f.state()
        #expect(reopened.settings.saveMode == .originalFolder && reopened.settings.qualityLevel == 9)
    }

    @Test func appendingSnapshotsSettingsAndDoesNotStrandPendingRows() async throws {
        let f = try Fixture(); defer { f.dispose() }
        let a = try f.svg("a"), b = try f.svg("b"), c = try f.svg("c")
        let gate = Gate(hold: ["a.svg"])
        let s = f.state { try await gate.run($0) }
        s.setting(\.qualityLevel).wrappedValue = 2
        s.importFiles(with: [a, b, b])
        try await until { await gate.calls.count == 1 }
        #expect(s.jobs.map(\.state) == [.processing, .pending])
        s.clearJobs() // must be a no-op while active
        s.recompressAll()
        s.setting(\.qualityLevel).wrappedValue = 9
        s.importFiles(with: [b, c, c, f.root.appendingPathComponent("skip.txt")])
        #expect(s.batchCount == 3 && s.finishedCount == 0)
        await gate.release("a.svg")
        try await until { !s.isBusy }
        let calls = await gate.calls
        #expect(calls.map(\.name) == ["a.svg", "b.svg", "c.svg"])
        #expect(calls.map(\.quality) == [2, 2, 9])
        #expect(await gate.peak == 1)
        #expect(s.finishedCount == 3 && s.jobs.allSatisfy { $0.state == .completed })
        // Engine output metadata must win over the 80×40 source inspection.
        try await Task.sleep(for: .milliseconds(30))
        #expect(s.jobs.allSatisfy { $0.dimensionsText == "20 × 10" })
        let formatter = ByteCountFormatter(); formatter.countStyle = .file
        #expect(s.jobs[0].originalSizeText == formatter.string(fromByteCount: 4096))
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: f.root.path)).contains { $0.hasPrefix("ZipicSession-") })
    }

    @Test func stopPreservesCompletedRowsAndCanRetry() async throws {
        let f = try Fixture(); defer { f.dispose() }
        let files = try ["a", "b", "c"].map { try f.svg($0) }
        let gate = Gate(hold: ["b.svg"])
        let s = f.state { try await gate.run($0) }
        s.importFiles(with: files)
        try await until { await gate.calls.count == 2 }
        #expect(s.finishedCount == 1)
        s.stop()
        #expect(s.jobs[2].state == .cancelled)
        #expect(s.isCompressing && s.isStopping)
        await gate.release("b.svg")
        try await until { !s.isBusy }
        #expect(s.jobs.map(\.state) == [.completed, .cancelled, .cancelled])
        #expect(s.finishedCount == 1 && s.batchCount == 3)
        s.recompressAll()
        try await until { !s.isBusy }
        #expect(s.jobs.allSatisfy { $0.state == .completed })
        #expect(s.finishedCount == 3 && s.batchCount == 3)
    }

    @Test func stopAfterCommitDoesNotHideOutputOrDropLaterImports() async throws {
        let f = try Fixture(); defer { f.dispose() }
        let a = try f.svg("a"), b = try f.svg("b"), c = try f.svg("c")
        let gate = Gate(hold: ["a.svg"], commitBeforeWaiting: true)
        let s = f.state { try await gate.run($0) }
        s.importFiles(with: [a,b])
        try await until { await gate.calls.count == 1 }
        s.stop()
        s.importFiles(with: [c]) // separate, explicitly requested work while old call returns
        await gate.release("a.svg")
        try await until { !s.isBusy }
        #expect(s.jobs.map(\.state) == [.completed, .cancelled, .completed])
        #expect(s.finishedCount == 1 && s.batchCount == 1)
        let realOutput = try #require(s.jobs[0].outputURL)
        #expect(try Data(contentsOf: realOutput) == Data("written".utf8))
        #expect(await gate.calls.map(\.name) == ["a.svg", "c.svg"])
    }

    @Test func aStalledThumbnailCannotBlockCompression() async throws {
        let f = try Fixture(); defer { f.dispose() }
        let gate = ThumbnailGate()
        let state = AppState(defaults: f.defaults, temporaryDirectory: f.root,
                             preview: { _ in await gate.pause(); return nil })
        state.importFiles(with: [try f.svg("slow-preview", header: true)])
        try await until { await gate.wait != nil }
        try await until { !state.isBusy }
        #expect(state.jobs[0].state == .completed)
        #expect(state.jobs[0].dimensionsText == "80 × 40")
        await gate.resume()
        #expect(state.jobs[0].dimensionsText == "80 × 40")
    }

    @Test func stopBeforeFirstWorkerSettlesEveryRow() async throws {
        let f = try Fixture(); defer { f.dispose() }
        let gate = Gate()
        let s = f.state { try await gate.run($0) }
        s.importFiles(with: [try f.svg("a"), try f.svg("b")])
        s.stop()
        try await until { !s.isBusy }
        #expect(s.jobs.map(\.state) == [.cancelled, .cancelled])
        #expect(await gate.calls.isEmpty)
    }

    @Test func realEngineBackupAndRestoreRoundTrip() async throws {
        let f = try Fixture(); defer { f.dispose() }
        let file = try f.svg("actual", header: true)
        let original = try Data(contentsOf: file)
        let s = f.state()
        try arm(s)
        s.importFiles(with: [file])
        try await until { !s.isBusy }
        let item = try #require(s.jobs.first), point = try #require(item.restorePoint)
        #expect(item.state == .completed)
        #expect(try Data(contentsOf: file).count < original.count)
        #expect(try Data(contentsOf: point.backupURL) == original)
        let savedDigest = try SessionBackup.digest(of: file)
        #expect(savedDigest == point.outputDigest)
        s.clearJobs()
        guard case .clearBackups? = s.prompt else { throw ExpectedWait() }
        s.prompt = nil
        #expect(s.jobs.count == 1 && FileManager.default.fileExists(atPath: point.backupURL.path))
        s.requestRestore(item)
        guard case let .restore(id)? = s.prompt else { throw ExpectedWait() }
        s.confirm(.restore(id))
        try await until { !s.isBusy }
        #expect(item.state == .restored)
        #expect(item.restorePoint == nil)
        #expect(try Data(contentsOf: file) == original)
        #expect(!FileManager.default.fileExists(atPath: point.backupURL.path))
    }

    @Test func laterExternalEditsAreKeptAndRecoveryCopyStillAvailable() async throws {
        let f = try Fixture(); defer { f.dispose() }
        let file = try f.svg("external", header: true), original = try Data(contentsOf: file)
        let s = f.state(); try arm(s); s.importFiles(with: [file])
        try await until { !s.isBusy }
        let item = try #require(s.jobs.first), point = try #require(item.restorePoint)
        let newer = Data("<svg width='79' height='33'/>".utf8)
        try newer.write(to: file, options: .atomic)
        s.requestRestore(item); s.confirm(.restore(item.id))
        try await until { !s.isBusy }
        guard case .notice? = s.prompt else { throw ExpectedWait() }
        #expect(try Data(contentsOf: file) == newer)
        #expect(try Data(contentsOf: point.backupURL) == original)
        s.prompt = nil
        s.recompressAll()
        try await until { !s.isBusy }
        guard case .failed = item.state else { throw ExpectedWait() }
        #expect(try Data(contentsOf: file) == newer)
        #expect(item.restorePoint?.backupURL == point.backupURL)
    }

    @Test func modifiedRecoveryCopyCannotOverwriteSource() async throws {
        let f = try Fixture(); defer { f.dispose() }
        let file = try f.svg("tampered", header: true)
        let s = f.state(); try arm(s); s.importFiles(with: [file]); try await until { !s.isBusy }
        let item = try #require(s.jobs.first), point = try #require(item.restorePoint)
        let compressed = try Data(contentsOf: file)
        try Data("corrupt backup".utf8).write(to: point.backupURL, options: .atomic)
        s.requestRestore(item); s.confirm(.restore(item.id)); try await until { !s.isBusy }
        guard case .notice? = s.prompt else { throw ExpectedWait() }
        #expect(try Data(contentsOf: file) == compressed)
        #expect(item.restorePoint != nil)
    }

    @Test func precommitCheckKeepsAnEditMadeAfterBackup() async throws {
        let f = try Fixture(); defer { f.dispose() }
        let file = try f.svg("race", header: true)
        let changed = Data("<svg width='19' height='24'/>".utf8)
        let s = f.state { request in
            try changed.write(to: request.originalURL, options: .atomic)
            return try await CompressionEngine.compress(request)
        }
        try arm(s); s.importFiles(with: [file]); try await until { !s.isBusy }
        let item = try #require(s.jobs.first)
        guard case .failed = item.state else { throw ExpectedWait() }
        #expect(try Data(contentsOf: file) == changed)
        #expect(item.restorePoint == nil)
    }

    @Test func keptAndLargerOutputsHaveTruthfulRows() async throws {
        let f = try Fixture(); defer { f.dispose() }
        let file = try f.svg("small")
        let s = f.state(); s.importFiles(with: [file]); try await until { !s.isBusy }
        let item = try #require(s.jobs.first)
        #expect(item.state == .kept && item.savedText == "—")
        #expect(item.originalSizeText == item.outputSizeText && item.outputURL == file)
        let prior = try Data(contentsOf: file)
        s.optionalIntBinding(\.maxWidth).wrappedValue = "40"
        s.recompressAll(); try await until { !s.isBusy }
        #expect(item.state == .completed && item.outputURL != file)
        let destination = try #require(item.outputURL), output = try Data(contentsOf: destination)
        #expect(output.count > prior.count)
        #expect(item.savedText == AppStrings.sizeChange(original: Int64(prior.count), output: Int64(output.count)))
        #expect(item.dimensionsText == "40 × 20")
        #expect(try Data(contentsOf: file) == prior)
    }
}

private extension Fixture {
    func png(_ name: String) throws -> URL {
        // A generated 4 × 3 RGB image, no external fixtures.
        let bytes = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAQAAAADCAIAAAA7ljmRAAAAEElEQVR4nGMI8jWEIwacHAC/0wnBi55ylgAAAABJRU5ErkJggg=="))
        let file = root.appendingPathComponent(name + ".png")
        try bytes.write(to: file)
        return file
    }

    func concurrent(_ gate: Gate, memory: UInt64 = 256 << 20) -> AppState {
        AppState(defaults: defaults, temporaryDirectory: root,
                 compressor: { try await gate.run($0) }, preview: { _ in nil },
                 limits: .init(workers: 2, memory: memory))
    }
}

extension AppStateTests {
    @Test func boundedWorkersKeepRowsInOrderAndCanAppend() async throws {
        let f = try Fixture(); defer { f.dispose() }
        let files = try ["a", "b", "c"].map { try f.png($0) }
        let gate = Gate(hold: ["a.png", "b.png"])
        let s = f.concurrent(gate)
        s.importFiles(with: files)
        try await until { await gate.calls.count == 2 }
        #expect(s.jobs.map(\.state) == [.processing, .processing, .pending])
        s.setting(\.qualityLevel).wrappedValue = 9
        s.importFiles(with: [files[0], try f.png("d")])
        await gate.release("b.png")
        try await until { s.finishedCount == 3 }
        #expect(s.jobs.map(\.state) == [.processing, .completed, .completed, .completed])
        await gate.release("a.png")
        try await until { !s.isBusy }
        let calls = await gate.calls
        #expect(calls.map(\.quality).sorted() == [3, 3, 3, 9])
        #expect(await gate.peak == 2)
        #expect(s.finishedCount == 4 && s.batchCount == 4)
    }

    @Test func stopCancelsEveryActiveWorkerAndClearsDuplicateIndex() async throws {
        let f = try Fixture(); defer { f.dispose() }
        let files = try ["a", "b", "c"].map { try f.png($0) }
        let gate = Gate(hold: ["a.png", "b.png"])
        let s = f.concurrent(gate)
        s.importFiles(with: files)
        try await until { await gate.calls.count == 2 }
        s.stop()
        s.importFiles(with: [try f.png("d")])
        #expect(s.isStopping)
        await gate.release("a.png")
        await gate.release("b.png")
        try await until { !s.isBusy }
        #expect(s.jobs.map(\.state) == [.cancelled, .cancelled, .cancelled, .completed])
        #expect(s.finishedCount == 1 && s.batchCount == 1)
        s.clearJobs()
        s.importFiles(with: files)
        try await until { !s.isBusy }
        #expect(s.jobs.count == 3 && s.finishedCount == 3)
    }

    @Test func cancelledMemoryWaitersDoNotPreventRetry() async throws {
        let f = try Fixture(); defer { f.dispose() }
        let files = try ["a", "b"].map { try f.png($0) }
        let gate = Gate(hold: ["a.png", "b.png"])
        let s = f.concurrent(gate, memory: 1)
        s.importFiles(with: files)
        try await until { await gate.calls.count == 1 }
        try await Task.sleep(for: .milliseconds(25))
        #expect(s.jobs.filter { $0.state == .processing }.count == 1)
        s.stop()
        await gate.release("a.png")
        await gate.release("b.png")
        try await until { !s.isBusy }
        #expect(s.jobs.map(\.state) == [.cancelled, .cancelled])
        s.recompressAll()
        try await until { !s.isBusy }
        #expect(s.finishedCount == 2)
        #expect(await gate.peak == 1)
    }

    @Test func overwriteAlwaysRunsAlone() async throws {
        let f = try Fixture(); defer { f.dispose() }
        let files = try ["a", "b"].map { try f.png($0) }
        let gate = Gate(hold: ["a.png"])
        let s = f.concurrent(gate)
        try arm(s)
        s.importFiles(with: files)
        try await until { await gate.calls.count == 1 }
        #expect(s.jobs.map(\.state) == [.processing, .pending])
        await gate.release("a.png")
        try await until { !s.isBusy }
        #expect(await gate.peak == 1)
        #expect(s.finishedCount == 2)
    }

    @Test func identicalOutputStemsAreSerializedEvenForDifferentFolders() async throws {
        let f = try Fixture(); defer { f.dispose() }
        let file = try f.png("same")
        let sub = f.root.appendingPathComponent("copy")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        let other = sub.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: other)
        let s = AppState(defaults: f.defaults, temporaryDirectory: f.root, preview: { _ in nil },
                         limits: .init(workers: 2, memory: 64 << 20))
        s.setting(\.saveMode).wrappedValue = .customFolder
        s.setting(\.customDirectory).wrappedValue = f.root
        s.setting(\.outputFormat).wrappedValue = .jpg
        s.importFiles(with: [file, other])
        try await until { !s.isBusy }
        #expect(s.jobs.compactMap { $0.outputURL?.lastPathComponent } ==
                ["same-compressed.jpg", "same-compressed-2.jpg"])
        #expect(try Data(contentsOf: file) == Data(contentsOf: other))
    }

    @Test func oversizedDimensionsCannotOverflowMemoryEstimate() {
        let limits = CompressionLimits(workers: 123, memory: .max)
        #expect(limits.workers == 8)
        #expect(limits.estimate(nil) == limits.memory)
        for (w, h, size) in [(Int.max, 2, Int64(0)), (1, Int.max, 7), (16, 32, Int64.max)] {
            let info = ImageMetadata(pixelWidth: w, pixelHeight: h, fileSize: size, isAnimated: false, sourceFormat: .png)
            #expect(limits.estimate(info) == limits.memory)
        }
    }
}
