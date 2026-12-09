import AppKit
import CryptoKit
import Darwin
import CoreGraphics
import Foundation
import ImageIO
import QuickLookThumbnailing

public enum CompressionEngine {
    public static func inspectImage(at url: URL) async throws -> ImageMetadata {
        try Task.checkCancellation()
        let fileSize = try fileSize(of: url)
        let format = sourceFormat(for: url, typeHint: nil)

        if format == .svg {
            let text = try String(contentsOf: url, encoding: .utf8)
            guard let root = SVGRoot(text) else { throw CompressionError.unreadableImage(url) }
            let size = root.canvasSize
            return ImageMetadata(
                pixelWidth: size?.width.pixelValue ?? 0,
                pixelHeight: size?.height.pixelValue ?? 0,
                fileSize: fileSize,
                isAnimated: false,
                sourceFormat: .svg
            )
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else {
            throw CompressionError.unreadableImage(url)
        }

        let typeHint = CGImageSourceGetType(source)
        let detectedFormat = sourceFormat(for: url, typeHint: typeHint)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let frameCount = CGImageSourceGetCount(source)

        guard frameCount > 0, width > 0, height > 0 else { throw CompressionError.unreadableImage(url) }
        let orientation = properties?[kCGImagePropertyOrientation] as? Int ?? 1
        let swapAxes = (5...8).contains(orientation)
        // Some system codecs expose an animated container as a single image.
        // Inspect chunk headers, not pixel data, so we never flatten it silently.
        let hasSequence = frameCount > 1 ? true : try containsAnimationChunk(url, format: detectedFormat)
        return ImageMetadata(
            pixelWidth: swapAxes ? height : width,
            pixelHeight: swapAxes ? width : height,
            fileSize: fileSize,
            isAnimated: hasSequence,
            sourceFormat: detectedFormat
        )
    }

    public static func loadPreview(at url: URL, maxPixelSize: Int = 320) async -> NSImage? {
        let format = sourceFormat(for: url, typeHint: nil)

        if format == .svg {
            return await quickLookPreview(for: url, size: CGSize(width: maxPixelSize, height: maxPixelSize))
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    public static func compress(_ request: CompressionRequest) async throws -> CompressionResult {
        var request = request
        if request.settings.saveMode == .overwriteOriginal {
            let url = request.originalURL
            let initial = FileStamp(url), supplied = request.validateOverwrite
            request.validateOverwrite = {
                try supplied?()
                guard let initial, initial == FileStamp(url) else {
                    throw CompressionError.commandFailed(ZipicL10n.text("原图已变化，未覆盖", "Original changed; not overwritten"))
                }
            }
        }
        let metadata = try await inspectImage(at: request.inputURL)
        if metadata.isAnimated && metadata.sourceFormat != .gif {
            throw CompressionError.commandFailed(ZipicL10n.text("多帧图片未修改", "Multi-frame image left unchanged; this format is not supported"))
        }
        guard request.settings.outputFormat != .original || OutputCodec(rawValue: metadata.sourceFormat.rawValue) != nil else {
            throw CompressionError.commandFailed(ZipicL10n.text("请选择导出格式，原图未修改", "Choose an export format; the original was not changed"))
        }
        var codec = resolveOutputCodec(requested: request.settings.outputFormat, source: metadata.sourceFormat)
        var notes: [String] = []
        if metadata.isAnimated && codec != .gif {
            codec = .gif
            notes.append(ZipicL10n.text("保留 GIF 动画格式", "Kept GIF format to preserve animation"))
        }
        if metadata.sourceFormat == .svg && codec == .svg {
            return try await compressSVG(request: request, metadata: metadata, notes: notes)
        }
        guard metadata.pixelWidth > 0, metadata.pixelHeight > 0 else {
            throw CompressionError.commandFailed(ZipicL10n.text("无法确定画布尺寸", "Cannot determine the canvas size"))
        }
        if metadata.isAnimated {
            return try await compressAnimatedGIF(request: request, metadata: metadata, notes: notes)
        }
        return try await compressRasterAsset(request: request, metadata: metadata, codec: codec, notes: notes)
    }
}

private extension CompressionEngine {
    static func compressSVG(
        request: CompressionRequest, metadata: ImageMetadata, notes: [String]
    ) async throws -> CompressionResult {
        let text = try String(contentsOf: request.inputURL, encoding: .utf8)
        guard let root = SVGRoot(text) else { throw CompressionError.unreadableImage(request.inputURL) }
        let sourceSize = root.canvasSize
        let resize = (request.settings.maxWidth ?? 0) > 0 || (request.settings.maxHeight ?? 0) > 0
        guard !resize || sourceSize != nil else {
            throw CompressionError.commandFailed(ZipicL10n.text("无法确定画布尺寸", "Cannot resize an SVG without known canvas dimensions"))
        }
        let target = sourceSize.map { resolvedSize(from: $0, settings: request.settings) }
        let needsResize = resize && target != sourceSize
        if needsResize, root.values["viewBox"] != nil, root.viewBoxSize == nil {
            throw CompressionError.commandFailed(ZipicL10n.text("无法识别 SVG 视框", "Invalid SVG viewBox; original left unchanged"))
        }
        let result = Data(root.optimized(resizingTo: needsResize ? target : nil).utf8)
        return try await finish(result, request: request, metadata: metadata, codec: .svg,
                                width: target?.width.pixelValue ?? 0, height: target?.height.pixelValue ?? 0,
                                notes: notes)
    }

    static func compressAnimatedGIF(
        request: CompressionRequest,
        metadata: ImageMetadata,
        notes: [String]
    ) async throws -> CompressionResult {
        guard let source = CGImageSourceCreateWithURL(request.inputURL as CFURL, nil) else {
            throw CompressionError.unreadableImage(request.inputURL)
        }

        let frameCount = CGImageSourceGetCount(source)
        let originalSize = CGSize(width: metadata.pixelWidth, height: metadata.pixelHeight)
        let baseTarget = resolvedSize(from: originalSize, settings: request.settings)
        let targetBytes = targetLimit(request.settings)
        var scaleFactor = 1.0
        var bestData: Data?
        var bestSize = baseTarget

        repeat {
            try Task.checkCancellation()
            let scaledSize = CGSize(
                width: max(1, floor(baseTarget.width * scaleFactor)),
                height: max(1, floor(baseTarget.height * scaleFactor))
            )

            let frameData = try autoreleasepool {
                let mutableData = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(
                    mutableData,
                    outputUTI(for: .gif),
                    frameCount,
                    nil
                ) else {
                    throw CompressionError.encodingFailed(.gif)
                }

                if let globalProperties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any],
                   let gifProperties = globalProperties[kCGImagePropertyGIFDictionary] {
                    CGImageDestinationSetProperties(destination, [
                        kCGImagePropertyGIFDictionary: gifProperties
                    ] as CFDictionary)
                }

                for index in 0..<frameCount {
                    try Task.checkCancellation()
                    guard let frame = CGImageSourceCreateImageAtIndex(source, index, nil) else {
                        throw CompressionError.unreadableImage(request.inputURL)
                    }

                    let rendered = try render(cgImage: frame, targetSize: scaledSize, flattenAlpha: false)
                    let frameProperties = CGImageSourceCopyPropertiesAtIndex(source, index, nil)
                    CGImageDestinationAddImage(destination, rendered, frameProperties)
                }

                guard CGImageDestinationFinalize(destination) else {
                    throw CompressionError.encodingFailed(.gif)
                }

                return mutableData as Data
            }

            bestData = frameData
            bestSize = scaledSize

            if let targetBytes, Int64(frameData.count) > targetBytes {
                scaleFactor *= 0.88
            } else {
                break
            }
        } while scaleFactor >= 0.22

        guard let outputData = bestData else {
            throw CompressionError.encodingFailed(.gif)
        }

        guard let encoded = CGImageSourceCreateWithData(outputData as CFData, nil),
              CGImageSourceGetCount(encoded) == frameCount else { throw CompressionError.encodingFailed(.gif) }
        return try await finish(outputData, request: request, metadata: metadata, codec: .gif,
                                width: bestSize.width.pixelValue, height: bestSize.height.pixelValue, notes: notes)
    }

    static func compressRasterAsset(
        request: CompressionRequest,
        metadata: ImageMetadata,
        codec: OutputCodec,
        notes: [String]
    ) async throws -> CompressionResult {
        let originalSize = CGSize(width: metadata.pixelWidth, height: metadata.pixelHeight)
        let baseTarget = resolvedSize(from: originalSize, settings: request.settings)
        let targetBytes = targetLimit(request.settings)

        var scaleFactor = 1.0
        var bestData: Data?
        var bestPixelSize = baseTarget
        var mergedNotes = notes

        repeat {
            try Task.checkCancellation()
            let currentSize = CGSize(
                width: max(1, floor(baseTarget.width * scaleFactor)),
                height: max(1, floor(baseTarget.height * scaleFactor))
            )

            let raster = try await loadRasterImage(
                from: request.inputURL,
                metadata: metadata,
                targetSize: currentSize
            )

            let rendered = try render(
                cgImage: raster,
                targetSize: currentSize,
                flattenAlpha: codec == .jpeg
            )

            let data = try await encodeImage(
                rendered,
                codec: codec,
                settings: request.settings,
                targetBytes: targetBytes
            )

            bestData = data
            bestPixelSize = currentSize

            if codec == .jpeg && raster.alphaInfo.containsAlpha && mergedNotes == notes {
                mergedNotes.append(ZipicL10n.text("JPG 输出已自动铺白透明背景", "Transparent areas were flattened onto white for JPG output"))
            }

            if let targetBytes, Int64(data.count) > targetBytes {
                scaleFactor *= 0.9
            } else {
                break
            }
        } while scaleFactor >= 0.2

        guard let outputData = bestData else {
            throw CompressionError.encodingFailed(codec)
        }

        try Task.checkCancellation()
        let finalData = codec == .jpeg ? try await optimizedJPEG(outputData) : outputData
        guard let check = CGImageSourceCreateWithData(finalData as CFData, nil),
              let uti = CGImageSourceGetType(check), sourceFormat(for: request.inputURL, typeHint: uti).rawValue == codec.rawValue,
              CGImageSourceGetCount(check) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(check, 0, nil) as? [CFString: Any],
              props[kCGImagePropertyPixelWidth] as? Int == bestPixelSize.width.pixelValue,
              props[kCGImagePropertyPixelHeight] as? Int == bestPixelSize.height.pixelValue else {
            throw CompressionError.encodingFailed(codec)
        }
        return try await finish(finalData, request: request, metadata: metadata, codec: codec,
                                width: bestPixelSize.width.pixelValue, height: bestPixelSize.height.pixelValue, notes: mergedNotes)
    }

    static func loadRasterImage(
        from url: URL,
        metadata: ImageMetadata,
        targetSize: CGSize
    ) async throws -> CGImage {
        if metadata.sourceFormat == .svg {
            guard let preview = await quickLookPreview(for: url, size: targetSize),
                  let cgImage = preview.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw CompressionError.rasterizationFailed(url)
            }
            return cgImage
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else {
            throw CompressionError.unreadableImage(url)
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(targetSize.width.pixelValue, targetSize.height.pixelValue),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw CompressionError.unreadableImage(url)
        }
        return image
    }

    static func encodeImage(
        _ cgImage: CGImage,
        codec: OutputCodec,
        settings: CompressionSettings,
        targetBytes: Int64?
    ) async throws -> Data {
        switch codec {
        case .jpeg:
            return try encodeJPEG(cgImage, settings: settings, targetBytes: targetBytes)
        case .png:
            return try encodeCGImage(cgImage, uti: outputUTI(for: .png), properties: [:])
        case .gif:
            return try encodeCGImage(cgImage, uti: outputUTI(for: .gif), properties: [:])
        case .svg:
            throw CompressionError.encodingFailed(.svg)
        case .tiff, .bmp, .heic:
            let uti = outputUTI(for: codec)
            guard (CGImageDestinationCopyTypeIdentifiers() as? [String])?.contains(uti as String) == true else {
                throw CompressionError.commandFailed(ZipicL10n.text("系统不支持该格式导出", "System encoder unavailable; choose a different format"))
            }
            let properties: [CFString: Any] = codec == .heic ? [kCGImageDestinationLossyCompressionQuality: qualityFromLevel(settings.qualityLevel)] : [:]
            return try encodeCGImage(cgImage, uti: uti, properties: properties)
        case .webP:
            return try await encodeWebP(cgImage, settings: settings, targetBytes: targetBytes)
        }
    }

    static func encodeJPEG(
        _ cgImage: CGImage,
        settings: CompressionSettings,
        targetBytes: Int64?
    ) throws -> Data {
        if let targetBytes {
            var low = 0.08
            var high = 0.96
            var bestUnder: Data?
            var smallestOver: Data?

            for _ in 0..<9 {
                try Task.checkCancellation()
                let quality = (low + high) / 2
                let data = try encodeCGImage(
                    cgImage,
                    uti: outputUTI(for: .jpeg),
                    properties: [
                        kCGImageDestinationLossyCompressionQuality: quality
                    ]
                )

                if Int64(data.count) <= targetBytes {
                    bestUnder = data
                    low = quality
                } else {
                    smallestOver = smallerData(candidate: data, current: smallestOver)
                    high = quality
                }
            }

            if let bestUnder {
                return bestUnder
            }
            if let smallestOver {
                return smallestOver
            }
        }

        let quality = qualityFromLevel(settings.qualityLevel)
        return try encodeCGImage(
            cgImage,
            uti: outputUTI(for: .jpeg),
            properties: [
                kCGImageDestinationLossyCompressionQuality: quality
            ]
        )
    }

    static func encodeWebP(
        _ cgImage: CGImage,
        settings: CompressionSettings,
        targetBytes: Int64?
    ) async throws -> Data {
        if let cwebp = tool(named: "cwebp") {
            let workingDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("Zipic-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)

            defer { try? FileManager.default.removeItem(at: workingDirectory) }

            let inputURL = workingDirectory.appendingPathComponent("input.png")
            let outputURL = workingDirectory.appendingPathComponent("output.webp")
            let pngData = try encodeCGImage(cgImage, uti: outputUTI(for: .png), properties: [:])
            try Task.checkCancellation()
            try pngData.write(to: inputURL, options: .atomic)

            var arguments = ["-quiet", "-mt", "-metadata", "none"]
            if let targetBytes {
                arguments += ["-size", "\(targetBytes)", "-pass", "6"]
            } else {
                let quality = Int((qualityFromLevel(settings.qualityLevel) * 100).rounded())
                arguments += ["-q", "\(quality)"]
            }
            arguments += [inputURL.path, "-o", outputURL.path]

            try await runProcess(executable: cwebp, arguments: arguments)
            return try Data(contentsOf: outputURL)
        }

        let properties: [CFString: Any]
        if let targetBytes {
            let quality = max(0.1, min(0.95, Double(targetBytes) / 500_000.0))
            properties = [kCGImageDestinationLossyCompressionQuality: quality]
        } else {
            properties = [kCGImageDestinationLossyCompressionQuality: qualityFromLevel(settings.qualityLevel)]
        }
        return try encodeCGImage(cgImage, uti: outputUTI(for: .webP), properties: properties)
    }

    static func encodeCGImage(
        _ cgImage: CGImage,
        uti: CFString,
        properties: [CFString: Any]
    ) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, uti, 1, nil) else {
            throw CompressionError.commandFailed(ZipicL10n.text("无法创建导出目标", "Unable to create export destination"))
        }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw CompressionError.commandFailed(ZipicL10n.text("图片导出未完成", "Image export did not finish"))
        }
        return output as Data
    }

    static func render(cgImage: CGImage, targetSize: CGSize, flattenAlpha: Bool) throws -> CGImage {
        let width = max(1, Int(targetSize.width.rounded()))
        let height = max(1, Int(targetSize.height.rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: CGBitmapInfo = flattenAlpha ? CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue) : CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else { throw CompressionError.commandFailed(ZipicL10n.text("无法创建图像画布", "Cannot create image canvas")) }

        if flattenAlpha {
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }

        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw CompressionError.commandFailed(ZipicL10n.text("图像渲染失败", "Image rendering failed")) }
        return result
    }

    static func resolvedSize(from original: CGSize, settings: CompressionSettings) -> CGSize {
        let maxWidth = settings.maxWidth.flatMap { $0 > 0 ? CGFloat($0) : nil }
        let maxHeight = settings.maxHeight.flatMap { $0 > 0 ? CGFloat($0) : nil }

        guard maxWidth != nil || maxHeight != nil else {
            return original
        }

        if settings.keepAspectRatio {
            let widthScale = maxWidth.map { $0 / original.width } ?? .greatestFiniteMagnitude
            let heightScale = maxHeight.map { $0 / original.height } ?? .greatestFiniteMagnitude
            let scale = min(widthScale, heightScale, 1.0)
            return CGSize(
                width: max(1, floor(original.width * scale)),
                height: max(1, floor(original.height * scale))
            )
        }

        return CGSize(
            width: max(1, min(maxWidth ?? original.width, original.width)),
            height: max(1, min(maxHeight ?? original.height, original.height))
        )
    }

    static func resolveOutputCodec(requested: OutputFormat, source: SourceFormat) -> OutputCodec {
        switch requested {
        case .jpg:
            return .jpeg
        case .png:
            return .png
        case .webP:
            return .webP
        case .original:
            switch source {
            case .jpeg: return .jpeg
            case .heic: return .heic
            case .png:
                return .png
            case .gif:
                return .gif
            case .svg:
                return .svg
            case .webP:
                return .webP
            case .bmp: return .bmp
            case .tiff: return .tiff
            case .other: return .png // guarded before this function
            }
        }
    }

    static func outputUTI(for codec: OutputCodec) -> CFString {
        switch codec {
        case .jpeg: return "public.jpeg" as CFString
        case .bmp: return "com.microsoft.bmp" as CFString
        case .tiff: return "public.tiff" as CFString
        case .heic: return "public.heic" as CFString
        case .png:
            return "public.png" as CFString
        case .gif:
            return "com.compuserve.gif" as CFString
        case .svg:
            return "public.svg-image" as CFString
        case .webP:
            return "org.webmproject.webp" as CFString
        }
    }

    static func sourceFormat(for url: URL, typeHint: CFString?) -> SourceFormat {
        if let typeHint {
            switch (typeHint as String).lowercased() {
            case "public.jpeg": return .jpeg
            case "public.png": return .png
            case "com.compuserve.gif": return .gif
            case "public.svg-image": return .svg
            case "org.webmproject.webp": return .webP
            case "public.tiff": return .tiff
            case "com.microsoft.bmp": return .bmp
            case "public.heif", "public.heic", "public.heics", "public.heif-standard": return .heic
            default: return .other
            }
        }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg":
            return .jpeg
        case "png":
            return .png
        case "gif":
            return .gif
        case "svg":
            return .svg
        case "webp":
            return .webP
        case "tif", "tiff":
            return .tiff
        case "bmp":
            return .bmp
        case "heic", "heif":
            return .heic
        default:
            break
        }

        return .other
    }

    static func quickLookPreview(for url: URL, size: CGSize) async -> NSImage? {
        await withCheckedContinuation { continuation in
            let request = QLThumbnailGenerator.Request(
                fileAt: url,
                size: size,
                scale: 2,
                representationTypes: .thumbnail
            )

            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.nsImage)
            }
        }
    }

    static func qualityFromLevel(_ level: Double) -> Double {
        let normalized = max(1, min(10, level))
        let progress = (normalized - 1) / 9
        return 0.94 - progress * 0.76
    }

    static func smallerData(candidate: Data, current: Data?) -> Data {
        guard let current else { return candidate }
        return candidate.count < current.count ? candidate : current
    }

    static func optimizedJPEG(_ data: Data) async throws -> Data {
        guard let jpegtran = tool(named: "jpegtran") else { return data }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Zipic-jpeg-" + UUID().uuidString, isDirectory: true)
        do {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                   attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: dir) }
            let input = dir.appendingPathComponent("in.jpg"), output = dir.appendingPathComponent("out.jpg")
            try data.write(to: input, options: .withoutOverwriting)
            try await runProcess(executable: jpegtran, arguments: ["-copy", "none", "-optimize", "-progressive",
                                                            "-outfile", output.path, input.path])
            let candidate = try Data(contentsOf: output)
            if candidate.count < data.count, let source = CGImageSourceCreateWithData(candidate as CFData, nil),
               CGImageSourceGetCount(source) == 1, CGImageSourceCreateImageAtIndex(source, 0, nil) != nil { return candidate }
        } catch is CancellationError { throw CancellationError() }
        catch { /* Lossless optimization is optional; keep the valid encoder output. */ }
        return data
    }

    static func tool(named name: String) -> URL? {
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ]

        return candidates
            .map(URL.init(fileURLWithPath:))
            .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
    }

    static func fileSize(of url: URL) throws -> Int64 {
        // URLResourceValues may cache a previous size for the same URL on retries.
        let attributes = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
        guard let size = attributes[.size] as? NSNumber else { throw CompressionError.unreadableImage(url) }
        return size.int64Value
    }
}

extension CompressionEngine {
    /// Read stderr while the tool runs, but retain only a bounded diagnostic.
    /// Cancellation signals the active encoder rather than waiting for the
    /// remainder of a long WebP encoding pass.
    static func runProcess(executable: URL, arguments: [String]) async throws {
        let process = Process(), pipe = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardError = pipe
        let control = EncoderProcess(process)
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try control.start()
            var diagnostic = Data()
            while let chunk = try pipe.fileHandleForReading.read(upToCount: 16_384), !chunk.isEmpty {
                diagnostic.append(chunk.prefix(max(0, 16_384 - diagnostic.count)))
            }
            process.waitUntilExit()
            try Task.checkCancellation()
            guard process.terminationStatus == 0 else {
                let message = String(decoding: diagnostic, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw CompressionError.commandFailed(message.isEmpty ? ZipicL10n.text("编码器执行失败", "Encoder failed") : message)
            }
        } onCancel: {
            control.cancel()
        }
    }

}

/// Process start/cancel may race; serialize them so cancellation cannot miss
/// a launch between a preflight check and the first blocking pipe read.
private final class EncoderProcess: @unchecked Sendable {
    private let process: Process, lock = NSLock()
    private var cancelled = false
    init(_ process: Process) { self.process = process }
    func start() throws {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { throw CancellationError() }
        try process.run()
    }
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        if process.isRunning { process.terminate() }
    }
}

/// Compare inode, size and nanosecond times right before a voluntary replacement.
/// Use lstat to reject symlinks instead of replacing a link with an image.
private struct FileStamp: Equatable, Sendable {
    let inode: UInt64, device: Int32, size: Int64, mTime: Int, mNS: Int, cTime: Int, cNS: Int
    init?(_ url: URL) {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        inode = st.st_ino; device = st.st_dev; size = st.st_size
        mTime = st.st_mtimespec.tv_sec; mNS = st.st_mtimespec.tv_nsec
        cTime = st.st_ctimespec.tv_sec; cNS = st.st_ctimespec.tv_nsec
    }
}

private extension CompressionEngine {
    static func targetLimit(_ settings: CompressionSettings) -> Int64? {
        guard settings.compressionMode == .targetSize else { return nil }
        return min(Int64.max / 1024, max(0, Int64(settings.targetSizeKB))) * 1024
    }

    /// PNG: acTL before IDAT. WebP: ANIM/ANMF or the VP8X animation flag.
    /// Seeking avoids reading compressed pixels into memory. ImageIO remains the decoder.
    static func containsAnimationChunk(_ url: URL, format: SourceFormat) throws -> Bool {
        guard format == .png || format == .webP else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        var offset: UInt64 = format == .png ? 8 : 12
        while offset < length && length - offset >= 8 {
            try Task.checkCancellation()
            try handle.seek(toOffset: offset)
            guard let data = try handle.read(upToCount: 8), data.count == 8 else { break }
            let bytes = Array(data)
            let type = String(decoding: (format == .png ? Array(bytes[4..<8]) : Array(bytes[0..<4])), as: UTF8.self)
            if format == .png {
                if type == "acTL" { return true }
                if type == "IDAT" || type == "IEND" { return false }
                let n = bytes[0..<4].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                offset += 12 + n
            } else {
                if type == "ANIM" || type == "ANMF" { return true }
                if type == "VP8X", let flags = try handle.read(upToCount: 1)?.first, flags & 2 != 0 { return true }
                let n = bytes[4..<8].reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                offset += 8 + n + (n & 1)
            }
        }
        return false
    }

    static func finish(_ data: Data, request: CompressionRequest, metadata: ImageMetadata, codec: OutputCodec,
                       width: Int, height: Int, notes initialNotes: [String]) async throws -> CompressionResult {
        try Task.checkCancellation()
        let settings = request.settings, original = request.originalURL
        let sameFormat = metadata.sourceFormat.rawValue == codec.rawValue
        let sameDimensions = metadata.pixelWidth == width && metadata.pixelHeight == height
        let notSmaller = Int64(data.count) >= metadata.fileSize
        let limit = targetLimit(settings)
        func notes(_ extra: [String], bytes: Int64) -> String? {
            var details = initialNotes + extra
            if let limit, bytes > limit { details.append(ZipicL10n.text("未达到目标大小", "Target size was not reached")) }
            return details.isEmpty ? nil : details.joined(separator: " · ")
        }
        if sameFormat && sameDimensions && notSmaller {
            // A retry can read an immutable backup while the on-disk original is
            // the result of an earlier run. Report the file that actually remains.
            let live = try await inspectImage(at: original)
            guard let liveCodec = OutputCodec(rawValue: live.sourceFormat.rawValue) else {
                throw CompressionError.commandFailed(ZipicL10n.text("原图已变化，未写入", "Original changed; nothing was written"))
            }
            try Task.checkCancellation()
            return CompressionResult(sourceURL: original, destinationURL: original, originalSize: metadata.fileSize,
                                     outputSize: live.fileSize, pixelWidth: live.pixelWidth, pixelHeight: live.pixelHeight,
                                     codec: liveCodec, note: notes([ZipicL10n.text("未减小，保留现有文件", "No smaller result; kept existing file")], bytes: live.fileSize),
                                     didWriteOutput: false)
        }

        let safeExtension = sourceFormat(for: original, typeHint: nil).rawValue == codec.rawValue
        let inPlace = settings.saveMode == .overwriteOriginal && sameFormat && safeExtension && !notSmaller
        var extra: [String] = []
        if notSmaller && !sameDimensions {
            extra.append(ZipicL10n.text("尺寸已调整，另存副本", "Resized into a separate copy"))
        } else if !inPlace && settings.saveMode == .overwriteOriginal {
            extra.append(ZipicL10n.text("另存副本，原图未修改", "Saved a separate copy; original unchanged"))
        }
        let dir: URL
        if settings.saveMode == .customFolder {
            guard let custom = settings.customDirectory else { throw CompressionError.customFolderMissing }
            dir = custom
        } else { dir = original.deletingLastPathComponent() }

        let fm = FileManager.default
        try Task.checkCancellation()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // A private sibling staging directory keeps the final rename on the
        // same volume; there is never a half-written visible output candidate.
        let stage = dir.appendingPathComponent(".zipic-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let temp = stage.appendingPathComponent("result")
        try Task.checkCancellation()
        try data.write(to: temp, options: .withoutOverwriting)
        let committed: URL
        let digest: Data?
        if inPlace {
            // Keep the original access controls, permissions and filesystem
            // attributes (e.g. Finder tags). Never expose a less protected file.
            guard copyfile(original.path, temp.path, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
                throw CompressionError.writeFailed(original)
            }
            digest = Data(SHA256.hash(data: data))
            try request.validateOverwrite?()
            try Task.checkCancellation()
            guard rename(temp.path, original.path) == 0 else { throw CompressionError.writeFailed(original) }
            committed = original
        } else {
            digest = nil
            let suffix = settings.saveMode == .overwriteOriginal && !safeExtension ? "" : settings.outputSuffix
            guard !suffix.contains("/"), !suffix.utf8.contains(0) else { throw CompressionError.writeFailed(dir) }
            let base = original.deletingPathExtension().lastPathComponent + suffix
            var index = 1
            while true {
                try Task.checkCancellation()
                let numbered = index == 1 ? base : base + "-" + String(index)
                let url = dir.appendingPathComponent(numbered + "." + codec.fileExtension)
                if url.standardizedFileURL == original.standardizedFileURL { index += 1; continue }
                // RENAME_EXCL atomically refuses an existing destination. An
                // existence check followed by a normal rename would race.
                if renamex_np(temp.path, url.path, UInt32(RENAME_EXCL)) == 0 { committed = url; break }
                guard errno == EEXIST else { throw CompressionError.writeFailed(url) }
                index += 1
            }
        }
        return CompressionResult(sourceURL: original, destinationURL: committed, originalSize: metadata.fileSize,
                                 outputSize: Int64(data.count), pixelWidth: width, pixelHeight: height, codec: codec,
                                 note: notes(extra, bytes: Int64(data.count)), writtenContentSHA256: digest)
    }
}

private extension CGFloat {
    var pixelValue: Int {
        Swift.max(1, Int(self.rounded()))
    }
}

private extension CGImageAlphaInfo {
    var containsAlpha: Bool {
        switch self {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            return true
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        @unknown default:
            return true
        }
    }
}
