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
            Self.persist(settings, to: defaults)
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
    private var queue: [Entry] = []
    private var cursor = 0
    private var previewQueue: [CompressionItem] = []
    private var previewCursor = 0
    private var previewsRunning = false
    private var worker: Task<WorkOutcome, Error>?
    private let defaults: UserDefaults
    private let formatter = ByteCountFormatter()
    private let directory: URL
    private let compressor: SessionBackup.Compressor
    private let previewLoader: Preview

    init(defaults: UserDefaults = .standard, temporaryDirectory: URL = FileManager.default.temporaryDirectory,
         compressor: @escaping SessionBackup.Compressor = { try await CompressionEngine.compress($0) },
         preview: @escaping Preview = { await CompressionEngine.loadPreview(at: $0) }) {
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
        var known = Set(jobs.map { $0.sourceURL.standardizedFileURL })
        let items = urls.filter { $0.isFileURL && Self.isSupportedFile($0) && known.insert($0.standardizedFileURL).inserted }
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
        guard !isBusy, cursor < queue.count else { return }
        isCompressing = true
        Task { await drain() }
    }

    func stop() {
        guard isCompressing else { return }
        for entry in queue.dropFirst(cursor) { entry.item.state = .cancelled }
        queue.removeAll()
        cursor = 0
        isStopping = true
        worker?.cancel()
    }

    private func drain() async {
        while cursor < queue.count {
            let entry = queue[cursor]
            cursor += 1
            let item = entry.item
            let url = item.sourceURL
            let previous = item.restorePoint
            let snapshot = entry.settings
            item.state = .processing
            isStopping = false
            let task = Task.detached(priority: .userInitiated) { [directory, compressor] in
                try Task.checkCancellation()
                let original = previous?.backupURL ?? url
                let metadata = try? await CompressionEngine.inspectImage(at: original)
                try Task.checkCancellation()
                await self.showInput(metadata: metadata, for: item)
                return try await SessionBackup.process(url: url, settings: snapshot, directory: directory,
                                                       previous: previous, compressor: compressor)
            }
            worker = task
            do {
                let outcome = try await task.value
                apply(outcome, to: item)
                finishedCount += 1
            } catch is CancellationError {
                item.state = .cancelled
            } catch {
                item.state = .failed(error.localizedDescription)
                finishedCount += 1
            }
            worker = nil
        }
        cursor = 0
        queue.removeAll(keepingCapacity: false)
        isStopping = false
        isCompressing = false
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
