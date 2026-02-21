import AppKit
import ServiceManagement
import Sparkle
import SwiftUI
import os

struct SettingsView: View {
    @ObservedObject var updaterController: UpdaterController
    @AppStorage(AppSettings.Keys.launchAtLogin) private var launchAtLogin = false
    @AppStorage(AppSettings.Keys.allowExternalChecks) private var allowExternalChecks = true
    private let logger = Logger(subsystem: "com.rselbach.barsignal", category: "SettingsView")
    @Environment(\.dismiss) private var dismiss
    @State private var isSyncingLaunchAtLogin = false
    @State private var launchAtLoginError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Settings")
                .font(.headline)

            Toggle("Check for updates automatically", isOn: automaticallyChecksForUpdates)

            Toggle("Allow external network checks", isOn: $allowExternalChecks)
                .help("Controls optional checks that reach external hosts (public IP, internet latency, DNS latency).")

            Toggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, newValue in
                    guard !isSyncingLaunchAtLogin else {
                        return
                    }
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
            isSyncingLaunchAtLogin = true
            launchAtLogin = SMAppService.mainApp.status == .enabled
            isSyncingLaunchAtLogin = false
        }
        .onDisappear {
            NSApp.setActivationPolicy(.accessory)
        }
        .alert("Unable to update launch-at-login", isPresented: Binding(
            get: { launchAtLoginError != nil },
            set: { if !$0 { launchAtLoginError = nil } }
        )) {
            Button("OK", role: .cancel) {
                launchAtLoginError = nil
            }
        } message: {
            if let launchAtLoginError {
                Text(launchAtLoginError)
            }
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
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            logger.error("Failed to \(enabled ? "enable" : "disable") launch at login: \(error.localizedDescription, privacy: .public)")
            launchAtLoginError = "Failed to \(enabled ? "enable" : "disable") launch at login: \(error.localizedDescription)"
        }
    }
}
