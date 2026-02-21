import AppKit
import ServiceManagement
import Sparkle
import SwiftUI

struct SettingsView: View {
    @ObservedObject var updaterController: UpdaterController
    @AppStorage("launchAtLogin") private var launchAtLogin = false
    @AppStorage("allowExternalChecks") private var allowExternalChecks = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Settings")
                .font(.headline)

            Toggle("Check for updates automatically", isOn: automaticallyChecksForUpdates)

            Toggle("Allow external network checks", isOn: $allowExternalChecks)
                .help("Controls optional checks that reach external hosts (public IP, internet latency, DNS latency).")

            Toggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, newValue in
                    setLaunchAtLogin(newValue)
                }

            HStack {
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 300)
        .onAppear {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
        .onDisappear {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private var automaticallyChecksForUpdates: Binding<Bool> {
        Binding(
            get: { updaterController.automaticallyChecksForUpdates },
            set: { updaterController.automaticallyChecksForUpdates = $0 }
        )
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            print("Failed to \(enabled ? "enable" : "disable") launch at login: \(error)")
        }
    }
}
