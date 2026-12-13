// Deterministic original images made locally on the benchmark host.
import Foundation
import CoreGraphics
import ImageIO

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let width = 2048, height = 1360
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
for i in 0..<8 {
    try autoreleasepool {
        var seed = UInt32(i + 37)
        var buffer = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = Int(seed >> 27)
                let offset = (y * width + x) * 4
                buffer[offset] = UInt8((x / 13 + y / 7 + i * 15) % 210 + noise)
                buffer[offset+1] = UInt8((x / 16 + y / 31 + i * 9) % 192 + noise)
                buffer[offset+2] = UInt8((x / 120 + y / 11 + i * 8) % 212 + noise)
            }
        }
        let provider = CGDataProvider(data: Data(buffer) as CFData)!
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 4 * width, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        let jpeg = i.isMultiple(of: 2)
        let file = directory.appendingPathComponent("frame-\(i)." + (jpeg ? "jpg" : "png"))
        let uti = (jpeg ? "public.jpeg" : "public.png") as CFString
        guard let dest = CGImageDestinationCreateWithURL(file as CFURL, uti, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let options: [CFString: Any] = jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.98] : [:]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
}
