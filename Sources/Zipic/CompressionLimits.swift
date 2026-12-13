import Foundation
import TuyaCore

/// Bounded secondary work, not a promise about total process RSS. A single
/// large raster is still allowed, but it consumes the entire shared budget.
struct CompressionLimits: Sendable {
    let workers: Int
    let memory: UInt64

    init(workers: Int, memory: UInt64) {
        self.workers = min(8, max(1, workers))
        self.memory = min(1_536 << 20, max(1, memory))
    }

    static var current: Self {
        let process = ProcessInfo.processInfo
        let cpu = process.activeProcessorCount
        let count = process.isLowPowerModeEnabled ? 2 : cpu - 1
        return Self(workers: min(cpu, count), memory: process.physicalMemory / 8)
    }

    func estimate(_ metadata: ImageMetadata?) -> UInt64 {
        guard let info = metadata, !info.isAnimated, info.sourceFormat != .svg,
              info.pixelWidth > 0, info.pixelHeight > 0, info.fileSize >= 0 else { return memory }
        // Source, rendered canvas, encoder scratch and two encoded candidates.
        // Bound each factor *before* multiplying untrusted dimensions.
        let width = UInt64(info.pixelWidth), height = UInt64(info.pixelHeight)
        guard width <= memory / 24 / height, UInt64(info.fileSize) <= memory / 2 else { return memory }
        return min(memory, (12 << 20) + width * height * 24 + UInt64(info.fileSize) * 2)
    }
}
