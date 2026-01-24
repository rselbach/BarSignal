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

    func getDefaultGateway() -> String? {
        guard let output = runProcess("/usr/sbin/netstat", arguments: ["-nr"]) else {
            return nil
        }

        for line in output.components(separatedBy: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count >= 2 && parts[0] == "default" {
                return String(parts[1])
            }
        }
        return nil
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
        guard let output = runProcess("/sbin/ping", arguments: ["-c", "1", "-t", "2", host]) else {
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

    func getLocalIP() -> String? {
        guard let output = runProcess("/sbin/ifconfig", arguments: ["en0"]) else {
            return nil
        }

        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("inet ") && !trimmed.contains("127.0.0.1") {
                let parts = trimmed.split(separator: " ")
                if parts.count >= 2 {
                    return String(parts[1])
                }
            }
        }
        return nil
    }

    func getPrimaryInterface() -> String {
        guard let output = runProcess("/sbin/route", arguments: ["-n", "get", "default"]) else {
            return "en0"
        }

        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("interface:") {
                let parts = trimmed.split(separator: ":")
                if parts.count >= 2 {
                    return parts[1].trimmingCharacters(in: .whitespaces)
                }
            }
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

        let lines = output.components(separatedBy: "\n")
        guard lines.count >= 2 else { return InterfaceStats(bytesIn: 0, bytesOut: 0) }

        let dataLine = lines[1]
        let parts = dataLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 10 else { return InterfaceStats(bytesIn: 0, bytesOut: 0) }

        let bytesIn = UInt64(parts[6]) ?? 0
        let bytesOut = UInt64(parts[9]) ?? 0

        return InterfaceStats(bytesIn: bytesIn, bytesOut: bytesOut)
    }

    func getInterfaceUptime(_ interface: String) -> TimeInterval? {
        _ = runProcess("/usr/sbin/networksetup", arguments: ["-getinfo", "Wi-Fi"])

        guard let flagsOutput = runProcess("/bin/ls", arguments: ["-la", "/var/run/resolv.conf"]) else {
            return nil
        }

        let parts = flagsOutput.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 9 else { return nil }

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "MMM d HH:mm"
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")

        let month = String(parts[5])
        let day = String(parts[6])
        let time = String(parts[7])
        let dateString = "\(month) \(day) \(time)"

        var calendar = Calendar.current
        calendar.timeZone = TimeZone.current

        if let date = dateFormatter.date(from: dateString) {
            var components = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
            components.year = calendar.component(.year, from: Date())

            if let fullDate = calendar.date(from: components) {
                var adjustedDate = fullDate
                if fullDate > Date() {
                    adjustedDate = calendar.date(byAdding: .year, value: -1, to: fullDate) ?? fullDate
                }
                return Date().timeIntervalSince(adjustedDate)
            }
        }

        return nil
    }

    private func runProcess(_ executable: String, arguments: [String], checkStatus: Bool = false) -> String? {
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }

        if checkStatus && process.terminationStatus != 0 {
            return nil
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)
    }
}
