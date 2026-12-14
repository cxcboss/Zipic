import AppKit
import CryptoKit
import Darwin
import CoreGraphics
import Foundation
import ImageIO
import QuickLookThumbnailing
import ZipicWebP

public enum CompressionEngine {
    public static func inspectImage(at url: URL) async throws -> ImageMetadata {
        try inspect(at: url).metadata
    }

    private static func inspect(at url: URL) throws -> (metadata: ImageMetadata, svg: SVGRoot?) {
        try Task.checkCancellation()
        let fileSize = try fileSize(of: url)
        let format = sourceFormat(for: url, typeHint: nil)

        if format == .svg {
            let text = try String(contentsOf: url, encoding: .utf8)
            guard let root = SVGRoot(text) else { throw CompressionError.unreadableImage(url) }
            let size = root.canvasSize
            return (ImageMetadata(
                pixelWidth: size?.width.pixelValue ?? 0,
                pixelHeight: size?.height.pixelValue ?? 0,
                fileSize: fileSize,
                isAnimated: false,
                sourceFormat: .svg
            ), root)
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
        return (ImageMetadata(
            pixelWidth: swapAxes ? height : width,
            pixelHeight: swapAxes ? width : height,
            fileSize: fileSize,
            isAnimated: hasSequence,
            sourceFormat: detectedFormat
        ), nil)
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
        try await compress(request, onInspection: nil)
    }

    /// Make admission decisions on actual header data, before allocating a
    /// full-sized raster. The caller never supplies or caches trusted metadata.
    public static func compress(
        _ request: CompressionRequest,
        onInspection: (@Sendable (ImageMetadata) async throws -> Void)?
    ) async throws -> CompressionResult {
        var request = request
        if request.settings.saveMode == .overwriteOriginal {
            let url = request.originalURL
            let initial = FileStamp(url), supplied = request.validateOverwrite
            request.validateOverwrite = {
                try supplied?()
                guard let initial, initial == FileStamp(url) else {
                    throw CompressionError.commandFailed(ZipicL10n.string("original.changed.not.overwritten"))
                }
            }
        }
        let stamp = onInspection == nil ? nil : FileStamp(request.inputURL.resolvingSymlinksInPath())
        let (metadata, svg) = try inspect(at: request.inputURL)
        if let onInspection {
            try await onInspection(metadata)
            try Task.checkCancellation()
            guard let stamp, stamp == FileStamp(request.inputURL.resolvingSymlinksInPath()) else {
                throw CompressionError.commandFailed(ZipicL10n.string("original.changed.nothing.was.written"))
            }
        }
        if metadata.isAnimated && metadata.sourceFormat != .gif {
            throw CompressionError.commandFailed(ZipicL10n.string("multi.frame.image.left.unchanged.this.format.is.not.supported"))
        }
        guard request.settings.outputFormat != .original || OutputCodec(rawValue: metadata.sourceFormat.rawValue) != nil else {
            throw CompressionError.commandFailed(ZipicL10n.string("choose.an.export.format.the.original.was.not.changed"))
        }
        var codec = resolveOutputCodec(requested: request.settings.outputFormat, source: metadata.sourceFormat)
        var notes: [String] = []
        if metadata.isAnimated && codec != .gif {
            codec = .gif
            notes.append(ZipicL10n.string("kept.gif.format.to.preserve.animation"))
        }
        if metadata.sourceFormat == .svg && codec == .svg {
            return try await compressSVG(request: request, metadata: metadata, parsed: svg, notes: notes)
        }
        guard metadata.pixelWidth > 0, metadata.pixelHeight > 0 else {
            throw CompressionError.commandFailed(ZipicL10n.string("cannot.determine.the.canvas.size"))
        }
        if metadata.isAnimated {
            return try await compressAnimatedGIF(request: request, metadata: metadata, notes: notes)
        }
        return try await compressRasterAsset(request: request, metadata: metadata, codec: codec, notes: notes)
    }
}

private extension CompressionEngine {
    static func compressSVG(
        request: CompressionRequest, metadata: ImageMetadata, parsed: SVGRoot?, notes: [String]
    ) async throws -> CompressionResult {
        guard let root = try parsed ?? SVGRoot(String(contentsOf: request.inputURL, encoding: .utf8)) else {
            throw CompressionError.unreadableImage(request.inputURL)
        }
        let sourceSize = root.canvasSize
        let resize = (request.settings.maxWidth ?? 0) > 0 || (request.settings.maxHeight ?? 0) > 0
        guard !resize || sourceSize != nil else {
            throw CompressionError.commandFailed(ZipicL10n.string("cannot.resize.an.svg.without.known.canvas.dimensions"))
        }
        let target = sourceSize.map { resolvedSize(from: $0, settings: request.settings) }
        let needsResize = resize && target != sourceSize
        if needsResize, root.values["viewBox"] != nil, root.viewBoxSize == nil {
            throw CompressionError.commandFailed(ZipicL10n.string("invalid.svg.viewbox.original.left.unchanged"))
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
                    try autoreleasepool {
                        guard let frame = CGImageSourceCreateImageAtIndex(source, index, nil) else {
                            throw CompressionError.unreadableImage(request.inputURL)
                        }
                        let rendered = try render(cgImage: frame, targetSize: scaledSize, flattenAlpha: false)
                        let frameProperties = CGImageSourceCopyPropertiesAtIndex(source, index, nil)
                        CGImageDestinationAddImage(destination, rendered, frameProperties)
                    }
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
        let quick = request.quickRatio != nil
        let targetBytes = request.quickRatio.map { max(1, metadata.fileSize / Int64($0)) }
            ?? targetLimit(request.settings)

        // A target is a ceiling. Re-encoding an already fitting, unmodified
        // image would add another lossy generation. Honor explicit conversions,
        // resize requests, custom destinations and recovery snapshots.
        if !quick, let targetBytes, metadata.fileSize <= targetBytes, baseTarget == originalSize,
           request.settings.outputFormat == .original,
           request.settings.saveMode != .customFolder,
           request.inputURL.standardizedFileURL == request.originalURL.standardizedFileURL,
           metadata.sourceFormat.rawValue == codec.rawValue,
           metadata.sourceFormat != .svg {
            // Force decoding before reporting success: a valid-looking header
            // alone must not turn a truncated file into a successful result.
            guard let source = CGImageSourceCreateWithURL(request.inputURL as CFURL, nil),
                  CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil,
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
                throw CompressionError.unreadableImage(request.inputURL)
            }
            try Task.checkCancellation()
            return CompressionResult(sourceURL: request.originalURL, destinationURL: request.originalURL,
                                     originalSize: metadata.fileSize, outputSize: metadata.fileSize,
                                     pixelWidth: metadata.pixelWidth, pixelHeight: metadata.pixelHeight,
                                     codec: codec, note: ZipicL10n.string("already.fits"), didWriteOutput: false)
        }

        var scaleFactor = 1.0
        var bestData: Data?
        var bestPixelSize = baseTarget
        var mergedNotes = notes
        // Reuse only the source container within this request; every new size
        // is still sampled from the original, never from a previous reduction.
        let source = metadata.sourceFormat == .svg ? nil : CGImageSourceCreateWithURL(request.inputURL as CFURL, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary)

        repeat {
            try Task.checkCancellation()
            let currentSize = CGSize(
                width: max(1, floor(baseTarget.width * scaleFactor)),
                height: max(1, floor(baseTarget.height * scaleFactor))
            )

            let raster = try await loadRasterImage(
                from: request.inputURL,
                source: source,
                metadata: metadata,
                targetSize: currentSize
            )

            let rendered = try render(
                cgImage: raster,
                targetSize: currentSize,
                flattenAlpha: codec == .jpeg || (codec == .webP && !raster.alphaInfo.containsAlpha)
            )

            let data = try await encodeImage(
                rendered,
                codec: codec,
                settings: request.settings,
                quick: quick, targetBytes: targetBytes
            )

            bestData = data
            bestPixelSize = currentSize

            if codec == .jpeg && raster.alphaInfo.containsAlpha && mergedNotes == notes {
                mergedNotes.append(ZipicL10n.string("transparent.areas.were.flattened.onto.white.for.jpg.output"))
            }

            if !quick, let targetBytes, Int64(data.count) > targetBytes {
                scaleFactor *= 0.9
            } else {
                break
            }
        } while scaleFactor >= 0.2

        guard let outputData = bestData else {
            throw CompressionError.encodingFailed(codec)
        }

        try Task.checkCancellation()
        let finalData = codec == .jpeg && !quick ? try await optimizedJPEG(outputData) : outputData
        guard let check = CGImageSourceCreateWithData(finalData as CFData, nil),
              let uti = CGImageSourceGetType(check), sourceFormat(for: request.inputURL, typeHint: uti).rawValue == codec.rawValue,
              CGImageSourceGetCount(check) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(check, 0, nil) as? [CFString: Any],
              props[kCGImagePropertyPixelWidth] as? Int == bestPixelSize.width.pixelValue,
              props[kCGImagePropertyPixelHeight] as? Int == bestPixelSize.height.pixelValue else {
            throw CompressionError.encodingFailed(codec)
        }
        if quick, let source {
            guard CGImageSourceGetStatus(source) == .statusComplete,
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
                throw CompressionError.unreadableImage(request.inputURL)
            }
        }
        if quick && request.settings.saveMode == .overwriteOriginal {
            guard CGImageSourceCreateImageAtIndex(check, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil,
                  CGImageSourceGetStatusAtIndex(check, 0) == .statusComplete else {
                throw CompressionError.unreadableImage(request.inputURL)
            }
        }
        return try await finish(finalData, request: request, metadata: metadata, codec: codec,
                                width: bestPixelSize.width.pixelValue, height: bestPixelSize.height.pixelValue, notes: mergedNotes)
    }

    static func loadRasterImage(
        from url: URL,
        source: CGImageSource?,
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

        guard let source else { throw CompressionError.unreadableImage(url) }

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
        quick: Bool,
        targetBytes: Int64?
    ) async throws -> Data {
        switch codec {
        case .jpeg:
            if quick, let targetBytes { return try encodeQuickJPEG(cgImage, target: targetBytes) }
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
                throw CompressionError.commandFailed(ZipicL10n.string("system.encoder.unavailable.choose.a.different.format"))
            }
            let properties: [CFString: Any] = codec == .heic ? [kCGImageDestinationLossyCompressionQuality: qualityFromLevel(settings.qualityLevel)] : [:]
            return try encodeCGImage(cgImage, uti: uti, properties: properties)
        case .webP:
            if FinderCompression.hasEmbeddedWebP && (quick || tool(named: "cwebp") == nil) {
                return try embeddedWebP(cgImage, target: targetBytes, quality: qualityFromLevel(settings.qualityLevel))
            }
            return try await encodeWebP(cgImage, settings: settings, targetBytes: targetBytes)
        }
    }

    /// Four bounded probes on one rendered frame. Never sacrifice resolution
    /// or encode the same JPEG generation twice in a Finder action.
    static func encodeQuickJPEG(_ image: CGImage, target: Int64) throws -> Data {
        var lo = 0.24, hi = 0.94, under: Data?, smallest: Data?
        for _ in 0..<4 {
            try Task.checkCancellation()
            let q = (lo + hi) * 0.5
            let candidate = try encodeCGImage(image, uti: outputUTI(for: .jpeg),
                properties: [kCGImageDestinationLossyCompressionQuality: q])
            if candidate.count <= target {
                if Double(candidate.count) > Double(target) * 0.94 { return candidate }
                under = candidate
                lo = q
            } else {
                smallest = smallerData(candidate: candidate, current: smallest)
                hi = q
            }
        }
        guard let data = under ?? smallest else { throw CompressionError.encodingFailed(.jpeg) }
        return data
    }

    static func embeddedWebP(_ image: CGImage, target: Int64?, quality: Double) throws -> Data {
        guard image.bitsPerPixel == 32, image.bitsPerComponent == 8,
              let provider = image.dataProvider, let storage = provider.data,
              let width = Int32(exactly: image.width), let height = Int32(exactly: image.height),
              let stride = Int32(exactly: image.bytesPerRow) else { throw CompressionError.encodingFailed(.webP) }
        var count = 0
        guard let bytes = zipic_webp(CFDataGetBytePtr(storage), CFDataGetLength(storage),
                                    width, height, stride, image.alphaInfo.containsAlpha ? 1 : 0,
                                    Int32(clamping: target ?? 0), Float(quality * 100), &count)
        else { throw CompressionError.encodingFailed(.webP) }
        return Data(bytesNoCopy: bytes, count: count, deallocator: .custom { buffer, _ in
            zipic_webp_free(buffer.assumingMemoryBound(to: UInt8.self))
        })
    }

    static func encodeJPEG(
        _ cgImage: CGImage,
        settings: CompressionSettings,
        targetBytes: Int64?
    ) throws -> Data {
        if let targetBytes {
            // Keep exactly the previous nine-step quality grid. Probe its
            // endpoint only when the first midpoint points that way: impossible
            // targets do not require nine futile encodes at every resolution.
            let minQ = 0.08, step = (0.96 - minQ) / 512
            var cache: [Int: Data] = [:]
            func probe(_ index: Int) throws -> Data {
                try Task.checkCancellation()
                if let hit = cache[index] { return hit }
                let bytes = try encodeCGImage(cgImage, uti: outputUTI(for: .jpeg),
                    properties: [kCGImageDestinationLossyCompressionQuality: minQ + Double(index) * step])
                // Cache the two boundary probes only; large photos must not
                // retain a copy of every encoded candidate simultaneously.
                if index == 1 || index == 511 { cache[index] = bytes }
                return bytes
            }
            var low = 0, high = 512
            var bestUnder: Data?, smallestOver: Data?
            for pass in 0..<9 {
                let index = (low + high) / 2
                let data = try probe(index)
                if Int64(data.count) <= targetBytes {
                    bestUnder = data
                    low = index
                    if pass == 0, Double(data.count) * 2 < Double(targetBytes) {
                        let top = try probe(511)
                        if Int64(top.count) <= targetBytes { return top }
                    }
                } else {
                    smallestOver = smallerData(candidate: data, current: smallestOver)
                    high = index
                    if pass == 0, Double(data.count) > Double(targetBytes) * 2 {
                        let floor = try probe(1)
                        if Int64(floor.count) > targetBytes {
                            return smallerData(candidate: floor, current: smallestOver)
                        }
                    }
                }
            }
            if let result = bestUnder ?? smallestOver { return result }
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

            let png = workingDirectory.appendingPathComponent("input.png")
            let tiff = workingDirectory.appendingPathComponent("input.tiff")
            let outputURL = workingDirectory.appendingPathComponent("output.webp")

            func temporaryInput(_ url: URL, _ type: CFString, _ properties: [CFString: Any]) throws {
                try Task.checkCancellation()
                // Stream the intermediate directly to disk instead of retaining
                // a second compressed image in memory.
                guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
                    throw CompressionError.encodingFailed(.webP)
                }
                CGImageDestinationAddImage(dest, cgImage, properties as CFDictionary)
                guard CGImageDestinationFinalize(dest) else { throw CompressionError.encodingFailed(.webP) }
            }

            var arguments = ["-quiet", "-mt", "-metadata", "none"]
            if let targetBytes {
                arguments += ["-size", "\(targetBytes)", "-pass", "6"]
            } else {
                let quality = Int((qualityFromLevel(settings.qualityLevel) * 100).rounded())
                arguments += ["-q", "\(quality)"]
            }
            // Bound temporary disk use; preserve the PNG path for alpha and
            // very large rasters. Both paths feed identical rendered pixels.
            if !cgImage.alphaInfo.containsAlpha, cgImage.width <= 16_000_000 / max(1, cgImage.height) {
                do {
                    try temporaryInput(tiff, outputUTI(for: .tiff), [
                        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]
                    ])
                    try await runProcess(executable: cwebp, arguments: arguments + [tiff.path, "-o", outputURL.path])
                    return try Data(contentsOf: outputURL)
                } catch is CancellationError { throw CancellationError() }
                catch { /* Some cwebp installations do not include TIFF. */ }
            }
            try temporaryInput(png, outputUTI(for: .png), [:])
            try await runProcess(executable: cwebp, arguments: arguments + [png.path, "-o", outputURL.path])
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
            throw CompressionError.commandFailed(ZipicL10n.string("unable.to.create.export.destination"))
        }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw CompressionError.commandFailed(ZipicL10n.string("image.export.did.not.finish"))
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
        ) else { throw CompressionError.commandFailed(ZipicL10n.string("cannot.create.image.canvas")) }

        if flattenAlpha {
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }

        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw CompressionError.commandFailed(ZipicL10n.string("image.rendering.failed")) }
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
        let control = EncoderProcess(executable, arguments)
        // Blocking pipe reads must not exhaust Swift's cooperative executor.
        // Starting, draining and waiting all stay on the same dispatch worker.
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let result: Result<Void, Error> = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: Result { try control.run() })
                }
            }
            try Task.checkCancellation()
            try result.get()
        } onCancel: {
            control.cancel()
        }
    }

}

/// Process start/cancel may race; serialize them so cancellation cannot miss
/// a launch between a preflight check and the first blocking pipe read.
private final class EncoderProcess: @unchecked Sendable {
    private let process = Process(), pipe = Pipe(), lock = NSLock()
    private var cancelled = false

    init(_ executable: URL, _ arguments: [String]) {
        process.executableURL = executable
        process.arguments = arguments
        process.standardError = pipe
    }

    func run() throws {
        try start()
        var diagnostic = Data()
        do {
            while let chunk = try pipe.fileHandleForReading.read(upToCount: 16_384), !chunk.isEmpty {
                diagnostic.append(chunk.prefix(max(0, 16_384 - diagnostic.count)))
            }
        } catch {
            try? pipe.fileHandleForReading.close()
            cancel()
            process.waitUntilExit()
            throw error
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: diagnostic, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw CompressionError.encoderExit(process.terminationStatus, message)
        }
    }

    private func start() throws {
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
            if let limit, bytes > limit { details.append(ZipicL10n.string("target.size.was.not.reached")) }
            return details.isEmpty ? nil : details.joined(separator: " · ")
        }
        // “Save a copy” must leave a sibling even for an already optimized
        // image. Use its verified bytes rather than a larger lossy generation.
        var data = data
        if request.quickRatio != nil, settings.saveMode == .originalFolder, sameFormat && sameDimensions && notSmaller {
            let before = FileStamp(request.inputURL)
            data = try Data(contentsOf: request.inputURL)
            guard let before, before == FileStamp(request.inputURL), data.count == metadata.fileSize else {
                throw CompressionError.unreadableImage(request.inputURL)
            }
        } else if sameFormat && sameDimensions && notSmaller {
            // A retry can read an immutable backup while the on-disk original is
            // the result of an earlier run. Report the file that actually remains.
            let live = try await inspectImage(at: original)
            guard let liveCodec = OutputCodec(rawValue: live.sourceFormat.rawValue) else {
                throw CompressionError.commandFailed(ZipicL10n.string("original.changed.nothing.was.written"))
            }
            try Task.checkCancellation()
            return CompressionResult(sourceURL: original, destinationURL: original, originalSize: metadata.fileSize,
                                     outputSize: live.fileSize, pixelWidth: live.pixelWidth, pixelHeight: live.pixelHeight,
                                     codec: liveCodec, note: notes([ZipicL10n.string("no.smaller.result.kept.existing.file")], bytes: live.fileSize),
                                     didWriteOutput: false)
        }

        let safeExtension = sourceFormat(for: original, typeHint: nil).rawValue == codec.rawValue
        let inPlace = settings.saveMode == .overwriteOriginal && sameFormat && safeExtension && !notSmaller
        var extra: [String] = []
        if notSmaller && !sameDimensions {
            extra.append(ZipicL10n.string("resized.into.a.separate.copy"))
        } else if !inPlace && settings.saveMode == .overwriteOriginal {
            extra.append(ZipicL10n.string("saved.a.separate.copy.original.unchanged"))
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
