import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
@testable import TuyaCore

private struct Fixture {
    let dir: URL
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("Zipic-fixture-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    }
    func url(_ name: String) -> URL { dir.appendingPathComponent(name) }
    func remove() { try? FileManager.default.removeItem(at: dir) }
    var files: Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []) }
}

private func raster(_ width: Int = 96, _ height: Int = 64, reversed: Bool = false) throws -> CGImage {
    let c = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    for x in 0..<width {
        let red = (x < width / 2) != reversed
        c.setFillColor(red: red ? 1 : 0, green: 0, blue: red ? 0 : 1, alpha: 1)
        c.fill(CGRect(x: x, y: 0, width: 1, height: height))
    }
    return try #require(c.makeImage())
}

private func imageData(_ type: String, orientation: Int = 1, frames: Int = 1) throws -> Data {
    let bytes = NSMutableData()
    let dest = try #require(CGImageDestinationCreateWithData(bytes, type as CFString, frames, nil))
    if type == "com.compuserve.gif" {
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 3]] as CFDictionary)
    }
    for index in 0..<frames {
        var props: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
        if type == "com.compuserve.gif" {
            props[kCGImagePropertyGIFDictionary] = [kCGImagePropertyGIFDelayTime: index == 0 ? 0.12 : 0.34]
        }
        CGImageDestinationAddImage(dest, try raster(reversed: index % 2 != 0), props as CFDictionary)
    }
    try #require(CGImageDestinationFinalize(dest))
    return bytes as Data
}

private func run(_ url: URL, _ options: CompressionSettings = CompressionSettings()) async throws -> CompressionResult {
    try await CompressionEngine.compress(CompressionRequest(inputURL: url, originalURL: url, settings: options))
}

private func redPixel(_ image: CGImage, x: Int, y: Int) throws -> Bool {
    let pixel = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
    var rgba = [UInt8](repeating: 0, count: 4)
    try rgba.withUnsafeMutableBytes { ptr in
        let c = try #require(CGContext(data: ptr.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                             bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return Int(rgba[0]) > Int(rgba[2]) + 60
}

@Test func copiesDoNotClobberEvenAcrossConcurrentFormatChanges() async throws {
    let f = try Fixture(); defer { f.remove() }
    let input = f.url("photo.jpg"), original = try imageData("public.jpeg"), sentinel = Data("untouched".utf8)
    try original.write(to: input)
    try sentinel.write(to: f.url("photo.png"))
    let paths = try await withThrowingTaskGroup(of: URL.self, returning: [URL].self) { group in
        for _ in 1...8 { group.addTask { try await run(input, .init(outputFormat: .png, saveMode: .overwriteOriginal)).destinationURL } }
        var result = [URL]()
        for try await path in group { result.append(path) }
        return result
    }
    #expect(Set(paths).count == 8)
    #expect(Set(paths.map(\.lastPathComponent)) == Set((2...9).map { "photo-\($0).png" }))
    #expect(try Data(contentsOf: input) == original)
    #expect(try Data(contentsOf: f.url("photo.png")) == sentinel)
    #expect(f.files.count == 10)
}

@Test func exactNoGainLeavesSourceAloneAndRetryReportsRealDestination() async throws {
    let f = try Fixture(); defer { f.remove() }
    let input = f.url("source.svg")
    let original = Data("<svg width='80' height='40'/>".utf8); try original.write(to: input)
    for mode in [SaveMode.originalFolder, .overwriteOriginal] {
        let result = try await run(input, .init(saveMode: mode))
        #expect(!result.didWriteOutput && !result.didOverwriteOriginal)
        #expect(result.savedRatio == 0 && result.outputSize == original.count && result.destinationURL == input)
        #expect(try Data(contentsOf: input) == original)
    }
    #expect(f.files == ["source.svg"])
    let backup = f.url("backup.svg"); try original.write(to: backup)
    let live = Data("<svg width='10' height='5'/>".utf8); try live.write(to: input)
    let retry = try await CompressionEngine.compress(.init(inputURL: backup, originalURL: input, settings: .init(saveMode: .overwriteOriginal)))
    #expect(!retry.didWriteOutput && retry.pixelWidth == 10 && retry.pixelHeight == 5)
    #expect(retry.outputSize == live.count && retry.originalSize == original.count)
}

@Test func svgRootOnlyAndLargerResizeBecomesAnExplicitCopy() async throws {
    let f = try Fixture(); defer { f.remove() }
    let input = f.url("art.svg")
    let inside = "<g><rect width='80' height='20' stroke-width='4'/><svg width='9' height='8'/><text>A  B<tspan>C</tspan> <tspan>D</tspan></text><style><![CDATA[ /*  width='44'  */ ]]></style></g>"
    let svg = "<svg width='100' height='80'>"+inside+"</svg>"
    try Data(svg.utf8).write(to: input)
    let result = try await run(input, .init(maxWidth: 50, saveMode: .overwriteOriginal))
    #expect(result.didWriteOutput && !result.didOverwriteOriginal && result.savedRatio < 0)
    let out = try String(contentsOf: result.destinationURL, encoding: .utf8)
    #expect(out.contains(inside) && out.contains("width='50'") && out.contains("height='40'"))
    #expect(try #require(SVGRoot(out)).viewBoxSize == CGSize(width: 100, height: 80))
    #expect(try String(contentsOf: input, encoding: .utf8) == svg)
}

@Test func svgReadsOnlyDocumentRootAndRefusesUnknownCanvasResize() async throws {
    let f = try Fixture(); defer { f.remove() }
    let url = f.url("unknown.svg")
    let first = "<!-- <svg width='999' height='999'> --><svg width='100%' height='2cm'><rect width='100' height='80'/></svg>"
    try Data(first.utf8).write(to: url)
    let meta = try await CompressionEngine.inspectImage(at: url)
    #expect(meta.pixelWidth == 0 && meta.pixelHeight == 0)
    await #expect(throws: CompressionError.self) { try await run(url, .init(maxWidth: 10)) }
    #expect(f.files == ["unknown.svg"])
    let second = "<?xml version='1.0'?><!-- example --><svg viewBox='0,0,100,80'><text> a  b </text></svg>"
    try Data(second.utf8).write(to: url)
    #expect(try await CompressionEngine.inspectImage(at: url).pixelWidth == 100)
    let changed = try await run(url, .init(maxWidth: 50))
    let out = try String(contentsOf: changed.destinationURL, encoding: .utf8)
    #expect(out.contains("viewBox='0,0,100,80'") && out.contains("<text> a  b </text>"))
}

@Test func exifRotationsAffectDisplayedPixelsAtBothSizes() async throws {
    let f = try Fixture(); defer { f.remove() }
    for orientation in 5...8 {
        let input = f.url("portrait-\(orientation).jpg")
        try imageData("public.jpeg", orientation: orientation).write(to: input)
        let metadata = try await CompressionEngine.inspectImage(at: input)
        #expect(metadata.pixelWidth == 64 && metadata.pixelHeight == 96)
        for maxWidth in [nil, 32] as [Int?] {
            let result = try await run(input, .init(maxWidth: maxWidth, outputFormat: .png))
            let source = try #require(CGImageSourceCreateWithURL(result.destinationURL as CFURL, nil))
            let cg = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(cg.width == (maxWidth ?? 64) && cg.height == (maxWidth == nil ? 96 : 48))
            let redAtTop = orientation == 5 || orientation == 6
            #expect(try redPixel(cg, x: cg.width/2, y: cg.height/4) == redAtTop)
            #expect(try redPixel(cg, x: cg.width/2, y: cg.height*3/4) != redAtTop)
        }
    }
}

@Test func gifKeepsFramesTimingAndLoopWhenJpgRequested() async throws {
    let f = try Fixture(); defer { f.remove() }
    let input = f.url("animation.gif"); let original = try imageData("com.compuserve.gif", frames: 2); try original.write(to: input)
    #expect(try await CompressionEngine.inspectImage(at: input).isAnimated)
    let result = try await run(input, .init(maxWidth: 48, outputFormat: .jpg))
    #expect(result.didWriteOutput && result.codec == .gif && result.pixelWidth == 48 && result.pixelHeight == 32)
    let output = try #require(CGImageSourceCreateWithURL(result.destinationURL as CFURL, nil))
    #expect(CGImageSourceGetCount(output) == 2)
    let global = CGImageSourceCopyProperties(output,nil) as? [CFString: Any]
    #expect((global?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFLoopCount] as? Int == 3)
    for i in 0..<2 {
        let props = CGImageSourceCopyPropertiesAtIndex(output,i,nil) as? [CFString: Any]
        let delay = try #require((props?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFDelayTime] as? Double)
        #expect(abs(delay - (i == 0 ? 0.12 : 0.34)) < 0.011)
        let cg = try #require(CGImageSourceCreateImageAtIndex(output, i, nil))
        #expect(try redPixel(cg, x: 5, y: 5) == (i == 0))
    }
    #expect(try Data(contentsOf: input) == original)
}

@Test func unsupportedSequencesAreNeverFlattened() async throws {
    let f = try Fixture(); defer { f.remove() }
    // Two original 8×8 solid frames, red and blue; generated with zlib/libwebp.
    let samples = [
        ("animated.png","iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAACGFjVEwAAAACAAAAAPONk3AAAAAaZmNUTAAAAAAAAAAIAAAACAAAAAAAAAAAAAEACgAA8k66YgAAABJJREFUeJxj+M/AgBVhFx20EgAo/z/BbuzfYQAAABpmY1RMAAAAAQAAAAgAAAAIAAAAAAAAAAAAAQAKAABpPVC2AAAAFGZkQVQAAAACeJxjYGD4jwMNKQkAqXA/wXbYZPMAAAAASUVORK5CYII="),
        ("animated.webp","UklGRoQAAABXRUJQVlA4WAoAAAACAAAABwAABwAAQU5JTQYAAAD/////AABBTk1GKAAAAAAAAAAAAAcAAAcAAGQAAAJWUDhMDwAAAC8HwAEABxD9j/4HIqL/AQBBTk1GKAAAAAAAAAAAAAcAAAcAAGQAAABWUDhMDwAAAC8HwAEABxDR//4HIqL/AQA=")
    ]
    for (name, base64) in samples {
        let url = f.url(name), bytes = try #require(Data(base64Encoded: base64)); try bytes.write(to: url)
        #expect(try await CompressionEngine.inspectImage(at: url).isAnimated)
        await #expect(throws: CompressionError.self) { try await run(url,.init(outputFormat: .jpg, saveMode: .overwriteOriginal)) }
        #expect(try Data(contentsOf: url) == bytes)
    }
    let tiff = f.url("pages.tiff"); try imageData("public.tiff", frames: 2).write(to: tiff)
    await #expect(throws: CompressionError.self) { try await run(tiff) }
    #expect(f.files == ["animated.png", "animated.webp", "pages.tiff"])
}

@Test func originalOutputKeepsSingleImageCodecForTIFFBMPAndHEIC() async throws {
    let f = try Fixture(); defer { f.remove() }
    let writers = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
    for (codec, uti) in [(OutputCodec.tiff,"public.tiff"),(.bmp,"com.microsoft.bmp"),(.heic,"public.heic")] where writers.contains(uti) {
        let input = f.url("source." + codec.fileExtension), bytes = try imageData(uti); try bytes.write(to: input)
        let result = try await run(input, .init(maxWidth: 48))
        #expect(result.didWriteOutput && result.codec == codec && result.pixelWidth == 48)
        let reread = try await CompressionEngine.inspectImage(at: result.destinationURL)
        #expect(reread.sourceFormat.rawValue == codec.rawValue && reread.pixelWidth == 48)
        #expect(try Data(contentsOf: input) == bytes)
    }
}

@Test func atomicOverwriteExposesDigestAndHonorsVeto() async throws {
    let f = try Fixture(); defer { f.remove() }
    let url = f.url("compressible.svg")
    let original = Data(("<!--" + String(repeating:"padding",count:60) + "--><svg width='40' height='30'/>").utf8)
    try original.write(to: url)
    let settings = CompressionSettings(saveMode: .overwriteOriginal)
    await #expect(throws: CompressionError.self) {
        try await CompressionEngine.compress(.init(inputURL: url, originalURL: url, settings: settings,
                                                  validateOverwrite: { throw CompressionError.writeFailed(url) }))
    }
    #expect(try Data(contentsOf: url) == original && f.files == ["compressible.svg"])
    let yes = try await run(url, settings), written = try Data(contentsOf: url)
    #expect(yes.didOverwriteOriginal && yes.writtenContentSHA256 == Data(SHA256.hash(data: written)))
    #expect(yes.outputSize == written.count && yes.originalSize == original.count && f.files == ["compressible.svg"])
}

@Test func immediateCancellationAndPrecommitCancellationDoNotPublish() async throws {
    let f = try Fixture(); defer { f.remove() }
    let url = f.url("input.svg"), bytes = Data("<!--removable--><svg width='2' height='2'/>".utf8)
    try bytes.write(to: url)
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await run(url)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    let late = Task {
        try await CompressionEngine.compress(.init(inputURL: url, originalURL: url, settings: .init(saveMode: .overwriteOriginal),
                                             validateOverwrite: { withUnsafeCurrentTask { $0?.cancel() } }))
    }
    await #expect(throws: CancellationError.self) { try await late.value }
    #expect(f.files == ["input.svg"])
    #expect(try Data(contentsOf: url) == bytes)
}

@Test func jpegOptimizerNeverTouchesNeighbourFilesAndFailedWriteReportsFailure() async throws {
    let f = try Fixture(); defer { f.remove() }
    let input = f.url("art.png"), neighbor = f.url("art-opt.jpg"), sentinel = Data("existing work".utf8)
    try imageData("public.png").write(to: input); try sentinel.write(to: neighbor)
    let result = try await run(input, .init(outputFormat:.jpg, saveMode:.overwriteOriginal))
    #expect(result.didWriteOutput && result.destinationURL.lastPathComponent == "art.jpg")
    #expect(try Data(contentsOf: neighbor) == sentinel && f.files == ["art.jpg","art.png","art-opt.jpg"])
    // A regular file cannot serve as the output directory.
    await #expect(throws: (any Error).self) {
        try await run(input, .init(outputFormat:.jpg,saveMode:.customFolder,customDirectory:neighbor))
    }
    #expect(try Data(contentsOf: neighbor) == sentinel)
}

@Test func targetFailureReportsActualBytesAndLargeSettingDoesNotOverflow() async throws {
    let f = try Fixture(); defer { f.remove() }
    let input = f.url("over.svg")
    let bytes = Data(("<svg width='50' height='40'><text>" + String(repeating: "sample ", count: 300) + "</text></svg>").utf8)
    try bytes.write(to: input)
    let no = try await run(input, .init(compressionMode:.targetSize,targetSizeKB:1))
    #expect(!no.didWriteOutput && no.outputSize > 1024 && no.note?.contains(ZipicL10n.string("target.size.was.not.reached")) == true)
    let yes = try await run(input, .init(compressionMode:.targetSize,targetSizeKB:.max))
    #expect(!yes.didWriteOutput && yes.note?.contains(ZipicL10n.string("target.size.was.not.reached")) == false)
}

@Test func transparentPNGFlattensToWhiteAndExplainsConversion() async throws {
    let f = try Fixture(); defer { f.remove() }
    let url = f.url("alpha.png")
    let ctx = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.clear(CGRect(x: 0, y: 0, width: 40, height: 40))
    ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    ctx.fill(CGRect(x: 20, y: 0, width: 20, height: 40))
    let png = NSMutableData(), dst = try #require(CGImageDestinationCreateWithData(png,"public.png" as CFString,1,nil))
    CGImageDestinationAddImage(dst,try #require(ctx.makeImage()),nil)
    try #require(CGImageDestinationFinalize(dst))
    try (png as Data).write(to:url)
    let output = try await run(url,.init(outputFormat:.jpg))
    #expect(output.note?.contains(ZipicL10n.string("transparent.areas.were.flattened.onto.white.for.jpg.output")) == true)
    let src = try #require(CGImageSourceCreateWithURL(output.destinationURL as CFURL,nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(src,0,nil))
    let left = try #require(image.cropping(to:CGRect(x:5,y:20,width:1,height:1)))
    var color = [UInt8](repeating:0,count:4)
    try color.withUnsafeMutableBytes { ptr in
        let c = try #require(CGContext(data:ptr.baseAddress,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,
                                       space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        c.draw(left,in:CGRect(x:0,y:0,width:1,height:1))
    }
    #expect(color.prefix(3).allSatisfy { $0 > 240 })
    #expect(try redPixel(image,x:35,y:20))
}

@Test func encoderDrainsLargeDiagnosticAndCancelsRunningChild() async throws {
    try await CompressionEngine.runProcess(executable:URL(fileURLWithPath:"/bin/sh"),
                                          arguments:["-c","/usr/bin/head -c 262144 /dev/zero >&2"])
    let job = Task {
        try await CompressionEngine.runProcess(executable:URL(fileURLWithPath:"/bin/sleep"),arguments:["10"])
    }
    try await Task.sleep(for:.milliseconds(100))
    let clock = ContinuousClock(), start = clock.now
    job.cancel()
    await #expect(throws: CancellationError.self) { try await job.value }
    #expect(start.duration(to:clock.now) < .seconds(4))
}

@Test func automaticLanguageFollowsSupportedPreferenceInOrder() {
    let cases: [([String], ZipicL10n.Language)] = [
        (["zh-Hans-CN", "en-US"], .simplified), (["fr", "zh-SG", "en"], .simplified),
        (["en-CN", "zh-Hans"], .english), (["ja", "en-GB", "zh"], .english),
        (["zh_Hant_HK"], .traditional), (["zh-Hans-TW"], .simplified),
        (["zh-TW"], .traditional), (["zh-HK"], .traditional), (["zh-MO"], .traditional),
        (["zh-Hant-CN"], .traditional), (["de", "ja"], .simplified), ([], .simplified)
    ]
    for (preferences, expected) in cases { #expect(ZipicL10n.match(preferences) == expected) }
    #expect(["Zipic", "图缩", "圖縮"].contains(ZipicL10n.appName))
    #expect(ZipicL10n.format("unable.to.read", "photo-100%.png").contains("photo-100%.png"))
}

@Test func fittingImageKeepsExactPixelsMetadataAndBytes() async throws {
    let f = try Fixture(); defer { f.remove() }
    let url = f.url("enough.jpg"), original = try imageData("public.jpeg", orientation: 6)
    try original.write(to: url)
    let result = try await run(url, .init(compressionMode: .targetSize, targetSizeKB: 100))
    #expect(!result.didWriteOutput && result.destinationURL == url)
    #expect(result.pixelWidth == 64 && result.pixelHeight == 96)
    #expect(result.outputSize == Int64(original.count))
    #expect(result.note == ZipicL10n.string("already.fits"))
    #expect(try Data(contentsOf:url) == original)
    #expect(f.files == ["enough.jpg"])
}

@Test func fittingFastPathNeverSkipsExplicitResizeOrConversion() async throws {
    let f = try Fixture(); defer { f.remove() }
    let url = f.url("source.png"), original = try imageData("public.png")
    try original.write(to:url)
    let small = try await run(url, .init(maxWidth: 48, compressionMode:.targetSize, targetSizeKB: 100))
    let jpeg = try await run(url, .init(compressionMode:.targetSize, targetSizeKB: 100, outputFormat:.jpg))
    #expect(small.pixelWidth == 48 && small.destinationURL != url)
    #expect(jpeg.codec == .jpeg && jpeg.destinationURL.pathExtension == "jpg")
    let customDir=f.url("exports")
    let custom = try await run(url, .init(compressionMode:.targetSize, targetSizeKB:100, saveMode:.customFolder, customDirectory:customDir))
    let explicit = try await run(url, .init(compressionMode:.targetSize, targetSizeKB:100, outputFormat:.png))
    let quality = try await run(url, .init(compressionMode:.quality))
    for encoded in [custom, explicit, quality] { #expect(encoded.note != ZipicL10n.string("already.fits")) }
    #expect(try Data(contentsOf:url) == original)
}

@Test func transparentWebPFallbackPreservesAlphaWhenEncoderAvailable() async throws {
    guard FileManager.default.isExecutableFile(atPath:"/opt/homebrew/bin/cwebp")
        || FileManager.default.isExecutableFile(atPath:"/usr/local/bin/cwebp") else { return }
    let f = try Fixture(); defer { f.remove() }
    let c = try #require(CGContext(data:nil,width:16,height:16,bitsPerComponent:8,bytesPerRow:0,
        space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
    c.setFillColor(red:1,green:0,blue:0,alpha:1)
    c.fill(CGRect(x:0,y:0,width:8,height:16))
    let data = NSMutableData()
    let png = try #require(CGImageDestinationCreateWithData(data,"public.png" as CFString,1,nil))
    CGImageDestinationAddImage(png,try #require(c.makeImage()),nil); try #require(CGImageDestinationFinalize(png))
    let url=f.url("alpha.png"); try (data as Data).write(to:url)
    let result=try await run(url,.init(outputFormat:.webP))
    let src=try #require(CGImageSourceCreateWithURL(result.destinationURL as CFURL,nil))
    let cg=try #require(CGImageSourceCreateImageAtIndex(src,0,nil))
    var rgba=[UInt8](repeating:0,count:16*16*4)
    try rgba.withUnsafeMutableBytes { raw in
        let ctx=try #require(CGContext(data:raw.baseAddress,width:16,height:16,bitsPerComponent:8,bytesPerRow:64,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg,in:CGRect(x:0,y:0,width:16,height:16))
    }
    #expect(rgba[3] == 255 && rgba[15*4+3] == 0)
}

@Test func commandErrorsKeepRawDiagnosticOutOfLocalizedStatus() async throws {
    do {
        try await CompressionEngine.runProcess(executable: URL(fileURLWithPath:"/bin/sh"),
                                               arguments:["-c","echo technical-diagnostic >&2; exit 17"])
        Issue.record("Expected encoder failure")
    } catch let error as CompressionError {
        #expect(error.localizedDescription == ZipicL10n.string("encoder.failed") + " (17)")
        #expect(error.failureReason == "technical-diagnostic")
    }
}

@Test func sourceChangedDuringBudgetWaitIsNeverEncoded() async throws {
    let f = try Fixture(); defer { f.remove() }
    let url = f.url("replace.png")
    try imageData("public.png").write(to: url)
    let replacement = Data("new file".utf8)
    let request = CompressionRequest(inputURL: url, originalURL: url, settings: .init(outputFormat: .jpg))
    await #expect(throws: CompressionError.self) {
        try await CompressionEngine.compress(request) { metadata in
            #expect(metadata.pixelWidth == 96 && metadata.pixelHeight == 64)
            try replacement.write(to: url, options: .atomic)
        }
    }
    #expect(f.files == ["replace.png"])
    #expect(try Data(contentsOf: url) == replacement)
}

@Test func invalidOutputSuffixCleansOnlyItsOwnStagingDirectory() async throws {
    let f = try Fixture(); defer { f.remove() }
    let url = f.url("original.png"), sentinel = f.url(".zipic-existing")
    let source = try imageData("public.png")
    try source.write(to: url)
    try FileManager.default.createDirectory(at: sentinel, withIntermediateDirectories: false)
    let keep = sentinel.appendingPathComponent("keep")
    try source.write(to: keep)
    await #expect(throws: CompressionError.self) {
        try await run(url, .init(outputFormat: .jpg, outputSuffix: "../unsafe"))
    }
    #expect(f.files == ["original.png", ".zipic-existing"])
    #expect(try Data(contentsOf: url) == source)
    #expect(try Data(contentsOf: keep) == source)
}

@Test func quickSelectionIsHomogeneousAndHasIndependentDefaults() throws {
    let jpg = URL(fileURLWithPath: "/tmp/相册 1.JPG")
    let jpeg = URL(fileURLWithPath: "/tmp/A.Jpeg")
    let png = URL(fileURLWithPath: "/tmp/B.PNG")
    #expect(FinderCompression.normalizedRatio(0) == 3)
    #expect(FinderCompression.normalizedRatio(11) == 3)
    #expect(FinderCompression.normalizedRatio(6) == 6)
    #expect(FinderCompression.conversion(for: [jpg, jpeg]) == .png)
    #expect(FinderCompression.conversion(for: [png]) == .jpg)
    #expect(FinderCompression.conversion(for: [jpeg, png]) == nil)
    #expect(FinderCompression.conversion(for: []) == nil)
    #expect(FinderCompression.conversion(for: [URL(fileURLWithPath: "/tmp/x.heic")]) == nil)
    #expect(FinderCompression.conversion(for: [URL(string: "https://example.invalid/file.png")!]) == nil)
    #expect(FinderCompression.available(for: []).isEmpty)
}

@Test func finderCopyEvenWhenNoGainAndNoClobber() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let original = fixture.url("Test 1.PNG")
    let bytes = try imageData("public.png")
    try bytes.write(to: original)
    let sentinel = fixture.url("Test 1-compressed.png")
    try Data("untouched".utf8).write(to: sentinel)
    let job = FinderCompression.Batch(files: [original, original], action: .copy, ratio: 0)
    #expect(job.ratio == 3)
    #expect(job.files.count == 1)
    let result = try await job.process(original)
    #expect(result.didWriteOutput)
    #expect(!result.didOverwriteOriginal)
    #expect(result.outputSize <= result.originalSize)
    #expect(result.destinationURL.lastPathComponent == "Test 1-compressed-2.png")
    #expect(try Data(contentsOf: original) == bytes)
    #expect(try Data(contentsOf: sentinel) == Data("untouched".utf8))
}

@Test func finderSwapPreservesOriginalRotationAndNeverOverwritesSibling() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let original = fixture.url("a.JpEg")
    let bytes = try imageData("public.jpeg", orientation: 6)
    try bytes.write(to: original)
    let sibling = fixture.url("a.png")
    let png = try imageData("public.png")
    try png.write(to: sibling)
    let job = FinderCompression.Batch(files: [original], action: .convert, ratio: 3)
    let result = try await job.process(original)
    #expect(result.destinationURL.lastPathComponent == "a-2.png")
    #expect(result.codec == .png)
    #expect(result.pixelWidth == 64)
    #expect(result.pixelHeight == 96)
    let reverse = try await FinderCompression.Batch(files: [sibling], action: .convert, ratio: 3).process(sibling)
    #expect(reverse.codec == .jpeg)
    #expect(try Data(contentsOf: original) == bytes)
    #expect(try Data(contentsOf: sibling) == png)
    let mixed = FinderCompression.Batch(files: [original, sibling], action: .convert, ratio: 3)
    let failed = await mixed.run { _, _ in }
    #expect(failed == 2)
    #expect(fixture.files.count == 4)
}

@Test func finderOverwriteOnlySmallerValidBytesAndCorrectFailureCount() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let original = fixture.url("好.jpg"), broken = fixture.url("坏.png")
    var bytes = try imageData("public.jpeg")
    bytes.append(Data(repeating: 0, count: 64_000))
    try bytes.write(to: original)
    let junk = Data("broken".utf8)
    try junk.write(to: broken)
    let link = fixture.url("link.jpg")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
    let job = FinderCompression.Batch(files: [original, broken, link], action: .replace, ratio: 3)
    let failed = await job.run { _, _ in }
    #expect(failed == 2)
    let output = try Data(contentsOf: original)
    #expect(output.count < bytes.count)
    let decoded = try await CompressionEngine.inspectImage(at: original)
    #expect(decoded.pixelWidth == 96)
    #expect(decoded.pixelHeight == 64)
    #expect(try Data(contentsOf: broken) == junk)
    #expect(fixture.files.count == 3)
}

@Test func finderRejectsWrongFormatAndAnimatedConversion() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let disguised = fixture.url("actually-png.jpg")
    try imageData("public.png").write(to: disguised)
    let first = FinderCompression.Batch(files: [disguised], action: .convert, ratio: 3)
    let failures = await first.run { _, _ in }
    #expect(failures == 1)
    let animated = fixture.url("animated.gif")
    try imageData("com.compuserve.gif", frames: 2).write(to: animated)
    let second = FinderCompression.Batch(files: [animated], action: .webP, ratio: 3)
    let skipped = await second.run { _, _ in }
    #expect(skipped == 1)
    #expect(fixture.files.count == 2)
}

@Test func releaseIncludesInProcessAlphaSafeWebP() async throws {
    if ProcessInfo.processInfo.environment["ZIPIC_REQUIRE_WEBP"] == "1" {
        try #require(FinderCompression.hasEmbeddedWebP)
    }
    guard FinderCompression.hasEmbeddedWebP else { return }
    let fixture = try Fixture()
    defer { fixture.remove() }
    let url = fixture.url("透明.PNG")
    let context = try #require(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.5)
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    try #require(CGImageDestinationFinalize(destination))
    let old = try Data(contentsOf: url)
    let result = try await FinderCompression.Batch(files: [url], action: .webP, ratio: 3).process(url)
    #expect(result.codec == .webP)
    #expect(result.destinationURL.lastPathComponent == "透明.webp")
    #expect(try Data(contentsOf: url) == old)
    let source = try #require(CGImageSourceCreateWithURL(result.destinationURL as CFURL, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == 64 && image.height == 48)
    context.clear(CGRect(x: 0, y: 0, width: 64, height: 48))
    context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 48))
    let pixel = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
    #expect((120...135).contains(Int(pixel[3])))
    #expect(pixel[0] > 110 && pixel[1] < 12 && pixel[2] < 12)
}

private actor QuickProgressCapture {
    var finished: [Int] = []
    func record(_ value: Int) { finished.append(value) }
}

@Test func finderMixedBatchPersistsSupportedOutputsAndCountsEachFailure() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let a = fixture.url("first.png"), b = fixture.url("second.JPG")
    let c = fixture.url("broken.png"), d = fixture.url("also-broken.jpg")
    let png = try imageData("public.png"), jpg = try imageData("public.jpeg")
    try png.write(to: a)
    try jpg.write(to: b)
    try Data([1, 2]).write(to: c)
    try Data([3, 4]).write(to: d)
    let job = FinderCompression.Batch(files: [a, b, c, d], action: .copy, ratio: 3)
    let capture = QuickProgressCapture()
    let count = await job.run { completed, _ in await capture.record(completed) }
    let steps = await capture.finished
    #expect(steps == [1, 2, 3, 4])
    #expect(count == 2)
    #expect(try Data(contentsOf: a) == png)
    #expect(try Data(contentsOf: b) == jpg)
    #expect(fixture.files.contains("first-compressed.png"))
    #expect(fixture.files.contains("second-compressed.jpg"))
    #expect(fixture.files.count == 6)
}

@Test func finderInterruptedJPEGDoesNotReplaceOriginal() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let image = fixture.url("truncated.jpg")
    let data = try imageData("public.jpeg")
    let partial = Data(data.prefix(data.count / 2))
    try partial.write(to: image)
    let job = FinderCompression.Batch(files: [image], action: .replace, ratio: 3)
    let count = await job.run { _, _ in }
    #expect(count == 1)
    #expect(try Data(contentsOf: image) == partial)
    #expect(fixture.files == ["truncated.jpg"])
}

@Test func finderTargetActuallyAffectsJPEGWithoutShrinkingDimensions() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let path = fixture.url("texture.jpeg")
    let w = 512, h = 320
    let context = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
        bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let pixels = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
    var state: UInt32 = 23
    for i in 0..<(w * h) {
        state = state &* 1664525 &+ 1013904223
        let y = UInt8(state >> 24)
        pixels[i * 4] = y
        pixels[i * 4 + 1] = y
        pixels[i * 4 + 2] = y
        pixels[i * 4 + 3] = 255
    }
    let writer = try #require(CGImageDestinationCreateWithURL(path as CFURL, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(writer, try #require(context.makeImage()),
        [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
    try #require(CGImageDestinationFinalize(writer))
    let before = try Data(contentsOf: path)
    var sizes: [Int64] = []
    for ratio in [1, 3, 9] {
        let result = try await FinderCompression.Batch(files: [path], action: .copy, ratio: ratio).process(path)
        #expect(result.pixelWidth == w && result.pixelHeight == h)
        sizes.append(result.outputSize)
    }
    #expect(sizes[0] > sizes[1] && sizes[1] > sizes[2])
    #expect(try Data(contentsOf: path) == before)
    print("Finder probe: JPEG source \(before.count), copies 1/3/9× \(sizes)")
}

@Test func finderJPGFlattenIsWhiteNotBlack() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let path = fixture.url("clear.PNG")
    let blank = try #require(CGContext(data: nil, width: 48, height: 48, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    blank.clear(CGRect(x: 0, y: 0, width: 48, height: 48))
    let writer = try #require(CGImageDestinationCreateWithURL(path as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(writer, try #require(blank.makeImage()), nil)
    try #require(CGImageDestinationFinalize(writer))
    let result = try await FinderCompression.Batch(files: [path], action: .convert, ratio: 3).process(path)
    let source = try #require(CGImageSourceCreateWithURL(result.destinationURL as CFURL, nil))
    blank.draw(try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)), in: CGRect(x: 0, y: 0, width: 48, height: 48))
    let rgba = try #require(blank.data?.assumingMemoryBound(to: UInt8.self))
    #expect((0..<4).allSatisfy { rgba[$0] > 245 })
}
