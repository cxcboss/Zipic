import AppKit
import CoreFoundation
import Darwin
import Foundation
import OSLog
import UniformTypeIdentifiers

/// Just one read-only setting is granted to the sandboxed extension. It never
/// uses editor preferences or synchronizes any other data with the host.
public enum FinderSharedRatio {
    public static var domain: String { QuickPreferences.appDomain + ".finder-settings" }

    @discardableResult
    public static func publish(_ value: Int) -> Bool {
        CFPreferencesSetAppValue(FinderCompression.settingKey as CFString,
            NSNumber(value: FinderCompression.normalizedRatio(value)), domain as CFString)
        return CFPreferencesAppSynchronize(domain as CFString)
    }

    public static func current(in name: String = domain) -> Int {
        CFPreferencesAppSynchronize(name as CFString)
        let value = CFPreferencesCopyAppValue(FinderCompression.settingKey as CFString, name as CFString) as? NSNumber
        return FinderCompression.normalizedRatio(value?.intValue ?? 0)
    }
}

/// A deliberately bounded Finder Sync scope. Use macOS's two documented
/// folder entitlements; do not register the home directory, external volumes,
/// protected folders or directories reached through symlinks.
public struct FinderMenuScope: Sendable {
    public let directories: Set<URL>

    public init(home: URL) {
        directories = Set(["Downloads", "Pictures"].map {
            home.appendingPathComponent($0, isDirectory: true).standardizedFileURL
        }.filter { $0.path == $0.resolvingSymlinksInPath().path })
    }

    public static func currentUser() -> Self? {
        // A sandboxed process's HOME is its container, not the account home.
        // Query the POSIX account record; the sandbox still gates every access.
        let estimate = sysconf(_SC_GETPW_R_SIZE_MAX)
        let size = estimate > 0 ? Int(estimate) : 16_384
        var entry = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: size)
        let home = buffer.withUnsafeMutableBufferPointer { bytes -> String? in
            guard getpwuid_r(getuid(), &entry, bytes.baseAddress, bytes.count, &result) == 0,
                  result != nil, let path = entry.pw_dir, path.pointee == 47 else { return nil }
            return String(cString: path)
        }
        return home.map { Self(home: URL(fileURLWithPath: $0, isDirectory: true)) }
    }

    public func contains(_ url: URL) -> Bool {
        guard url.isFileURL, !url.hasDirectoryPath else { return false }
        let path = url.standardizedFileURL.pathComponents
        return directories.contains { directory in
            let components = directory.pathComponents
            guard path.count > components.count, path.starts(with: components) else { return false }
            // Treat package contents as implementation details, even if the
            // Finder user opened “Show Package Contents”.
            let packageSuffixes: Set<String> = ["app", "appex", "bundle", "photoslibrary", "photolibrary", "framework", "rtfd"]
            return !path.dropFirst(components.count).dropLast().contains {
                packageSuffixes.contains(($0 as NSString).pathExtension.lowercased())
            }
        }
    }

    /// No decoding, scanning folders, reading metadata or going online while
    /// building a Finder menu. File existence/type is checked at execution.
    public func allowsMenu(for files: [URL]) -> Bool {
        !files.isEmpty && files.allSatisfy(contains) && files.contains {
            let ext = $0.pathExtension.lowercased()
            return UTType(filenameExtension: ext)?.conforms(to: .image) == true || ext == "svg"
        }
    }

    /// Call in the action, never during menu construction. Prevent the
    /// extension from following aliases/symlinks to unrelated folders.
    public func safeInput(_ url: URL) -> Bool {
        guard contains(url),
              url.standardizedFileURL.path == url.resolvingSymlinksInPath().path else { return false }
        return true
    }
}

@MainActor
public enum FinderActionMenu {
    /// One menu specification shared by Finder Sync and the Service fallback.
    public static func commands(for urls: [URL]) -> [FinderAction] {
        let allowed = FinderCompression.available(for: urls)
        return [FinderAction.copy, .webP, .convert, .replace].filter(allowed.contains)
    }

    public static func title(_ action: FinderAction, urls: [URL]) -> String {
        switch action {
        case .replace: return ZipicL10n.string("finder.replace")
        case .copy: return ZipicL10n.string("finder.copy")
        case .webP: return ZipicL10n.string("finder.webP")
        case .convert:
            let base = ZipicL10n.string("finder.convert")
            guard let result = FinderCompression.conversion(for: urls) else { return base }
            return base + (result == .png ? "  JPG → PNG" : "  PNG → JPG")
        }
    }

    public static func symbol(_ action: FinderAction) -> String {
        switch action {
        case .replace: return "arrow.triangle.2.circlepath"
        case .copy: return "plus.square.on.square"
        case .webP: return "globe"
        case .convert: return "arrow.left.arrow.right"
        }
    }
}

@MainActor
public final class NativeFinderJobs {
    private lazy var hud = ProgressHUD()
    private var pending: [(FinderCompression.Batch, TimeInterval)] = []
    private var busy = false
    private let log = Logger(subsystem: "tech.xinxiao.zipic", category: "FinderNative")

    public init() {}

    public func enqueue(_ batch: FinderCompression.Batch, clicked: TimeInterval) {
        pending.append((batch, clicked))
        guard !busy else { return }
        busy = true
        Task {
            while !pending.isEmpty {
                let (job, selectedAt) = pending.removeFirst()
                let total = job.files.count
                guard total > 0 else { continue }
                hud.show(total: total)
                log.notice("Choice to HUD order ms: \((ProcessInfo.processInfo.systemUptime - selectedAt) * 1000, privacy: .public)")
                let failures = await job.run { [weak self] completed, _ in
                    await self?.hud.advance(completed, total: total)
                }
                hud.dismiss()
                log.notice("Choice to finish ms: \((ProcessInfo.processInfo.systemUptime - selectedAt) * 1000, privacy: .public)")
                if failures > 0 { showFailure(failures, total: total) }
            }
            busy = false
        }
    }

    private func showFailure(_ count: Int, total: Int) {
        let alert = NSAlert()
        alert.messageText = total == 1 ? ZipicL10n.string("finder.failed")
            : ZipicL10n.format("finder.failed.batch", String(count))
        alert.alertStyle = .warning
        alert.addButton(withTitle: ZipicL10n.string("ok"))
        NSApplication.shared.activate()
        alert.runModal()
    }
}
