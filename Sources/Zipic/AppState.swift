import AppKit
import Combine
import Foundation
import SwiftUI
import TuyaCore
import UniformTypeIdentifiers

@MainActor
final class CompressionItem: ObservableObject, Identifiable {
    enum State: Equatable {
        case pending, processing, completed, kept, cancelled, restored, failed(String)

        var text: String {
            switch self {
            case .pending: AppStrings.pending
            case .processing: AppStrings.processing
            case .completed: AppStrings.completed
            case .kept: AppStrings.kept
            case .cancelled: AppStrings.cancelled
            case .restored: AppStrings.restored
            case .failed: AppStrings.failed
            }
        }
        var tint: Color {
            switch self {
            case .processing: .accentColor
            case .completed, .restored: .green
            case .failed: .red
            default: .secondary
            }
        }
    }

    let id = UUID()
    let sourceURL: URL
    @Published fileprivate(set) var restorePoint: RestorePoint?
    @Published fileprivate(set) var preview: NSImage?
    @Published fileprivate(set) var dimensionsText = "—"
    @Published fileprivate(set) var originalSizeText = "—"
    @Published fileprivate(set) var outputSizeText = "—"
    @Published fileprivate(set) var savedText = "—"
    @Published fileprivate(set) var noteText: String?
    @Published fileprivate(set) var state: State = .pending
    @Published fileprivate(set) var outputURL: URL?

    init(sourceURL: URL) { self.sourceURL = sourceURL }
}

@MainActor
final class AppState: ObservableObject {
    enum Prompt: Identifiable {
        case overwrite, clearBackups, restore(UUID), notice(String)

        var id: String {
            switch self {
            case .overwrite: "overwrite"
            case .clearBackups: "clear"
            case let .restore(id): "restore-\(id)"
            case let .notice(text): "notice-\(text)"
            }
        }
    }

    typealias Preview = @Sendable (URL) async -> NSImage?
    static let settingsKey = "Zipic.Settings"
    @Published private(set) var settings: CompressionSettings {
        didSet {
            if settings != oldValue { Self.persist(settings, to: defaults) }
        }
    }
    @Published private(set) var jobs: [CompressionItem] = []
    @Published var showExtendedSettings = true
    @Published private(set) var isCompressing = false
    @Published private(set) var isStopping = false
    @Published private(set) var isRestoring = false
    @Published private(set) var finishedCount = 0
    @Published private(set) var batchCount = 0
    @Published var prompt: Prompt?

    private struct Entry {
        let item: CompressionItem
        let settings: CompressionSettings
    }
    private var imported: Set<URL> = []
    private var queue: [Entry] = []
    private var cursor = 0
    private var previewQueue: [CompressionItem] = []
    private var previewCursor = 0
    private var previewsRunning = false
    private struct Worker {
        let task: Task<WorkOutcome, Error>
        let name: String
        let exclusive: Bool
    }
    private struct Reservation {
        let id: UUID
        let bytes: UInt64
        let ready: CheckedContinuation<Void, Never>
    }
    private let limits: CompressionLimits
    private var workers: [UUID: Worker] = [:]
    private var reservations: [Reservation] = []
    private var allocated: [UUID: UInt64] = [:]
    private let defaults: UserDefaults
    private let formatter = ByteCountFormatter()
    private let directory: URL
    private let compressor: SessionBackup.Compressor?
    private let previewLoader: Preview

    init(defaults: UserDefaults = .standard, temporaryDirectory: URL = FileManager.default.temporaryDirectory,
         compressor: SessionBackup.Compressor? = nil,
         preview: @escaping Preview = { await CompressionEngine.loadPreview(at: $0, maxPixelSize: 192) },
         limits: CompressionLimits = .current) {
        self.limits = limits
        self.defaults = defaults
        self.compressor = compressor
        self.previewLoader = preview
        self.directory = temporaryDirectory.appendingPathComponent("ZipicSession-\(UUID().uuidString)", isDirectory: true)
        self.formatter.countStyle = .file
        var initial = defaults.data(forKey: Self.settingsKey)
            .flatMap { try? JSONDecoder().decode(CompressionSettings.self, from: $0) } ?? CompressionSettings()
        // Migrate v1.0.1 without silently arming its destructive preference.
        if initial.saveMode == .overwriteOriginal {
            initial.saveMode = .originalFolder
            Self.persist(initial, to: defaults)
        }
        self.settings = initial
    }

    deinit {
        let directory = directory
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: directory) }
    }

    private static func persist(_ settings: CompressionSettings, to defaults: UserDefaults) {
        var safe = settings
        if safe.saveMode == .overwriteOriginal { safe.saveMode = .originalFolder }
        guard let data = try? JSONEncoder().encode(safe) else { return }
        defaults.set(data, forKey: settingsKey)
    }

    var isBusy: Bool { isCompressing || isRestoring }
    var summaryText: String {
        if isRestoring { return AppStrings.restoring }
        if isCompressing { return AppStrings.progress(finishedCount, batchCount) }
        return ZipicL10n.imageCount(jobs.count)
    }

    func setting<Value>(_ key: WritableKeyPath<CompressionSettings, Value>) -> Binding<Value> {
        Binding(get: { self.settings[keyPath: key] }, set: { self.settings[keyPath: key] = $0 })
    }
    var saveMode: Binding<SaveMode> {
        Binding(get: { self.settings.saveMode }, set: { self.requestSaveMode($0) })
    }
    func requestSaveMode(_ mode: SaveMode) {
        guard mode != settings.saveMode else { return }
        if mode == .overwriteOriginal { prompt = .overwrite } else { settings.saveMode = mode }
    }
    func confirm(_ action: Prompt) {
        prompt = nil
        switch action {
        case .overwrite: settings.saveMode = .overwriteOriginal
        case .clearBackups: discardJobs()
        case let .restore(id):
            if let item = jobs.first(where: { $0.id == id }) { restore(item) }
        case .notice: break
        }
    }

    func importFiles(with urls: [URL]) {
        let items = urls.filter { $0.isFileURL && Self.isSupportedFile($0) && imported.insert($0.standardizedFileURL).inserted }
            .map { CompressionItem(sourceURL: $0) }
        guard !items.isEmpty else { return }
        jobs += items
        queuePreviews(items)
        enqueue(items)
    }

    // One best-effort thumbnail at a time. Quick Look may wait on a system
    // extension, but that must never hold up compression or cancellation.
    private func queuePreviews(_ items: [CompressionItem]) {
        previewQueue += items
        guard !previewsRunning else { return }
        previewsRunning = true
        let loader = previewLoader
        Task { [weak self] in
            while let next = self?.takePreview() {
                let url = next.restorePoint?.backupURL ?? next.sourceURL
                let image = await Task.detached(priority: .utility) { await loader(url) }.value
                // Only the thumbnail changes; input/output metrics are owned by the queue.
                next.preview = image
            }
        }
    }

    private func takePreview() -> CompressionItem? {
        guard previewCursor < previewQueue.count else {
            previewQueue.removeAll()
            previewCursor = 0
            previewsRunning = false
            return nil
        }
        defer { previewCursor += 1 }
        return previewQueue[previewCursor]
    }

    func clearJobs() {
        guard !isBusy else { return }
        if jobs.contains(where: { $0.restorePoint != nil }) { prompt = .clearBackups }
        else { discardJobs() }
    }
    private func discardJobs() {
        guard !isBusy else { return }
        let backups = jobs.compactMap { $0.restorePoint?.backupURL }
        jobs.removeAll()
        imported.removeAll()
        previewQueue.removeAll()
        previewCursor = 0
        finishedCount = 0
        batchCount = 0
        Task.detached(priority: .utility) { for backup in backups { try? FileManager.default.removeItem(at: backup) } }
    }

    func recompressAll() {
        guard !isBusy, !jobs.isEmpty else { return }
        enqueue(jobs)
    }

    private func enqueue(_ items: [CompressionItem]) {
        if !isCompressing && queue.isEmpty { finishedCount = 0; batchCount = 0 }
        let snapshot = settings
        for item in items {
            item.state = .pending
            item.outputURL = nil
            item.outputSizeText = "—"
            item.savedText = "—"
            item.noteText = nil
            queue.append(.init(item: item, settings: snapshot))
        }
        batchCount += items.count
        startQueueIfReady()
    }

    private func startQueueIfReady() {
        guard !isRestoring, cursor < queue.count else { return }
        if !isCompressing { isCompressing = true }
        // Defer the first launch so an immediate Stop can settle every row.
        Task { schedule() }
    }

    func stop() {
        guard isCompressing else { return }
        isStopping = true
        for entry in queue.dropFirst(cursor) { entry.item.state = .cancelled }
        queue.removeAll()
        cursor = 0
        for worker in workers.values { worker.task.cancel() }
        let waiting = reservations
        reservations.removeAll()
        for reservation in waiting { reservation.ready.resume() }
        // Later imports wait until this generation has reported every commit.
        if workers.isEmpty { schedule() }
    }

    private func schedule() {
        guard isCompressing, !isRestoring else { return }
        if isStopping {
            guard workers.isEmpty else { return }
            isStopping = false
            if !queue.isEmpty {
                // These imports arrived while the previous generation drained.
                // Its committed rows are still shown, but not in this progress bar.
                finishedCount = 0
                batchCount = queue.count
            }
        }
        while cursor < queue.count && workers.count < limits.workers {
            let entry = queue[cursor], item = entry.item, url = item.sourceURL
            let snapshot = entry.settings, previous = item.restorePoint
            // Preserve FIFO for identical output stems. Each separate copy is
            // still committed with RENAME_EXCL, including cross-process races.
            let name = url.deletingPathExtension().lastPathComponent.lowercased()
            let exclusive = snapshot.saveMode == .overwriteOriginal || previous != nil
                || ["svg", "gif"].contains(url.pathExtension.lowercased())
            if !workers.isEmpty && (exclusive || workers.values.contains(where: { $0.exclusive || $0.name == name })) {
                return
            }
            cursor += 1
            let task = Task.detached(priority: .userInitiated) { [directory, compressor] in
                try Task.checkCancellation()
                return try await SessionBackup.process(url: url, settings: snapshot, directory: directory,
                                                       previous: previous) { request in
                    if let compressor {
                        let metadata = try? await CompressionEngine.inspectImage(at: request.inputURL)
                        try await self.reserve(item, metadata: metadata)
                        return try await compressor(request)
                    }
                    return try await CompressionEngine.compress(request) { metadata in
                        try await self.reserve(item, metadata: metadata)
                    }
                }
            }
            workers[item.id] = Worker(task: task, name: name, exclusive: exclusive)
            Task { finish(await task.result, for: item) }
        }
        if workers.isEmpty {
            cursor = 0
            queue.removeAll(keepingCapacity: false)
            isCompressing = false
        }
    }

    /// The engine has read the header, but has not decoded full-size pixels.
    /// Suspended jobs hold no worker thread. A single oversized image runs alone.
    private func reserve(_ item: CompressionItem, metadata: ImageMetadata?) async throws {
        try Task.checkCancellation()
        await withCheckedContinuation { continuation in
            reservations.append(.init(id: item.id, bytes: limits.estimate(metadata), ready: continuation))
            admit()
        }
        try Task.checkCancellation()
        showInput(metadata: metadata, for: item)
        item.state = .processing
    }

    private func admit() {
        var remaining = limits.memory - allocated.values.reduce(0, +)
        while let next = reservations.first, next.bytes <= remaining {
            reservations.removeFirst()
            allocated[next.id] = next.bytes
            remaining -= next.bytes
            next.ready.resume()
        }
    }

    private func finish(_ result: Result<WorkOutcome, Error>, for item: CompressionItem) {
        workers.removeValue(forKey: item.id)
        allocated.removeValue(forKey: item.id)
        switch result {
        case .success(let outcome):
            // Cancellation must not hide a file that has already been written.
            apply(outcome, to: item)
            finishedCount += 1
        case .failure(is CancellationError):
            item.state = .cancelled
        case .failure(let error):
            item.state = .failed(error.localizedDescription)
            finishedCount += 1
        }
        admit()
        schedule()
    }

    private func showInput(metadata: ImageMetadata?, for item: CompressionItem) {
        // This stage is awaited before encoding; it cannot replace output dimensions later.
        item.dimensionsText = metadata.map { dimensions($0.pixelWidth, $0.pixelHeight) } ?? "—"
        item.originalSizeText = metadata.map { formatter.string(fromByteCount: $0.fileSize) } ?? "—"
    }
    private func dimensions(_ width: Int, _ height: Int) -> String {
        width > 0 && height > 0 ? "\(width) × \(height)" : "—"
    }
    private func apply(_ outcome: WorkOutcome, to item: CompressionItem) {
        let result = outcome.result
        item.restorePoint = outcome.restorePoint
        item.outputURL = result.destinationURL
        item.originalSizeText = formatter.string(fromByteCount: result.originalSize)
        item.outputSizeText = formatter.string(fromByteCount: result.outputSize)
        item.savedText = AppStrings.sizeChange(original: result.originalSize, output: result.outputSize)
        item.noteText = result.note
        item.dimensionsText = dimensions(result.pixelWidth, result.pixelHeight)
        item.state = result.didWriteOutput ? .completed : .kept
    }

    func requestRestore(_ item: CompressionItem) {
        guard !isBusy, item.restorePoint != nil else { return }
        prompt = .restore(item.id)
    }
    private func restore(_ item: CompressionItem) {
        guard !isBusy, let point = item.restorePoint else { return }
        isRestoring = true
        let url = item.sourceURL
        Task {
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try SessionBackup.restore(point, to: url)
                    try? FileManager.default.removeItem(at: point.backupURL)
                }.value
                item.restorePoint = nil
                item.outputURL = url
                item.outputSizeText = "—"
                item.savedText = "—"
                item.noteText = nil
                let original = try? await CompressionEngine.inspectImage(at: url)
                if let original {
                    item.originalSizeText = formatter.string(fromByteCount: original.fileSize)
                    item.dimensionsText = dimensions(original.pixelWidth, original.pixelHeight)
                } else {
                    item.dimensionsText = "—"
                }
                item.state = .restored
            } catch {
                prompt = .notice(error.localizedDescription)
            }
            isRestoring = false
            startQueueIfReady() // imports made during the restore remain queued
        }
    }

    func openImporter() {
        let panel = NSOpenPanel()
        panel.prompt = AppStrings.addImages
        panel.title = AppStrings.addImagesPanelTitle
        panel.allowedContentTypes = Self.supportedContentTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK { importFiles(with: panel.urls) }
    }
    func chooseCustomFolder() {
        let panel = NSOpenPanel()
        panel.prompt = AppStrings.chooseFolder
        panel.title = AppStrings.chooseOutputFolderTitle
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK { settings.customDirectory = panel.url }
    }

    func optionalIntBinding(_ key: WritableKeyPath<CompressionSettings, Int?>) -> Binding<String> {
        Binding(get: { self.settings[keyPath: key].map(String.init) ?? "" }, set: { text in
            if text.isEmpty { self.settings[keyPath: key] = nil }
            else if let n = Int(text), n > 0 { self.settings[keyPath: key] = n }
        })
    }
    func intBinding(_ key: WritableKeyPath<CompressionSettings, Int>) -> Binding<String> {
        Binding(get: { String(self.settings[keyPath: key]) }, set: { text in
            if let n = Int(text), n > 0 { self.settings[keyPath: key] = n }
        })
    }

    static let supportedExtensions = ["jpg", "jpeg", "png", "gif", "svg", "webp", "heic", "heif", "tiff", "tif", "bmp"]
    static let supportedContentTypes = supportedExtensions.compactMap { UTType(filenameExtension: $0) }
    static func isSupportedFile(_ url: URL) -> Bool { supportedExtensions.contains(url.pathExtension.lowercased()) }
}
