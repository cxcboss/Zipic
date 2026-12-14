import AppKit
import Foundation
import OSLog
import TuyaCore

/// Embedded LSUIElement app: Finder never needs to start the editor, create
/// an NSWindow scene, load thumbnails or check for updates.
@main
@MainActor
enum ZipicQuick {
    static func main() {
        let app = NSApplication.shared
        let delegate = QuickService()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class QuickService: NSObject, NSApplicationDelegate {
    private var shutdown: Task<Void, Never>?
    private lazy var hud = ProgressHUD()
    private var waiting: [(job: FinderCompression.Batch, clicked: TimeInterval)] = []
    private var working = false
    private var menuOpen = false
    private var selected: FinderAction?
    private let log = Logger(subsystem: "tech.xinxiao.zipic", category: "Finder")
    private let started = ProcessInfo.processInfo.systemUptime

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        log.notice("Provider registered ms: \((ProcessInfo.processInfo.systemUptime - self.started) * 1000, privacy: .public)")
        stopWhenIdle()
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    static func files(from board: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let items = board.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
           !items.isEmpty { return items.filter(\.isFileURL) }
        if let paths = board.propertyList(forType: .init("NSFilenamesPboardType")) as? [String] {
            return paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
        }
        return []
    }

    /// The operation is *never* chosen by userData or a URL parameter. Only
    /// the real menu selection can initiate writes, especially replacement.
    @objc(zipicQuick:userData:error:)
    func receive(_ pasteboard: NSPasteboard, userData: String?,
                 error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let received = ProcessInfo.processInfo.systemUptime
        let urls = Self.files(from: pasteboard)
        guard !urls.isEmpty else {
            error.pointee = ZipicL10n.string("finder.failed") as NSString
            return
        }
        guard !menuOpen else { return }
        menuOpen = true
        shutdown?.cancel()
        let anchor = NSEvent.mouseLocation
        // Return immediately to the calling service client. Do not keep
        // Finder waiting for the menu choice or a long encode.
        DispatchQueue.main.async { [self] in
            selected = nil
            let menu = makeMenu(for: urls)
            log.notice("Service request to menu ready ms: \((ProcessInfo.processInfo.systemUptime - received) * 1000, privacy: .public)")
            menu.popUp(positioning: nil, at: anchor, in: nil)
            menuOpen = false
            guard let action = selected else { stopWhenIdle(); return }
            let settings = UserDefaults(suiteName: QuickPreferences.appDomain)
            let batch = FinderCompression.Batch(files: urls, action: action,
                ratio: settings?.integer(forKey: FinderCompression.settingKey) ?? 0)
            enqueue(batch)
        }
    }

    func makeMenu(for urls: [URL]) -> NSMenu {
        let menu = NSMenu(title: ZipicL10n.appName)
        menu.autoenablesItems = false
        let supported = FinderCompression.available(for: urls)
        for (action, symbol) in [(FinderAction.copy, "plus.square.on.square"),
                                 (.webP, "globe"), (.convert, "arrow.left.arrow.right"), (.replace, "arrow.triangle.2.circlepath")] {
            guard supported.contains(action) else { continue }
            if action == .replace { menu.addItem(.separator()) }
            let title = switch action {
            case .replace: ZipicL10n.string("finder.replace")
            case .copy: ZipicL10n.string("finder.copy")
            case .webP: ZipicL10n.string("finder.webP")
            case .convert: ZipicL10n.string("finder.convert")
            }
            let item = menu.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.representedObject = action.rawValue
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            if action == .convert, let result = FinderCompression.conversion(for: urls) {
                item.title += result == .png ? "  JPG → PNG" : "  PNG → JPG"
            }
        }
        return menu
    }

    private var clicked = 0.0

    @objc private func choose(_ sender: NSMenuItem) {
        clicked = ProcessInfo.processInfo.systemUptime
        guard let raw = sender.representedObject as? String else { return }
        selected = FinderAction(rawValue: raw)
    }

    private func enqueue(_ batch: FinderCompression.Batch) {
        waiting.append((batch, clicked))
        if working { return }
        working = true
        Task {
            while !waiting.isEmpty {
                let (job, selectedAt) = waiting.removeFirst()
                hud.show(total: job.files.count)
                log.notice("Choice to HUD order ms: \((ProcessInfo.processInfo.systemUptime - selectedAt) * 1000, privacy: .public)")
                let failed = await job.run { [weak self] completed, total in
                    await self?.hud.advance(completed, total: total)
                }
                hud.dismiss()
                log.notice("Choice to finish ms: \((ProcessInfo.processInfo.systemUptime - selectedAt) * 1000, privacy: .public)")
                if failed > 0 { showFailure(count: failed, total: job.files.count) }
            }
            working = false
            stopWhenIdle()
        }
    }

    static func failureTitle(count: Int, total: Int) -> String {
        total == 1 ? ZipicL10n.string("finder.failed") : ZipicL10n.format("finder.failed.batch", String(count))
    }

    private func showFailure(count: Int, total: Int) {
        let alert = NSAlert()
        alert.messageText = Self.failureTitle(count: count, total: total)
        alert.alertStyle = .warning
        alert.addButton(withTitle: ZipicL10n.string("ok"))
        NSApp.activate()
        alert.runModal()
    }

    private func stopWhenIdle() {
        shutdown?.cancel()
        shutdown = Task {
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard !working, !menuOpen, waiting.isEmpty else { return }
            NSApp.terminate(nil)
        }
    }
}
