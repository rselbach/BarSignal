import Foundation
import os

actor NetworkOperations {
    private let logger = Logger(subsystem: "com.rselbach.barsignal", category: "NetworkOperations")

    private enum Command {
        static let netstat = "/usr/sbin/netstat"
        static let scutil = "/usr/sbin/scutil"
        static let ping = "/sbin/ping"
        static let ping6 = "/sbin/ping6"
        static let dig = "/usr/bin/dig"
        static let ifconfig = "/sbin/ifconfig"
        static let route = "/sbin/route"
    }

    private enum CommandTimeout {
        static let defaultSmall = 2.0
        static let defaultMedium = 4.0
    }

    private enum ExternalEndpoint {
        static let publicIP = "https://api.ipify.org"
    }

    struct InterfaceStats: Sendable {
        let bytesIn: UInt64
        let bytesOut: UInt64
    }

    struct DefaultGateways: Sendable {
        let ipv4: String?
        let ipv6: String?
    }

    func getDefaultGateways() -> DefaultGateways {
        guard let output = runProcess(
            Command.netstat,
            arguments: ["-nr"],
            timeout: CommandTimeout.defaultSmall
        ) else {
            logger.error("Failed to get default gateways")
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

            if ipv4 != nil && ipv6 != nil {
                break
            }
        }

        return DefaultGateways(ipv4: ipv4, ipv6: ipv6)
    }

    func getFirstDNS() -> String? {
        guard let output = runProcess(
            Command.scutil,
            arguments: ["--dns"],
            timeout: CommandTimeout.defaultSmall
        ) else {
            logger.error("Failed to read system DNS configuration")
            return nil
        }

        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("nameserver[0]") {
                let parts = trimmed.split(separator: ":", maxSplits: 1)
                if parts.count == 2 {
                    return parts[1].trimmingCharacters(in: .whitespaces)
                }
            }
        }
        logger.error("Failed to parse a system DNS server from scutil output")
        return nil
    }

    func pingHost(_ host: String) -> Double? {
        let isIPv6 = host.contains(":")
        let executable = isIPv6 ? Command.ping6 : Command.ping
        var arguments = ["-c", "1"]
        if !isIPv6 {
            arguments.append(contentsOf: ["-t", "2"])
        }
        arguments.append(host)

        guard let output = runProcess(executable, arguments: arguments, timeout: 3) else {
            logger.error("Ping failed for host: \(host, privacy: .private)")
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

    func measureDNSLookup(dnsServer: String?) -> Double? {
        guard var dnsServer = dnsServer, !dnsServer.isEmpty else { return nil }
        dnsServer = dnsServer.split(separator: "%").first.map(String.init) ?? dnsServer

        let start = Date()
        let result = runProcess(
            Command.dig,
            arguments: ["@\(dnsServer)", ".", "soa", "+time=1", "+tries=1", "+short", "+noall", "+stats"],
            checkStatus: true,
            timeout: CommandTimeout.defaultSmall
        )
        guard result != nil else {
            logger.error("DNS lookup failed for server: \(dnsServer, privacy: .private)")
            return nil
        }
        return Date().timeIntervalSince(start) * 1000
    }

    func getActiveInterfaceAddresses() -> [(name: String, addresses: [String])] {
        guard let output = runProcess(
            Command.ifconfig,
            arguments: ["-a"],
            timeout: CommandTimeout.defaultSmall
        ) else {
            logger.error("Failed to read interface list")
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
        if let output = runProcess(
            Command.route,
            arguments: ["-n", "get", "default"],
            timeout: CommandTimeout.defaultSmall
        ),
           let iface = parseInterface(from: output) {
            return iface
        }

        if let output = runProcess(
            Command.route,
            arguments: ["-n", "get", "-inet6", "default"],
            timeout: CommandTimeout.defaultSmall
        ),
           let iface = parseInterface(from: output) {
            return iface
        }

        let active = getActiveInterfaceAddresses()
        if let fallback = active.first?.name {
            logger.warning("Falling back to primary interface from active list: \(fallback, privacy: .public)")
            return fallback
        }

        logger.error("No primary interface could be resolved; defaulting to en0")
        return "en0"
    }

    func getPublicIP() async -> String? {
        guard let url = URL(string: ExternalEndpoint.publicIP) else {
            logger.error("Invalid public IP URL")
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = CommandTimeout.defaultMedium

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                logger.error("Failed to fetch public IP: invalid response type")
                return nil
            }
            guard (200..<300).contains(http.statusCode) else {
                logger.error("Failed to fetch public IP: HTTP \(http.statusCode)")
                return nil
            }

            let ip = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return ip.isEmpty ? nil : ip
        } catch {
            logger.error("Failed to fetch public IP: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func getInterfaceStats(_ interface: String) -> InterfaceStats {
        guard let output = runProcess(
            Command.netstat,
            arguments: ["-ib", "-I", interface],
            timeout: CommandTimeout.defaultSmall
        ) else {
            logger.error("Failed to read interface stats for: \(interface, privacy: .public)")
            return InterfaceStats(bytesIn: 0, bytesOut: 0)
        }

        var bytesIn: UInt64 = 0
        var bytesOut: UInt64 = 0
        var isCollectingInterface = false

        let lines = output.components(separatedBy: "\n")
        for line in lines.dropFirst() {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 10 else { continue }
            let interfaceName = String(parts[0])
            if interfaceName != interface {
                if isCollectingInterface {
                    break
                }
                continue
            }

            isCollectingInterface = true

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
        let errorPipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = errorPipe

        let sem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            sem.signal()
        }

        do {
            try process.run()
        } catch {
            logger.error("Process failed to start: \(executable, privacy: .public)")
            return nil
        }

        if let timeout {
            if sem.wait(timeout: .now() + timeout) == .timedOut {
                process.terminate()
                _ = sem.wait(timeout: .now() + 1)
                let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                let errorText = String(data: errorData, encoding: .utf8) ?? ""
                if !errorText.isEmpty {
                    logger.error("Command timed out: \(executable, privacy: .public) \(arguments.joined(separator: " "), privacy: .public) stderr: \(errorText, privacy: .public)")
                } else {
                    logger.error("Command timed out: \(executable, privacy: .public) \(arguments.joined(separator: " "), privacy: .public)")
                }
                return nil
            }
        } else {
            _ = sem.wait(timeout: .distantFuture)
        }

        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        let errorText = String(data: errorData, encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            if !errorText.isEmpty {
                logger.error("Command failed (\(process.terminationStatus)): \(executable, privacy: .public) \(arguments.joined(separator: " "), privacy: .public) stderr: \(errorText, privacy: .public)")
            } else {
                logger.error("Command failed (\(process.terminationStatus)): \(executable, privacy: .public) \(arguments.joined(separator: " "), privacy: .public)")
            }
        }

        if checkStatus && process.terminationStatus != 0 {
            return nil
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)
    }
}
