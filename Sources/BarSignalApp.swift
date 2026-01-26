import SwiftUI

@main
struct BarSignalApp: App {
    @StateObject private var networkMonitor = NetworkMonitor()
    @StateObject private var updaterController = UpdaterController()

    var body: some Scene {
        MenuBarExtra {
            NetworkMenuView(monitor: networkMonitor, updaterController: updaterController)
        } label: {
            Image(systemName: "chart.bar.fill")
        }
        .menuBarExtraStyle(.window)

        Window("Settings", id: "settings") {
            SettingsView(updaterController: updaterController)
        }
        .windowResizability(.contentSize)
    }
}
