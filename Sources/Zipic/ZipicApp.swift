import SwiftUI
import TuyaCore

@main
struct ZipicApp: App {
    @StateObject private var state = AppState()
    @StateObject private var updates = UpdateChecker()
    @Environment(\.scenePhase) private var scenePhase

    private var idle: Bool { scenePhase == .active && !state.isBusy && state.prompt == nil }

    var body: some Scene {
        WindowGroup(AppStrings.appName) {
            MainWindowView(state: state)
                .frame(minWidth: 650, minHeight: 550)
                .task {
                    FinderSharedRatio.publish(UserDefaults.standard.integer(forKey: FinderCompression.settingKey))
                    FinderRegistration.refresh()
                }
                .task(id: idle) {
                    guard idle else { return }
                    // Keep networking and prompts off the first paint and out of active jobs.
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    updates.request(manual: false, state: state)
                }
        }
        .defaultSize(width: 960, height: 690)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(updates.checking ? AppStrings.checkingUpdates : AppStrings.checkUpdates) {
                    updates.request(manual: true, state: state)
                }
                .disabled(updates.checking)
            }
        }

        Settings { FinderSettings() }
    }
}
