import Foundation
import UniformTypeIdentifiers
import ZipicWebP

public enum FinderAction: String, Sendable, CaseIterable {
    case replace, copy, webP, convert
}

/// Independent from the editor: no inherited crop, overwrite flag, custom
/// destination, suffix, queued jobs or previews.
public enum FinderCompression {
    public static let settingKey = "Zipic.FinderRatio"
    public static let defaultRatio = 3
    public static let ratios = 1...10
    public static var hasEmbeddedWebP: Bool { zipic_has_webp() != 0 }

    public static func normalizedRatio(_ value: Int) -> Int {
        ratios.contains(value) ? value : defaultRatio
    }

    /// No image decoding or remote reads during menu construction. Inspect
    /// ImageIO's *actual* format again before permitting a conversion.
    public static func conversion(for urls: [URL]) -> OutputFormat? {
        guard let first = urls.first else { return nil }
        func type(_ url: URL) -> UTType? {
            guard url.isFileURL, !url.hasDirectoryPath else { return nil }
            return UTType(filenameExtension: url.pathExtension.lowercased())
        }
        guard let input = type(first), input == .jpeg || input == .png,
              urls.dropFirst().allSatisfy({ type($0) == input }) else { return nil }
        return input == .png ? .jpg : .png
    }

    public static func available(for urls: [URL]) -> [FinderAction] {
        guard !urls.isEmpty else { return [] }
        return conversion(for: urls) == nil ? [.replace, .copy, .webP] : FinderAction.allCases
    }

    public struct Batch: Sendable {
        public let files: [URL]
        public let action: FinderAction
        public let ratio: Int
        let format: OutputFormat?
        private let validateInput: (@Sendable (URL) -> Bool)?

        public init(files: [URL], action: FinderAction, ratio: Int,
                    validateInput: (@Sendable (URL) -> Bool)? = nil) {
            var seen = Set<URL>()
            self.files = files.filter { seen.insert($0.standardizedFileURL).inserted }
            self.action = action
            self.ratio = normalizedRatio(ratio)
            self.validateInput = validateInput
            switch action {
            case .replace, .copy: format = .original
            case .webP: format = .webP
            case .convert: format = conversion(for: files)
            }
        }

        public func process(_ file: URL) async throws -> CompressionResult {
            guard let format, file.isFileURL, validateInput?(file) != false else {
                throw CompressionError.unsupportedInput(file)
            }
            let flags = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard flags.isRegularFile == true, flags.isSymbolicLink != true else {
                throw CompressionError.unsupportedInput(file)
            }
            let settings = CompressionSettings(
                compressionMode: .quality, qualityLevel: Double(ratio), outputFormat: format,
                saveMode: action == .replace ? .overwriteOriginal : .originalFolder,
                outputSuffix: action == .convert || (action == .webP && file.pathExtension.lowercased() != "webp")
                    ? "" : "-compressed")
            var request = CompressionRequest(inputURL: file, originalURL: file, settings: settings)
            request.quickRatio = ratio
            return try await CompressionEngine.compress(request, onInspection: { info in
                // Reject oversized raster allocations before touching pixels.
                let pixels = min(120_000_000, Int(ProcessInfo.processInfo.physicalMemory / 128))
                if info.pixelHeight > 0 && info.pixelWidth > pixels / info.pixelHeight {
                    throw CompressionError.unsupportedInput(file)
                }
                guard info.fileSize > 0, info.sourceFormat != .other,
                      !(info.isAnimated && format != .original),
                      action != .convert || (format == .jpg && info.sourceFormat == .png)
                        || (format == .png && info.sourceFormat == .jpeg) else {
                    throw CompressionError.unsupportedInput(file)
                }
            })
        }

        /// Parallelize medium copies only. Never race replacements, or issue
        /// multiple heavy allocations for large/animated/unknown input.
        public func run(progress: @Sendable (Int, Int) async -> Void) async -> Int {
            var completed = 0, failed = 0
            let workers = files.count == 1 || action == .replace || ProcessInfo.processInfo.isLowPowerModeEnabled ? 1 : 2
            var pending = files.makeIterator()
            while let first = pending.next() {
                var group = [first]
                if workers > 1, completed + 1 < files.count, await canPair(first), let next = pending.next() {
                    if await canPair(next) { group.append(next) }
                    else {
                        do { _ = try await process(first) } catch { failed += 1 }
                        completed += 1
                        await progress(completed, files.count)
                        group = [next]
                    }
                }
                if group.count == 1 {
                    do { _ = try await process(group[0]) } catch { failed += 1 }
                    completed += 1
                    await progress(completed, files.count)
                    continue
                }
                await withTaskGroup(of: Bool.self) { tasks in
                    for file in group {
                        tasks.addTask {
                            do { _ = try await process(file); return true } catch { return false }
                        }
                    }
                    for await success in tasks {
                        if !success { failed += 1 }
                        completed += 1
                        await progress(completed, files.count)
                    }
                }
            }
            return failed
        }

        private func canPair(_ url: URL) async -> Bool {
            guard url.isFileURL, validateInput?(url) != false, ["jpg", "jpeg", "png", "webp"].contains(url.pathExtension.lowercased()),
                  let info = try? await CompressionEngine.inspectImage(at: url), !info.isAnimated,
                  info.pixelHeight > 0, info.pixelWidth > 0,
                  info.pixelWidth <= 8_000_000 / info.pixelHeight,
                  info.fileSize <= 32 * 1024 * 1024 else { return false }
            return true
        }
    }
}

public enum QuickPreferences {
    /// Tests with a separately named containing bundle do not inherit the
    /// production app's settings.
    public static var appDomain: String {
        let id = Bundle.main.bundleIdentifier ?? "tech.xinxiao.zipic"
        for suffix in [".quick", ".finder"] where id.hasSuffix(suffix) {
            return String(id.dropLast(suffix.count))
        }
        return id
    }
}
