import CoreWLAN
import CoreLocation
import Foundation

@MainActor
class NetworkMonitor: ObservableObject {
    @Published var wifiInfo: WiFiInfo?
    @Published var routerStats: HostStats?
    @Published var internetStats: HostStats?
    @Published var dnsStats: DNSStats?
    @Published var networkInfo: NetworkInfo?
    @Published var lastRefreshDate: Date?
    @Published private(set) var isRefreshing = false
    @Published private(set) var needsLocationForWifi = false

    private var refreshTask: Task<Void, Never>?
    private let historySize = 30
    private let internetIPv4Host = "1.1.1.1"
    private let internetIPv6Host = "2606:4700:4700::1111"
    private let activeRefreshInterval: TimeInterval = 1.5
    private let idleRefreshInterval: TimeInterval = 4
    private let heavyRefreshIntervalActive: TimeInterval = 4
    private let heavyRefreshIntervalIdle: TimeInterval = 10
    private let interfaceSnapshotDuration: TimeInterval = 10
    private let gatewayCacheDuration: TimeInterval = 8
    private let failureBackoffBaseDelay: TimeInterval = 5
    private let failureBackoffMaxDelay: TimeInterval = 60
    private var publicIPCache: (ip: String, fetchedAt: Date)?
    private let publicIPCacheDuration: TimeInterval = 300
    private var isMenuOpen = false
    private var lastFailureBackoffUntil = Date.distantPast
    private var consecutiveFailures = 0

    private let ops = NetworkOperations()
    private var lastHeavyUpdate = Date.distantPast
    private var lastGatewayLookup = Date.distantPast
    private var interfaceCache: (interfaces: [(name: String, addresses: [String])], fetchedAt: Date)?
    private var primaryInterfaceCache: (interface: String, fetchedAt: Date)?
    private var gatewayCache = NetworkOperations.DefaultGateways(ipv4: nil, ipv6: nil)

    private var allowExternalChecks: Bool {
        UserDefaults.standard.bool(forKey: AppSettings.Keys.allowExternalChecks)
    }

    var externalChecksEnabled: Bool {
        allowExternalChecks
    }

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

    deinit {
        refreshTask?.cancel()
    }

    func startMonitoring() {
        refreshTask?.cancel()
        refreshTask = Task {
            while !Task.isCancelled {
                await refresh()
                let now = Date()
                let delay = refreshDelay(for: now)
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    func setMenuOpen(_ isOpen: Bool) {
        isMenuOpen = isOpen
        if isOpen {
            Task {
                await refresh()
            }
        }
    }

    func refresh() async {
        guard !isRefreshing else {
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }

        await updateWiFiInfo()
        let now = Date()
        let shouldCollectDetailedStats = isMenuOpen || networkInfo == nil
        let shouldUpdateHeavy = !isFailureBackoffActive(at: now)
            && now.timeIntervalSince(lastHeavyUpdate) >= heavyRefreshInterval()

        if shouldCollectDetailedStats {
            async let network: Void = updateNetworkInfo()

            if shouldUpdateHeavy {
                lastHeavyUpdate = now
                let gatewaySnapshot = await getCachedGateways(now)
                async let routerTask: Bool = updateRouterStats(gateways: gatewaySnapshot)
                if allowExternalChecks {
                    async let internetTask: Bool = updateInternetStats(gateways: gatewaySnapshot)
                    async let dnsTask: Bool = updateDNSStats()
                    let routerResult = await routerTask
                    let internetResult = await internetTask
                    let dnsResult = await dnsTask
                    let heavySuccess = routerResult && internetResult && dnsResult
                    recordHeavyResult(success: heavySuccess)
                    _ = await network
                } else {
                    internetStats = nil
                    dnsStats = nil
                    recordHeavyResult(success: await routerTask)
                    _ = await network
                }
            } else {
                _ = await network
            }
        }

        lastRefreshDate = Date()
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

        guard let iface else {
            needsLocationForWifi = false
            return nil
        }

        guard let ssid = iface.ssid() else {
            let locationStatus = CLLocationManager().authorizationStatus
            switch locationStatus {
            case .notDetermined, .restricted, .denied:
                needsLocationForWifi = true
            default:
                needsLocationForWifi = false
            }
            return nil
        }

        needsLocationForWifi = false
        var band = "Unknown"
        if let channel = iface.wlanChannel() {
            switch channel.channelBand {
            case .band2GHz: band = "2.4 GHz"
            case .band5GHz: band = "5 GHz"
            case .band6GHz: band = "6 GHz"
            case .bandUnknown: band = "Unknown"
            @unknown default: band = "Unknown"
            }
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

    private func updateRouterStats(gateways: NetworkOperations.DefaultGateways) async -> Bool {
        guard let gateway = gateways.ipv4 ?? gateways.ipv6 else {
            routerStats = nil
            return false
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

        return ping != nil
    }

    private func updateInternetStats(gateways: NetworkOperations.DefaultGateways) async -> Bool {
        guard allowExternalChecks else {
            internetStats = nil
            return true
        }

        guard gateways.ipv4 != nil || gateways.ipv6 != nil else {
            internetStats = nil
            return false
        }

        let host = gateways.ipv4 != nil ? internetIPv4Host : internetIPv6Host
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

        return ping != nil
    }

    private func updateDNSStats() async -> Bool {
        guard allowExternalChecks else {
            dnsStats = nil
            return true
        }

        guard let dns = await ops.getFirstDNS() else {
            dnsStats = nil
            return false
        }

        let lookup = await ops.measureDNSLookup(dnsServer: dns)

        if var existing = dnsStats, existing.ip == dns {
            existing.lookupHistory.append(lookup)
            if existing.lookupHistory.count > historySize {
                existing.lookupHistory.removeFirst()
            }
            dnsStats = existing
        } else {
            dnsStats = DNSStats(ip: dns, lookupHistory: [lookup])
        }

        return lookup != nil
    }

    private func updateNetworkInfo() async {
        let now = Date()
        let snapshot = await getInterfaceSnapshot(now)
        async let interfaceStats = ops.getInterfaceStats(snapshot.interfaceName)
        async let publicIP = resolvePublicIP(now: now)
        let stats = await interfaceStats
        let resolvedPublicIP = await publicIP

        networkInfo = NetworkInfo(
            interfaces: snapshot.interfaces,
            publicIP: resolvedPublicIP,
            interfaceName: snapshot.interfaceName,
            bytesIn: stats.bytesIn,
            bytesOut: stats.bytesOut
        )
    }

    private func resolvePublicIP(now: Date) async -> String? {
        if !allowExternalChecks {
            publicIPCache = nil
            return nil
        }

        if let cached = publicIPCache,
           now.timeIntervalSince(cached.fetchedAt) < publicIPCacheDuration {
            return cached.ip
        }

        let ip = await ops.getPublicIP()
        if let ip {
            publicIPCache = (ip, Date())
        }
        return ip
    }

    private func getInterfaceSnapshot(_ now: Date) async -> (
        interfaces: [(name: String, addresses: [String])],
        interfaceName: String
    ) {
        async let interfaces = getCachedInterfaces(now)
        async let interfaceName = getCachedPrimaryInterface(now)
        return await (interfaces: interfaces, interfaceName: interfaceName)
    }

    private func getCachedInterfaces(_ now: Date) async -> [(name: String, addresses: [String])] {
        if let cached = interfaceCache,
           now.timeIntervalSince(cached.fetchedAt) < interfaceSnapshotDuration {
            return cached.interfaces
        }

        let interfaces = await ops.getActiveInterfaceAddresses()
        interfaceCache = (interfaces: interfaces, fetchedAt: now)
        return interfaces
    }

    private func getCachedPrimaryInterface(_ now: Date) async -> String {
        if let cached = primaryInterfaceCache,
           now.timeIntervalSince(cached.fetchedAt) < interfaceSnapshotDuration {
            return cached.interface
        }

        let interface = await ops.getPrimaryInterface()
        primaryInterfaceCache = (interface: interface, fetchedAt: now)
        return interface
    }

    private func getCachedGateways(_ now: Date) async -> NetworkOperations.DefaultGateways {
        if now.timeIntervalSince(lastGatewayLookup) < gatewayCacheDuration {
            return gatewayCache
        }

        let gateways = await ops.getDefaultGateways()
        gatewayCache = gateways
        lastGatewayLookup = now
        return gateways
    }

    private func refreshDelay(for now: Date) -> TimeInterval {
        if isFailureBackoffActive(at: now) {
            return max(visibleRefreshInterval(), failureBackoffRemaining(at: now))
        }
        return visibleRefreshInterval()
    }

    private func visibleRefreshInterval() -> TimeInterval {
        if isMenuOpen {
            return activeRefreshInterval
        }
        return idleRefreshInterval
    }

    private func heavyRefreshInterval() -> TimeInterval {
        if isMenuOpen {
            return heavyRefreshIntervalActive
        }
        return heavyRefreshIntervalIdle
    }

    private func isFailureBackoffActive(at now: Date) -> Bool {
        now < lastFailureBackoffUntil
    }

    private func failureBackoffRemaining(at now: Date) -> TimeInterval {
        max(0, lastFailureBackoffUntil.timeIntervalSince(now))
    }

    private func recordHeavyResult(success: Bool) {
        if success {
            consecutiveFailures = 0
            lastFailureBackoffUntil = .distantPast
            return
        }

        consecutiveFailures += 1
        let exponent = max(0, Double(consecutiveFailures - 1))
        let delay = min(
            failureBackoffBaseDelay * pow(2.0, exponent),
            failureBackoffMaxDelay
        )
        lastFailureBackoffUntil = Date().addingTimeInterval(delay)
    }
}
