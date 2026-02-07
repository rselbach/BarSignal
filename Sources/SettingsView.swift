import AppKit
import ServiceManagement
import Sparkle
import SwiftUI
import os

struct SettingsView: View {
    @ObservedObject var updaterController: UpdaterController
    @AppStorage("launchAtLogin") private var launchAtLogin = false
    @Environment(\.dismiss) private var dismiss
    @State private var showError = false
    @State private var errorMessage = ""
    private let logger = Logger(subsystem: "com.rselbach.barsignal", category: "Settings")

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Settings")
                .font(.headline)

            Toggle("Check for updates automatically", isOn: automaticallyChecksForUpdates)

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
        .alert("Error", isPresented: $showError) {
            Button("OK") {}
        } message: {
            Text(errorMessage)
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
            logger.error("Failed to \(enabled ? "enable" : "disable") launch at login: \(error)")
            launchAtLogin = !enabled
            errorMessage = "Failed to \(enabled ? "enable" : "disable") launch at login: \(error.localizedDescription)"
            showError = true
        }
    }
}
