import Foundation
import ImageIO
@main struct Bench {
 static func main() async throws {
 let args=CommandLine.arguments, dir=URL(fileURLWithPath: args[1]), out=URL(fileURLWithPath: args[2])
 try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
 let cases: [(String,String, CompressionSettings)] = [
 ("photo-jpeg","field.jpg",.init()),("png-webp","field.png",.init(outputFormat:.webP)),
 ("graphic-png","graphic.png",.init()),("webp-png","graphic.webp",.init(outputFormat:.png)),
 ("heic-jpeg","field.heic",.init(maxWidth:1400,outputFormat:.jpg)),
 ("target-easy","field.jpg",.init(compressionMode:.targetSize,targetSizeKB:4096)),
 ("target-tight","field.png",.init(compressionMode:.targetSize,targetSizeKB:64,outputFormat:.jpg)),
 ("target-medium","field.png",.init(compressionMode:.targetSize,targetSizeKB:350,outputFormat:.jpg))]
 for (name,f,var s) in cases {
 let url=dir.appendingPathComponent(f); let target=out.appendingPathComponent(name); s.saveMode = name == "target-easy" ? .originalFolder : .customFolder; s.customDirectory=target
 let start=ProcessInfo.processInfo.systemUptime
 let r=try await CompressionEngine.compress(.init(inputURL:url,originalURL:url,settings:s))
 let elapsed=ProcessInfo.processInfo.systemUptime-start
 let dest=out.appendingPathComponent(name+"."+r.codec.fileExtension)
 try FileManager.default.copyItem(at:r.destinationURL,to:dest)
 if r.didWriteOutput && r.destinationURL != dest {try FileManager.default.removeItem(at:r.destinationURL)}
 print([name,String(format:"%.6f",elapsed),String(r.originalSize),String(r.outputSize),"\(r.pixelWidth)x\(r.pixelHeight)",r.didWriteOutput ? "written":"kept"].joined(separator:"\t"))
 }
 }
}
