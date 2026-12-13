import AppKit
import Combine
import Foundation

/// One coordinator for all workbench windows. Background checks never interrupt
/// a compression, an open/restore dialog or a user working in another app.
@MainActor
final class UpdateChecker: ObservableObject {
    enum Notice: Equatable {
        case available(ZipicUpdate)
        case current
        case failed
        case browserFailed
    }

    typealias Fetch = @Sendable (String) async throws -> ZipicUpdate?
    private static let attemptedKey = "Zipic.UpdateCheck.attemptedAt"
    private static let day: TimeInterval = 24 * 60 * 60
    private let defaults: UserDefaults
    private let installed: String?
    private let fetch: Fetch
    private var deferred: ZipicUpdate?
    @Published private(set) var checking = false

    init(defaults: UserDefaults = .standard,
         installed: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
         fetch: @escaping Fetch = ZipicUpdate.latest(installed:)) {
        self.defaults = defaults
        self.installed = installed
        self.fetch = fetch
    }

    func request(manual: Bool, state: AppState) {
        Task {
            await check(manual: manual) {
                NSApp.isActive && !state.isBusy && state.prompt == nil && NSApp.modalWindow == nil
                    && NSApp.mainWindow?.isVisible == true && NSApp.mainWindow?.attachedSheet == nil
            } present: { notice in
                await Self.respond(to: notice, prompt: Self.show) { NSWorkspace.shared.open($0) }
            }
        }
    }

    func check(manual: Bool, now: Date = Date(),
               canPresent: @MainActor () -> Bool,
               present: @MainActor (Notice) async -> Void) async {
        guard !checking, manual || canPresent() else { return }
        guard let installed else {
            if manual { await present(.failed) }
            return
        }
        let last = defaults.double(forKey: Self.attemptedKey)
        if !manual, last > 0, (0..<Self.day).contains(now.timeIntervalSince1970 - last) {
            if let deferred {
                self.deferred = nil
                checking = true
                await present(.available(deferred))
                checking = false
            }
            return
        }

        checking = true
        defer { checking = false }
        // Persist even on transport failures. A user can always request an immediate retry.
        defaults.set(now.timeIntervalSince1970, forKey: Self.attemptedKey)
        deferred = nil
        do {
            if let update = try await fetch(installed) {
                if manual || canPresent() {
                    await present(.available(update))
                } else {
                    deferred = update
                }
            } else if manual {
                await present(.current)
            }
        } catch {
            if manual { await present(.failed) }
        }
    }

    static func respond(to notice: Notice,
                        prompt: @MainActor (Notice) async -> NSApplication.ModalResponse,
                        open: @MainActor (URL) -> Bool) async {
        let choice = await prompt(notice)
        // The browser is contacted only on an explicit choice in an actual update alert.
        guard case .available(let update) = notice, choice == .alertFirstButtonReturn else { return }
        if !open(update.downloadURL) { _ = await prompt(.browserFailed) }
    }

    private static func show(_ notice: Notice) async -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.alertStyle = .informational
        switch notice {
        case .available(let update):
            alert.messageText = AppStrings.updateAvailable(update.version)
            alert.addButton(withTitle: AppStrings.updateNow)
            alert.addButton(withTitle: AppStrings.updateLater).keyEquivalent = "\u{1b}"
        case .current: alert.messageText = AppStrings.currentVersion
        case .failed: alert.messageText = AppStrings.updateFailed
        case .browserFailed: alert.messageText = AppStrings.openUpdateFailed
        }
        if alert.buttons.isEmpty { alert.addButton(withTitle: AppStrings.ok) }
        if let window = NSApp.mainWindow {
            return await alert.beginSheetModal(for: window)
        }
        // A menu command also works after the last window has been closed.
        return alert.runModal()
    }
}
