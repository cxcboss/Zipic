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

    override func beginObservingDirectory(at url: URL) {
        // No paths or filenames in the diagnostic. No folder scan or badge.
        log.info("Finder began observing a scoped folder")
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let files = FIFinderSyncController.default().selectedItemURLs() ?? []
        let observedScope = scope?.allowsMenu(for: files) == true
        let onMain = Thread.isMainThread
        log.notice("Finder query kind=\(menuKind.rawValue, privacy: .public), items=\(files.count, privacy: .public), scoped=\(observedScope, privacy: .public), main=\(onMain, privacy: .public)")
        guard menuKind == .contextualMenuForItems, observedScope else { return nil }

        // Finder may call this synchronous hook on the extension's callback
        // queue. Build AppKit state on the main queue, then hand the completed
        // menu straight back to Finder. No work depending on Finder is done on
        // the main queue, and this path never touches any selected file.
        let receiver = OnCallingThread(value: self)
        let render: @MainActor @Sendable () -> OnCallingThread<NSMenu> = {
            OnCallingThread(value: receiver.value.makeFinderMenu(for: files))
        }
        if onMain { return MainActor.assumeIsolated(render).value }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(render) }.value
    }

    private struct OnCallingThread<T>: @unchecked Sendable {
        let value: T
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
              scope.allowsMenu(for: selection) else {
            log.error("Finder action declined: selection unavailable or outside scope")
            return
        }
        let job = FinderCompression.Batch(files: selection, action: action, ratio: FinderSharedRatio.current(),
                                          validateInput: { scope.safeInput($0) })
        let count = job.files.count, ratio = job.ratio
        log.notice("Native action \(action.rawValue, privacy: .public), files \(count, privacy: .public), ratio \(ratio, privacy: .public)")
        Task { @MainActor in
            _ = NSApplication.shared
            Self.jobs.enqueue(job, clicked: clicked)
        }
    }
}

// The app bundle's entry point is _NSExtensionMain. This registration
// reference also makes the SwiftPM executable independently linkable.
_ = ZipicFinderExtension.self
