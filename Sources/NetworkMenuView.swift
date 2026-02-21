import AppKit
import SwiftUI

// Adaptive colors with better contrast in light mode
extension Color {
    static let metricGreen = Color(light: .init(red: 0.13, green: 0.55, blue: 0.13, alpha: 1),
                                   dark: .init(red: 0.3, green: 0.85, blue: 0.4, alpha: 1))
    static let metricYellow = Color(light: .init(red: 0.7, green: 0.5, blue: 0.0, alpha: 1),
                                    dark: .init(red: 1.0, green: 0.8, blue: 0.0, alpha: 1))
    static let metricOrange = Color(light: .init(red: 0.8, green: 0.4, blue: 0.0, alpha: 1),
                                    dark: .orange)

    init(light: NSColor, dark: NSColor) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

struct NetworkMenuView: View {
    @ObservedObject var monitor: NetworkMonitor
    @ObservedObject var updaterController: UpdaterController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @State private var copiedIP = false
    private static let timeFormatter = RelativeDateTimeFormatter()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerSection
            Divider().padding(.vertical, 8)

            if let wifi = monitor.wifiInfo {
                wifiSection(wifi)
            } else {
                noWifiView
            }

            Divider().padding(.vertical, 8)

            if let network = monitor.networkInfo {
                networkSection(network)
            } else {
                placeholderSection("Network", detail: "Collecting network information…")
            }

            Divider().padding(.vertical, 8)

            if let router = monitor.routerStats {
                routerSection(router)
            } else {
                placeholderSection("Router", detail: "Waiting for ping sample…")
            }

            Divider().padding(.vertical, 8)

            if let internet = monitor.internetStats {
                internetSection(internet)
            } else if monitor.networkInfo != nil {
                if monitor.externalChecksEnabled {
                    placeholderSection("Internet", detail: "No external result yet")
                } else {
                    placeholderSection("Internet", detail: "Enable external checks in Settings")
                }
            }

            Divider().padding(.vertical, 8)

            if let dns = monitor.dnsStats {
                dnsSection(dns)
            } else if monitor.networkInfo != nil {
                if monitor.externalChecksEnabled {
                    placeholderSection("DNS", detail: "No external result yet")
                } else {
                    placeholderSection("DNS", detail: "Enable external checks in Settings")
                }
            }

            Divider().padding(.vertical, 8)
            footerSection
        }
        .padding()
        .frame(width: 340)
        .onAppear {
            monitor.setMenuOpen(true)
        }
        .onDisappear {
            monitor.setMenuOpen(false)
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("BarSignal")
                .font(.headline)
            Text("Network diagnostics at a glance")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let lastRefreshDate = monitor.lastRefreshDate {
                Text("Updated \(Self.timeFormatter.localizedString(for: lastRefreshDate, relativeTo: Date()))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                Text("Updating…")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var noWifiView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "wifi.slash")
                .foregroundStyle(.secondary)
            if monitor.needsLocationForWifi {
                HStack(spacing: 4) {
                    Text("Location permission needed for Wi-Fi SSID")
                        .foregroundStyle(.secondary)
                    Button("Open Settings") {
                        openLocationSettings()
                    }
                    .buttonStyle(.link)
                }
            } else {
                Text("Not connected to WiFi")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func wifiSection(_ wifi: NetworkMonitor.WiFiInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(signalColor(rssi: wifi.rssi))
                    .frame(width: 8, height: 8)
                Text(wifi.ssid)
                    .font(.system(.body, weight: .semibold))
                Text(wifi.band)
                    .font(.caption)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.2))
                    .clipShape(Capsule())
                Spacer()
            }

            MetricRow(
                label: "Link Rate",
                value: "\(Int(wifi.txRate))",
                unit: "Mbps",
                color: .metricGreen
            ) {
                Sparkline(wifi.txRateHistory, color: .metricGreen)
            }

            MetricRow(
                label: "Signal",
                value: "\(wifi.rssi)",
                unit: "dBm",
                color: signalColor(rssi: wifi.rssi)
            ) {
                Sparkline(wifi.rssiHistory.map { Double($0) }, color: signalColor(rssi: wifi.rssi))
            }

            Text(wifi.signalDescription)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            MetricRow(
                label: "Noise",
                value: "\(wifi.noise)",
                unit: "dBm",
                color: .metricGreen
            ) {
                Sparkline(wifi.noiseHistory.map { Double($0) }, color: .metricGreen)
            }
        }
    }

    @ViewBuilder
    private func networkSection(_ network: NetworkMonitor.NetworkInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Network")
                    .font(.system(.body, weight: .semibold))
                Text("· \(network.interfaceName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text("Local IPs")
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)
                Menu {
                    if network.interfaces.isEmpty {
                        Text("No active interfaces")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(network.interfaces, id: \.name) { iface in
                        Menu(iface.name) {
                            ForEach(iface.addresses, id: \.self) { address in
                                Button {
                                    copyToPasteboard(address)
                                } label: {
                                    Text(address)
                                        .font(.system(.body, design: .monospaced))
                                }
                            }
                        }
                    }
                } label: {
                    Text("Show")
                        .font(.system(.body, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                Spacer()
            }

            HStack {
                Text("Public IP")
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)
                if let publicIP = network.publicIP {
                    Button {
                        copyToPasteboard(publicIP, showIndicator: true)
                    } label: {
                        HStack(spacing: 4) {
                            Text(publicIP)
                                .font(.system(.body, design: .monospaced))
                            Image(systemName: copiedIP ? "checkmark" : "doc.on.doc")
                                .font(.caption)
                                .foregroundStyle(copiedIP ? Color.metricGreen : Color.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Click to copy")
                } else {
                    Text("—")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 20) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down")
                        .font(.caption)
                        .foregroundStyle(Color.metricGreen)
                    Text(network.bytesInFormatted)
                        .font(.system(.caption, design: .monospaced))
                }
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up")
                        .font(.caption)
                        .foregroundStyle(Color.metricOrange)
                    Text(network.bytesOutFormatted)
                        .font(.system(.caption, design: .monospaced))
                }
                Spacer()
            }
        }
        .font(.callout)
    }

    @ViewBuilder
    private func routerSection(_ router: NetworkMonitor.HostStats) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Router")
                .font(.system(.body, weight: .semibold))

            MetricRow(
                label: "Ping",
                value: router.latestPing.map { String(format: "%.0f", $0) } ?? "—",
                unit: "ms",
                color: pingColor(router.latestPing)
            ) {
                OptionalSparkline(router.pingHistory, color: pingColor(router.latestPing))
            }

            MetricRow(
                label: "Jitter",
                value: router.jitter.map { String(format: "%.1f", $0) } ?? "—",
                unit: "ms",
                color: jitterColor(router.jitter)
            ) {
                jitterSparkline(from: router.pingHistory)
            }

            MetricRow(
                label: "Loss",
                value: String(format: "%.0f", router.lossPercent),
                unit: "%",
                color: lossColor(router.lossPercent)
            ) {
                lossIndicator(router.pingHistory)
            }
        }
    }

    @ViewBuilder
    private func internetSection(_ internet: NetworkMonitor.HostStats) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Internet")
                    .font(.system(.body, weight: .semibold))
                Text("· \(internet.ip)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            MetricRow(
                label: "Ping",
                value: internet.latestPing.map { String(format: "%.0f", $0) } ?? "—",
                unit: "ms",
                color: pingColor(internet.latestPing)
            ) {
                OptionalSparkline(internet.pingHistory, color: pingColor(internet.latestPing))
            }

            MetricRow(
                label: "Jitter",
                value: internet.jitter.map { String(format: "%.1f", $0) } ?? "—",
                unit: "ms",
                color: jitterColor(internet.jitter)
            ) {
                jitterSparkline(from: internet.pingHistory)
            }

            MetricRow(
                label: "Loss",
                value: String(format: "%.0f", internet.lossPercent),
                unit: "%",
                color: lossColor(internet.lossPercent)
            ) {
                lossIndicator(internet.pingHistory)
            }
        }
    }

    @ViewBuilder
    private func dnsSection(_ dns: NetworkMonitor.DNSStats) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("DNS")
                    .font(.system(.body, weight: .semibold))
                Text("· \(dns.ip)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            MetricRow(
                label: "Lookup",
                value: dns.latestLookup.map { String(format: "%.0f", $0) } ?? "—",
                unit: "ms",
                color: dnsColor(dns.latestLookup)
            ) {
                OptionalSparkline(dns.lookupHistory, color: dnsColor(dns.latestLookup))
            }
        }
    }

    private var footerSection: some View {
        HStack {
            Button {
                Task {
                    await monitor.refresh()
                }
            } label: {
                HStack(spacing: 6) {
                    if monitor.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text("Refresh")
                }
            }
            .buttonStyle(.borderless)
            .disabled(monitor.isRefreshing)

            Spacer()

            Button("Check for Updates…") {
                updaterController.checkForUpdates()
            }
            .buttonStyle(.borderless)
            .disabled(!updaterController.canCheckForUpdates)

            Spacer()

            Button("Settings…") {
                dismiss()
                NSApp.setActivationPolicy(.regular)
                openWindow(id: "settings")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    NSApp.activate(ignoringOtherApps: true)
                    NSApp.windows.first { $0.title == "Settings" }?.makeKeyAndOrderFront(nil)
                }
            }
            .buttonStyle(.borderless)

            Spacer()

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
        }
    }

    @ViewBuilder
    private func jitterSparkline(from pingHistory: [Double?]) -> some View {
        let valid = pingHistory.compactMap { $0 }
        let jitters = computeJitters(valid)
        if jitters.count >= 1 {
            Sparkline(jitters, color: jitterColor(jitters.last))
        } else {
            Rectangle()
                .fill(Color.secondary.opacity(0.2))
                .frame(height: 20)
        }
    }

    private func computeJitters(_ valid: [Double]) -> [Double] {
        guard valid.count >= 2 else { return [] }
        return zip(valid.dropFirst(), valid).map { abs($0 - $1) }
    }

    @ViewBuilder
    private func lossIndicator(_ pingHistory: [Double?]) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(pingHistory.suffix(20).enumerated()), id: \.offset) { _, ping in
                Rectangle()
                    .fill(ping != nil ? Color.metricGreen : Color.red)
                    .frame(width: 4, height: 16)
            }
            Spacer()
        }
        .frame(height: 20)
    }

    private func signalColor(rssi: Int) -> Color {
        switch rssi {
        case -50...0: .metricGreen
        case -60..<(-50): .metricGreen
        case -70..<(-60): .metricYellow
        default: .red
        }
    }

    private func pingColor(_ ping: Double?) -> Color {
        guard let ping else { return .red }
        switch ping {
        case 0..<20: return .metricGreen
        case 20..<50: return .metricYellow
        default: return .metricOrange
        }
    }

    private func jitterColor(_ jitter: Double?) -> Color {
        guard let jitter else { return .secondary }
        switch jitter {
        case 0..<10: return .metricGreen
        case 10..<30: return .metricYellow
        default: return .red
        }
    }

    private func lossColor(_ loss: Double) -> Color {
        switch loss {
        case 0: return .metricGreen
        case 0..<5: return .metricYellow
        default: return .red
        }
    }

    private func dnsColor(_ lookup: Double?) -> Color {
        guard let lookup else { return .red }
        switch lookup {
        case 0..<50: return .metricGreen
        case 50..<100: return .metricYellow
        default: return .metricOrange
        }
    }

    @ViewBuilder
    private func placeholderSection(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(.body, weight: .semibold))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func copyToPasteboard(_ value: String, showIndicator: Bool = false) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        if showIndicator {
            copiedIP = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                copiedIP = false
            }
        }
    }

    private func openLocationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct MetricRow<Chart: View>: View {
    let label: String
    let value: String
    let unit: String
    let color: Color
    @ViewBuilder let chart: () -> Chart

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 60, alignment: .leading)

            HStack(spacing: 2) {
                Text(value)
                    .foregroundStyle(color)
                    .font(.system(.body, design: .monospaced, weight: .medium))
                Text(unit)
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }
            .frame(width: 70, alignment: .trailing)

            chart()
                .frame(maxWidth: .infinity)
        }
        .font(.callout)
    }
}
