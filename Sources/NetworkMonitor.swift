import CoreWLAN
import Foundation
import os

@MainActor
class NetworkMonitor: ObservableObject {
    @Published var wifiInfo: WiFiInfo?
    @Published var routerStats: HostStats?
    @Published var internetStats: HostStats?
    @Published var dnsStats: DNSStats?
    @Published var networkInfo: NetworkInfo?

    private var refreshTask: Task<Void, Never>?
    private let historySize = 30
    private var publicIPCache: (ip: String, fetchedAt: Date)?
    private let publicIPCacheDuration: TimeInterval = 300

    private let ops = NetworkOperations()
    private let logger = Logger(subsystem: "com.rselbach.barsignal", category: "NetworkMonitor")

    struct WiFiInfo {
        let ssid: String
        let band: String
        let channel: Int
        var rssiHistory: [Int]
        var noiseHistory: [Int]
        var txRateHistory: [Double]

        var rssi: Int { rssiHistory.last ?? 0 }
        var noise: Int { noiseHistory.last ?? 0 }
        var txRate: Double { txRateHistory.last ?? 0 }

        var signalQuality: String {
            switch rssi {
            case -50...0: "Excellent"
            case -60..<(-50): "Good"
            case -70..<(-60): "Fair"
            default: "Weak"
            }
        }

        var signalDescription: String {
            switch rssi {
            case -50...0:
                "Excellent signal. You're very close to the access point."
            case -60..<(-50):
                "Good signal for most activities including video calls."
            case -70..<(-60):
                "Functional but not ideal. Walls cost ~3-6 dB each."
            default:
                "Weak signal. Consider moving closer to the router."
            }
        }
    }

    struct HostStats {
        let ip: String
        var pingHistory: [Double?]

        var latestPing: Double? { pingHistory.last ?? nil }

        var jitter: Double? {
            let valid = pingHistory.compactMap { $0 }
            guard valid.count >= 2 else { return nil }
            var diffs: [Double] = []
            for i in 1..<valid.count {
                diffs.append(abs(valid[i] - valid[i-1]))
            }
            return diffs.reduce(0, +) / Double(diffs.count)
        }

        var lossPercent: Double {
            guard !pingHistory.isEmpty else { return 0 }
            let failures = pingHistory.filter { $0 == nil }.count
            return Double(failures) / Double(pingHistory.count) * 100
        }
    }

    struct DNSStats {
        let ip: String
        var lookupHistory: [Double?]

        var latestLookup: Double? { lookupHistory.last ?? nil }
    }

    struct NetworkInfo {
        let interfaces: [(name: String, addresses: [String])]
        let publicIP: String?
        let interfaceName: String
        let bytesIn: UInt64
        let bytesOut: UInt64

        var bytesInFormatted: String { formatBytes(bytesIn) }
        var bytesOutFormatted: String { formatBytes(bytesOut) }

        private func formatBytes(_ bytes: UInt64) -> String {
            let units = ["B", "KB", "MB", "GB", "TB"]
            var value = Double(bytes)
            var unitIndex = 0
            while value >= 1024 && unitIndex < units.count - 1 {
                value /= 1024
                unitIndex += 1
            }
            if unitIndex == 0 {
                return "\(Int(value)) \(units[unitIndex])"
            }
            return String(format: "%.1f %@", value, units[unitIndex])
        }
    }

    init() {
        startMonitoring()
    }

    func startMonitoring() {
        refreshTask?.cancel()
        refreshTask = Task {
            while !Task.isCancelled {
                await refresh()
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    if !Task.isCancelled {
                        logger.error("Refresh loop sleep failed: \(error.localizedDescription, privacy: .public)")
                    }
                    break
                }
            }
        }
    }

    func refresh() async {
        await updateWiFiInfo()

        let gateways = await ops.getDefaultGateways()

        async let router: Void = updateRouterStats(gateways: gateways)
        async let internet: Void = updateInternetStats(gateways: gateways)
        async let dns: Void = updateDNSStats()
        async let network: Void = updateNetworkInfo()

        _ = await (router, internet, dns, network)
    }

    private func updateWiFiInfo() async {
        guard let newInfo = await getWiFiSnapshot() else {
            wifiInfo = nil
            return
        }

        if var existing = wifiInfo, existing.ssid == newInfo.ssid {
            existing.rssiHistory.append(newInfo.rssi)
            existing.noiseHistory.append(newInfo.noise)
            existing.txRateHistory.append(newInfo.txRate)

            if existing.rssiHistory.count > historySize {
                existing.rssiHistory.removeFirst()
            }
            if existing.noiseHistory.count > historySize {
                existing.noiseHistory.removeFirst()
            }
            if existing.txRateHistory.count > historySize {
                existing.txRateHistory.removeFirst()
            }

            wifiInfo = existing
        } else {
            wifiInfo = WiFiInfo(
                ssid: newInfo.ssid,
                band: newInfo.band,
                channel: newInfo.channel,
                rssiHistory: [newInfo.rssi],
                noiseHistory: [newInfo.noise],
                txRateHistory: [newInfo.txRate]
            )
        }
    }

    private struct WiFiSnapshot {
        let ssid: String
        let band: String
        let channel: Int
        let rssi: Int
        let noise: Int
        let txRate: Double
    }

    private func getWiFiSnapshot() async -> WiFiSnapshot? {
        let iface = CWWiFiClient.shared().interface()

        if let iface, let ssid = iface.ssid() {
            let band: String
            if let channel = iface.wlanChannel() {
                switch channel.channelBand {
                case .band2GHz: band = "2.4 GHz"
                case .band5GHz: band = "5 GHz"
                case .band6GHz: band = "6 GHz"
                case .bandUnknown: band = "Unknown"
                @unknown default: band = "Unknown"
                }
            } else {
                band = "Unknown"
            }

            return WiFiSnapshot(
                ssid: ssid,
                band: band,
                channel: iface.wlanChannel()?.channelNumber ?? 0,
                rssi: iface.rssiValue(),
                noise: iface.noiseMeasurement(),
                txRate: iface.transmitRate()
            )
        }

        return nil
    }

    private func updateRouterStats(gateways: NetworkOperations.DefaultGateways) async {
        guard let gateway = gateways.ipv4 ?? gateways.ipv6 else {
            routerStats = nil
            return
        }

        let ping = await ops.pingHost(gateway)

        if var existing = routerStats, existing.ip == gateway {
            existing.pingHistory.append(ping)
            if existing.pingHistory.count > historySize {
                existing.pingHistory.removeFirst()
            }
            routerStats = existing
        } else {
            routerStats = HostStats(ip: gateway, pingHistory: [ping])
        }
    }

    private func updateInternetStats(gateways: NetworkOperations.DefaultGateways) async {
        guard gateways.ipv4 != nil || gateways.ipv6 != nil else {
            internetStats = nil
            return
        }

        let host = gateways.ipv4 != nil ? "1.1.1.1" : "2606:4700:4700::1111"
        let ping = await ops.pingHost(host)

        if var existing = internetStats, existing.ip == host {
            existing.pingHistory.append(ping)
            if existing.pingHistory.count > historySize {
                existing.pingHistory.removeFirst()
            }
            internetStats = existing
        } else {
            internetStats = HostStats(ip: host, pingHistory: [ping])
        }
    }

    private func updateDNSStats() async {
        guard let dns = await ops.getFirstDNS() else {
            dnsStats = nil
            return
        }

        let lookup = await ops.measureDNSLookup()

        if var existing = dnsStats, existing.ip == dns {
            existing.lookupHistory.append(lookup)
            if existing.lookupHistory.count > historySize {
                existing.lookupHistory.removeFirst()
            }
            dnsStats = existing
        } else {
            dnsStats = DNSStats(ip: dns, lookupHistory: [lookup])
        }
    }

    private func updateNetworkInfo() async {
        let interfaces = await ops.getActiveInterfaceAddresses()
        let interfaceName = await ops.getPrimaryInterface()

        var publicIP: String?
        if let cached = publicIPCache,
           Date().timeIntervalSince(cached.fetchedAt) < publicIPCacheDuration {
            publicIP = cached.ip
        } else {
            publicIP = await ops.getPublicIP()
            if let ip = publicIP {
                publicIPCache = (ip, Date())
            }
        }

        let stats = await ops.getInterfaceStats(interfaceName)

        networkInfo = NetworkInfo(
            interfaces: interfaces,
            publicIP: publicIP,
            interfaceName: interfaceName,
            bytesIn: stats.bytesIn,
            bytesOut: stats.bytesOut
        )
    }
}
