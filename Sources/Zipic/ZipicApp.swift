import SwiftUI

@main
struct ZipicApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup(AppStrings.appName) {
            MainWindowView(state: state)
                .frame(minWidth: 560, minHeight: 460)
        }
        .defaultSize(width: 800, height: 580)
        .windowResizability(.contentMinSize)
    }
}
