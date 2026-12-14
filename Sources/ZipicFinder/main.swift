import AppKit
import FinderSync
import OSLog
import TuyaCore

/// Finder owns this NSMenu (including its submenu). The extension does its
/// own work inside App Sandbox, not in Finder, and accepts no URLs or commands
/// from a web page, shell, or cross-process message.
@objc(ZipicFinderExtension)
final class ZipicFinderExtension: FIFinderSync {
    private let scope: FinderMenuScope? = .currentUser()
    private let log = Logger(subsystem: "tech.xinxiao.zipic", category: "FinderNative")
    @MainActor private static let jobs = NativeFinderJobs()

    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = scope?.directories ?? []
        log.notice("Native extension initialized with \((self.scope?.directories.count ?? 0), privacy: .public) scoped folders")
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems,
              let files = FIFinderSyncController.default().selectedItemURLs(),
              scope?.allowsMenu(for: files) == true, Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated { makeFinderMenu(for: files) }
    }

    @MainActor
    private func makeFinderMenu(for files: [URL]) -> NSMenu {
        let menu = NSMenu(), actions = NSMenu(title: ZipicL10n.appName)
        let parent = NSMenuItem(title: ZipicL10n.appName, action: nil, keyEquivalent: "")
        parent.image = NSImage(systemSymbolName: "arrow.down.right.and.arrow.up.left", accessibilityDescription: nil)
        menu.autoenablesItems = false
        actions.autoenablesItems = false
        for action in FinderActionMenu.commands(for: files) {
            if action == .replace { actions.addItem(.separator()) }
            let callback: Selector = switch action {
            case .copy: #selector(copyItems(_:))
            case .webP: #selector(webPItems(_:))
            case .convert: #selector(convertItems(_:))
            case .replace: #selector(replaceItems(_:))
            }
            let item = NSMenuItem(title: FinderActionMenu.title(action, urls: files),
                                  action: callback, keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: FinderActionMenu.symbol(action), accessibilityDescription: nil)
            actions.addItem(item)
        }
        parent.submenu = actions
        menu.addItem(parent)
        log.notice("Built Finder-owned native submenu (\(actions.items.count - 1, privacy: .public) actions)")
        return menu
    }

    @objc private func copyItems(_ sender: Any?) { dispatch(.copy) }
    @objc private func webPItems(_ sender: Any?) { dispatch(.webP) }
    @objc private func convertItems(_ sender: Any?) { dispatch(.convert) }
    @objc private func replaceItems(_ sender: Any?) { dispatch(.replace) }

    private func dispatch(_ action: FinderAction) {
        let clicked = ProcessInfo.processInfo.systemUptime
        guard let scope, let selection = FIFinderSyncController.default().selectedItemURLs(),
              scope.allowsMenu(for: selection) else { return }
        var seen = Set<URL>()
        let files = selection.filter { seen.insert($0.standardizedFileURL).inserted }
        let correctFormat = action != .convert || FinderCompression.conversion(for: files) != nil
        let accepted = correctFormat ? files.filter(scope.safeInput) : []
        let blocked = files.count - accepted.count
        let job = FinderCompression.Batch(files: accepted, action: action, ratio: FinderSharedRatio.current())
        let count = files.count, ratio = job.ratio
        log.notice("Native action \(action.rawValue, privacy: .public), files \(count, privacy: .public), ratio \(ratio, privacy: .public)")
        Task { @MainActor in
            _ = NSApplication.shared
            Self.jobs.enqueue(job, rejected: blocked, clicked: clicked)
        }
    }
}

// The app bundle's entry point is _NSExtensionMain. This registration
// reference also makes the SwiftPM executable independently linkable.
_ = ZipicFinderExtension.self
