import Foundation
import os

actor NetworkOperations {
    struct InterfaceStats: Sendable, Equatable {
        let bytesIn: UInt64
        let bytesOut: UInt64
    }

    struct DefaultGateways: Sendable, Equatable {
        let ipv4: String?
        let ipv6: String?
    }

    private struct ProcessOutput {
        let stdout: String
        let stderr: String
        let terminationStatus: Int32
    }

    private let logger = Logger(subsystem: "com.rselbach.barsignal", category: "NetworkOperations")

    func getDefaultGateways() -> DefaultGateways {
        guard let output = runProcess("/usr/sbin/netstat", arguments: ["-nr"]) else {
            return DefaultGateways(ipv4: nil, ipv6: nil)
        }

        return Self.parseDefaultGateways(from: output.stdout)
    }

    func getFirstDNS() -> String? {
        guard let output = runProcess("/usr/sbin/scutil", arguments: ["--dns"]) else {
            return nil
        }

        return Self.parseFirstDNS(from: output.stdout)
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

        return Self.parsePingTime(from: output.stdout)
    }

    func measureDNSLookup() -> Double? {
        let start = Date()
        let result = runProcess(
            "/usr/bin/dig",
            arguments: ["google.com", "+stats", "+noall", "+time=2", "+tries=1"],
            timeout: 3
        )
        guard result != nil else {
            return nil
        }
        return Date().timeIntervalSince(start) * 1000
    }

    func getActiveInterfaceAddresses() -> [(name: String, addresses: [String])] {
        guard let output = runProcess("/sbin/ifconfig", arguments: ["-a"]) else {
            return []
        }

        return Self.parseActiveInterfaceAddresses(from: output.stdout)
    }

    func getPrimaryInterface() -> String {
        if let output = runProcess("/sbin/route", arguments: ["-n", "get", "default"]),
           let iface = Self.parseInterface(from: output.stdout) {
            return iface
        }

        if let output = runProcess("/sbin/route", arguments: ["-n", "get", "-inet6", "default"]),
           let iface = Self.parseInterface(from: output.stdout) {
            return iface
        }

        return "en0"
    }

    func getPublicIP() -> String? {
        guard let output = runProcess(
            "/usr/bin/curl",
            arguments: ["--silent", "--show-error", "--fail", "--max-time", "5", "https://api.ipify.org"],
            timeout: 6
        ) else {
            return nil
        }

        let ip = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return ip.isEmpty ? nil : ip
    }

    func getInterfaceStats(_ interface: String) -> InterfaceStats {
        guard let output = runProcess("/usr/sbin/netstat", arguments: ["-ib", "-I", interface]) else {
            return InterfaceStats(bytesIn: 0, bytesOut: 0)
        }

        return Self.parseInterfaceStats(from: output.stdout, interface: interface)
    }

    static func parseDefaultGateways(from output: String) -> DefaultGateways {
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
            guard parts.count >= 2, parts[0] == "default" else {
                continue
            }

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

    static func parseFirstDNS(from output: String) -> String? {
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

    static func parsePingTime(from output: String) -> Double? {
        if let range = output.range(of: "time=") {
            let afterTime = output[range.upperBound...]
            if let msRange = afterTime.range(of: " ms") {
                let timeStr = afterTime[..<msRange.lowerBound]
                return Double(timeStr)
            }
        }
        return nil
    }

    static func parseActiveInterfaceAddresses(from output: String) -> [(name: String, addresses: [String])] {
        var results: [(name: String, addresses: [String])] = []
        var currentName: String?
        var currentAddresses: [String] = []
        var currentFlags = Set<String>()
        var statusActive: Bool?
        var isLoopback = false

        func finalizeCurrent() {
            guard let name = currentName else {
                return
            }
            let isActive = statusActive ?? (currentFlags.contains("UP") && currentFlags.contains("RUNNING"))
            if isActive && !isLoopback && !currentAddresses.isEmpty {
                let deduped = Array(Set(currentAddresses)).sorted()
                results.append((name: name, addresses: deduped))
            }
        }

        for line in output.components(separatedBy: "\n") {
            if line.isEmpty {
                continue
            }

            if !line.hasPrefix(" ") && !line.hasPrefix("\t") && line.contains(":") {
                finalizeCurrent()
                let name = line.split(separator: ":", maxSplits: 1).first.map(String.init)
                currentName = name
                currentAddresses = []
                statusActive = nil
                currentFlags = []

                if let flagsStart = line.range(of: "<"),
                   let flagsEnd = line.range(of: ">", range: flagsStart.upperBound..<line.endIndex) {
                    let flagsString = line[flagsStart.upperBound..<flagsEnd.lowerBound]
                    currentFlags = Set(flagsString.split(separator: ",").map { String($0) })
                }

                isLoopback = currentFlags.contains("LOOPBACK") || name == "lo0"
                continue
            }

            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("status:") {
                let status = trimmed
                    .replacingOccurrences(of: "status:", with: "")
                    .trimmingCharacters(in: .whitespaces)
                statusActive = (status == "active")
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

    static func parseInterfaceStats(from output: String, interface: String) -> InterfaceStats {
        var bytesIn: UInt64 = 0
        var bytesOut: UInt64 = 0
        let lines = output
            .components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let headerLine = lines.first else {
            return InterfaceStats(bytesIn: 0, bytesOut: 0)
        }

        let header = headerLine.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let nameIndex = header.firstIndex(of: "Name") ?? 0
        let bytesInIndex = header.firstIndex(of: "Ibytes")
        let bytesOutIndex = header.firstIndex(of: "Obytes")
        guard let bytesInIndex, let bytesOutIndex else {
            return InterfaceStats(bytesIn: 0, bytesOut: 0)
        }

        for line in lines.dropFirst() {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            let requiredIndex = max(nameIndex, bytesInIndex, bytesOutIndex)
            guard parts.count > requiredIndex else {
                continue
            }
            guard String(parts[nameIndex]) == interface else {
                continue
            }

            let inBytes = UInt64(parts[bytesInIndex]) ?? 0
            let outBytes = UInt64(parts[bytesOutIndex]) ?? 0
            bytesIn = max(bytesIn, inBytes)
            bytesOut = max(bytesOut, outBytes)
        }

        return InterfaceStats(bytesIn: bytesIn, bytesOut: bytesOut)
    }

    static func parseInterface(from output: String) -> String? {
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
        timeout: TimeInterval? = nil
    ) -> ProcessOutput? {
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            logger.error("Failed to run \(executable, privacy: .public): \(error.localizedDescription, privacy: .public)")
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
                logger.error("Command timed out after \(Int(timeout))s: \(executable, privacy: .public) \(arguments.joined(separator: " "), privacy: .public)")
                return nil
            }
        } else {
            process.waitUntilExit()
        }

        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""

        if process.terminationStatus != 0 {
            let stderrTrimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            logger.error(
                "Command failed (\(process.terminationStatus)): \(executable, privacy: .public) \(arguments.joined(separator: " "), privacy: .public) stderr=\(stderrTrimmed, privacy: .public)"
            )
            return nil
        }

        return ProcessOutput(stdout: stdout, stderr: stderr, terminationStatus: process.terminationStatus)
    }
}
