import CryptoKit
import Foundation
import TuyaCore

/// Session-scoped recovery. The compressor supplies the exact digest of the bytes
/// it committed; reading the current path after writing would trust unrelated edits.
struct RestorePoint: Sendable {
    let backupURL: URL
    let originalDigest: Data
    let outputDigest: Data?
}

struct WorkOutcome: Sendable {
    let result: CompressionResult
    let restorePoint: RestorePoint?
}

enum SessionFileError: LocalizedError {
    case sourceChanged, backupChanged, unsafeFile
    var errorDescription: String? {
        switch self {
        case .sourceChanged: return ZipicL10n.text("原文件已变更，已停止写入", "The file changed. Nothing was replaced.")
        case .backupChanged: return ZipicL10n.text("备份未通过校验", "The backup could not be verified.")
        case .unsafeFile: return ZipicL10n.text("不能覆盖此文件", "This file cannot be replaced safely.")
        }
    }
}

enum SessionBackup {
    typealias Compressor = @Sendable (CompressionRequest) async throws -> CompressionResult

    /// Called on a detached worker, never on the UI actor.
    static func process(url: URL, settings: CompressionSettings, directory: URL, previous: RestorePoint?,
                        compressor: Compressor) async throws -> WorkOutcome {
        try Task.checkCancellation()
        if settings.saveMode != .overwriteOriginal && previous == nil {
            let result = try await compressor(.init(inputURL: url, originalURL: url, settings: settings))
            return .init(result: result, restorePoint: nil)
        }

        let fm = FileManager.default
        var disposable: URL?
        defer { if let disposable { try? fm.removeItem(at: disposable) } }

        let backup: URL
        let originalDigest: Data
        let expectedCurrent: Data
        if let previous {
            // Re-encode from the bit-for-bit original, not a lossy prior result.
            guard let expected = previous.outputDigest, try digest(of: url) == expected else {
                throw SessionFileError.sourceChanged
            }
            guard try digest(of: previous.backupURL) == previous.originalDigest else {
                throw SessionFileError.backupChanged
            }
            backup = previous.backupURL
            originalDigest = previous.originalDigest
            expectedCurrent = expected
        } else {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            backup = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
            // Reject symlinks (also rechecked at commit); never overwrite their targets.
            expectedCurrent = try digest(of: url)
            try fm.copyItem(at: url, to: backup)
            disposable = backup
            originalDigest = try digest(of: backup)
            guard originalDigest == expectedCurrent else { throw SessionFileError.sourceChanged }
        }

        try Task.checkCancellation()
        var request = CompressionRequest(inputURL: backup, originalURL: url, settings: settings)
        request.validateOverwrite = {
            guard try digest(of: url) == expectedCurrent else { throw SessionFileError.sourceChanged }
        }
        let result = try await compressor(request)
        // Do not recheck cancellation after commit: correctly report a completed disk write.
        if result.didOverwriteOriginal {
            disposable = nil
            return .init(result: result, restorePoint: .init(backupURL: backup, originalDigest: originalDigest,
                                                               outputDigest: result.writtenContentSHA256))
        }
        return .init(result: result, restorePoint: previous)
    }

    static func restore(_ point: RestorePoint, to source: URL) throws {
        guard let expected = point.outputDigest else { throw SessionFileError.sourceChanged }
        let fm = FileManager.default
        let scratch = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: source, create: true)
        defer { try? fm.removeItem(at: scratch) }
        let staged = scratch.appendingPathComponent("original")
        try fm.copyItem(at: point.backupURL, to: staged)
        guard try digest(of: staged) == point.originalDigest else { throw SessionFileError.backupChanged }

        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var writeError: Error?
        coordinator.coordinate(writingItemAt: source, options: .forReplacing, error: &coordinationError) { coordinatedURL in
            do {
                guard try digest(of: coordinatedURL) == expected else { throw SessionFileError.sourceChanged }
                _ = try fm.replaceItemAt(coordinatedURL, withItemAt: staged, backupItemName: nil, options: .usingNewMetadataOnly)
            } catch {
                writeError = error
            }
        }
        if let error = writeError ?? coordinationError { throw error }
    }

    static func digest(of url: URL) throws -> Data {
        try Task.checkCancellation()
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw SessionFileError.unsafeFile }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        return Data(hasher.finalize())
    }
}
