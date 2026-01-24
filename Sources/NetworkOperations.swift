import Foundation

actor NetworkOperations {
    struct WiFiSnapshot: Sendable {
        let ssid: String
        let band: String
        let channel: Int
        let rssi: Int
        let noise: Int
        let txRate: Double
    }

    struct InterfaceStats: Sendable {
        let bytesIn: UInt64
        let bytesOut: UInt64
    }

    struct DefaultGateways: Sendable {
        let ipv4: String?
        let ipv6: String?
    }

    func getWiFiSnapshotFromSystemProfiler() -> WiFiSnapshot? {
        let output = runProcess(
            "/usr/sbin/system_profiler",
            arguments: ["SPAirPortDataType", "-detailLevel", "basic"]
        )
        guard let output else { return nil }

        var ssid: String?
        var channel = 0
        var band = "Unknown"
        var rssi = 0
        var noise = 0
        var txRate: Double = 0

        var inCurrentNetwork = false
        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("Current Network Information:") {
                inCurrentNetwork = true
                continue
            }

            if inCurrentNetwork {
                if trimmed.hasSuffix(":") && !trimmed.contains(" ") {
                    ssid = String(trimmed.dropLast())
                    continue
                }

                if let colonRange = trimmed.range(of: ": ") {
                    let key = String(trimmed[..<colonRange.lowerBound])
                    let value = String(trimmed[colonRange.upperBound...])

                    switch key {
                    case "Channel":
                        let parts = value.components(separatedBy: " ")
                        if let ch = Int(parts[0]) {
                            channel = ch
                        }
                        if value.contains("6GHz") {
                            band = "6 GHz"
                        } else if value.contains("5GHz") {
                            band = "5 GHz"
                        } else if value.contains("2GHz") {
                            band = "2.4 GHz"
                        }
                    case "Signal / Noise":
                        let parts = value.components(separatedBy: " / ")
                        if parts.count == 2 {
                            rssi = Int(parts[0].replacingOccurrences(of: " dBm", with: "")) ?? 0
                            noise = Int(parts[1].replacingOccurrences(of: " dBm", with: "")) ?? 0
                        }
                    case "Transmit Rate":
                        txRate = Double(value) ?? 0
                    default:
                        break
                    }
                }

                if trimmed.hasPrefix("Other Local Wi-Fi Networks:") {
                    break
                }
            }
        }

        guard let ssid else { return nil }

        return WiFiSnapshot(
            ssid: ssid,
            band: band,
            channel: channel,
            rssi: rssi,
            noise: noise,
            txRate: txRate
        )
    }

    func getDefaultGateways() -> DefaultGateways {
        guard let output = runProcess("/usr/sbin/netstat", arguments: ["-nr"]) else {
            return DefaultGateways(ipv4: nil, ipv6: nil)
        }

        enum AddressFamily {
            case ipv4
            case ipv6
        }

        var currentFamily: AddressFamily?
        var ipv4: String?
        var ipv6: String?

        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Internet6:") {
                currentFamily = .ipv6
                continue
            }
            if trimmed.hasPrefix("Internet:") {
                currentFamily = .ipv4
                continue
            }

            let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, parts[0] == "default" else { continue }

            switch currentFamily {
            case .ipv4:
                if ipv4 == nil {
                    ipv4 = String(parts[1])
                }
            case .ipv6:
                if ipv6 == nil {
                    ipv6 = String(parts[1])
                }
            case .none:
                break
            }
        }

        return DefaultGateways(ipv4: ipv4, ipv6: ipv6)
    }

    func getFirstDNS() -> String? {
        guard let output = runProcess("/usr/sbin/scutil", arguments: ["--dns"]) else {
            return nil
        }

        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("nameserver[0]") {
                let parts = trimmed.split(separator: ":")
                if parts.count >= 2 {
                    return parts[1].trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return nil
    }

    func pingHost(_ host: String) -> Double? {
        let isIPv6 = host.contains(":")
        let executable = isIPv6 ? "/sbin/ping6" : "/sbin/ping"
        var arguments = ["-c", "1"]
        if !isIPv6 {
            arguments.append(contentsOf: ["-t", "2"])
        }
        arguments.append(host)

        guard let output = runProcess(executable, arguments: arguments, timeout: 3) else {
            return nil
        }

        if let range = output.range(of: "time=") {
            let afterTime = output[range.upperBound...]
            if let msRange = afterTime.range(of: " ms") {
                let timeStr = afterTime[..<msRange.lowerBound]
                if let ms = Double(timeStr) {
                    return ms
                }
            }
        }
        return nil
    }

    func measureDNSLookup() -> Double? {
        let start = Date()
        let result = runProcess("/usr/bin/dig", arguments: ["google.com", "+stats", "+noall"], checkStatus: true)
        guard result != nil else { return nil }
        return Date().timeIntervalSince(start) * 1000
    }

    func getActiveInterfaceAddresses() -> [(name: String, addresses: [String])] {
        guard let output = runProcess("/sbin/ifconfig", arguments: ["-a"]) else {
            return []
        }

        var results: [(name: String, addresses: [String])] = []

        var currentName: String?
        var currentAddresses: [String] = []
        var currentFlags = Set<String>()
        var statusActive: Bool?
        var isLoopback = false

        func finalizeCurrent() {
            guard let name = currentName else { return }
            let isActive = statusActive ?? (currentFlags.contains("UP") && currentFlags.contains("RUNNING"))
            if isActive && !isLoopback && !currentAddresses.isEmpty {
                let deduped = Array(Set(currentAddresses)).sorted()
                results.append((name: name, addresses: deduped))
            }
        }

        for line in output.components(separatedBy: "\n") {
            if line.isEmpty { continue }
            if !line.hasPrefix(" ") && !line.hasPrefix("\t") && line.contains(":") {
                finalizeCurrent()

                let name = line.split(separator: ":", maxSplits: 1).first.map(String.init)
                currentName = name
                currentAddresses = []
                statusActive = nil
                currentFlags = []

                if let flagsStart = line.range(of: "<"), let flagsEnd = line.range(of: ">", range: flagsStart.upperBound..<line.endIndex) {
                    let flagsString = line[flagsStart.upperBound..<flagsEnd.lowerBound]
                    currentFlags = Set(flagsString.split(separator: ",").map { String($0) })
                }

                isLoopback = currentFlags.contains("LOOPBACK") || name == "lo0"
                continue
            }

            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("status:") {
                let status = trimmed.replacingOccurrences(of: "status:", with: "").trimmingCharacters(in: .whitespaces)
                statusActive = status == "active"
                continue
            }

            if trimmed.hasPrefix("inet6 ") {
                let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true)
                if parts.count >= 2 {
                    currentAddresses.append(String(parts[1]))
                }
                continue
            }

            if trimmed.hasPrefix("inet ") {
                let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true)
                if parts.count >= 2 {
                    currentAddresses.append(String(parts[1]))
                }
            }
        }

        finalizeCurrent()

        return results.sorted { $0.name < $1.name }
    }

    func getPrimaryInterface() -> String {
        if let output = runProcess("/sbin/route", arguments: ["-n", "get", "default"]),
           let iface = parseInterface(from: output) {
            return iface
        }

        if let output = runProcess("/sbin/route", arguments: ["-n", "get", "-inet6", "default"]),
           let iface = parseInterface(from: output) {
            return iface
        }

        return "en0"
    }

    func getPublicIP() -> String? {
        guard let output = runProcess("/usr/bin/curl", arguments: ["-s", "-m", "5", "https://api.ipify.org"]) else {
            return nil
        }
        let ip = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return ip.isEmpty ? nil : ip
    }

    func getInterfaceStats(_ interface: String) -> InterfaceStats {
        guard let output = runProcess("/usr/sbin/netstat", arguments: ["-ib", "-I", interface]) else {
            return InterfaceStats(bytesIn: 0, bytesOut: 0)
        }

        var bytesIn: UInt64 = 0
        var bytesOut: UInt64 = 0

        let lines = output.components(separatedBy: "\n")
        for line in lines.dropFirst() {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 10 else { continue }
            guard String(parts[0]) == interface else { continue }

            let inBytes = UInt64(parts[6]) ?? 0
            let outBytes = UInt64(parts[9]) ?? 0

            bytesIn = max(bytesIn, inBytes)
            bytesOut = max(bytesOut, outBytes)
        }

        return InterfaceStats(bytesIn: bytesIn, bytesOut: bytesOut)
    }

    private func parseInterface(from output: String) -> String? {
        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("interface:") {
                let parts = trimmed.split(separator: ":")
                if parts.count >= 2 {
                    return parts[1].trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return nil
    }

    private func runProcess(
        _ executable: String,
        arguments: [String],
        checkStatus: Bool = false,
        timeout: TimeInterval? = nil
    ) -> String? {
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        if let timeout {
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
                return nil
            }
        } else {
            process.waitUntilExit()
        }

        if checkStatus && process.terminationStatus != 0 {
            return nil
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)
    }
}
