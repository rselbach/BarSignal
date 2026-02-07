import Foundation
import os

actor NetworkOperations {
    private let logger = Logger(subsystem: "com.rselbach.barsignal", category: "NetworkOperations")

    struct InterfaceStats: Sendable {
        let bytesIn: UInt64
        let bytesOut: UInt64
    }

    struct DefaultGateways: Sendable {
        let ipv4: String?
        let ipv6: String?
    }

    func getDefaultGateways() async -> DefaultGateways {
        guard let output = await runProcess("/usr/sbin/netstat", arguments: ["-nr"]) else {
            logger.debug("Failed to get routing table")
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

    func getFirstDNS() async -> String? {
        guard let output = await runProcess("/usr/sbin/scutil", arguments: ["--dns"]) else {
            logger.debug("Failed to get DNS configuration")
            return nil
        }

        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("nameserver[0]") {
                let parts = trimmed.split(separator: ":", maxSplits: 2)
                if parts.count >= 2 {
                    return parts[1...].joined(separator: ":").trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return nil
    }

    func pingHost(_ host: String) async -> Double? {
        let isIPv6 = host.contains(":")
        let executable = isIPv6 ? "/sbin/ping6" : "/sbin/ping"
        var arguments = ["-c", "1"]
        if isIPv6 {
            arguments.append(contentsOf: ["-i", "2"])
        } else {
            arguments.append(contentsOf: ["-t", "2"])
        }
        arguments.append(host)

        guard let output = await runProcess(executable, arguments: arguments, timeout: 3) else {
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

    func measureDNSLookup() async -> Double? {
        guard let output = await runProcess("/usr/bin/dig", arguments: ["google.com", "+noall", "+stats"], checkStatus: true) else {
            return nil
        }

        // Parse dig's ";; Query time: X msec" line for accurate DNS timing
        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(";; Query time:") {
                let parts = trimmed.split(separator: " ")
                if parts.count >= 4, let ms = Int(parts[3]) {
                    return Double(ms)
                }
            }
        }

        logger.debug("Could not parse dig query time from output")
        return nil
    }

    func getActiveInterfaceAddresses() async -> [(name: String, addresses: [String])] {
        guard let output = await runProcess("/sbin/ifconfig", arguments: ["-a"]) else {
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

    func getPrimaryInterface() async -> String {
        if let output = await runProcess("/sbin/route", arguments: ["-n", "get", "default"]),
           let iface = parseInterface(from: output) {
            return iface
        }

        if let output = await runProcess("/sbin/route", arguments: ["-n", "get", "-inet6", "default"]),
           let iface = parseInterface(from: output) {
            return iface
        }

        logger.info("Could not determine primary interface, falling back to en0")
        return "en0"
    }

    func getPublicIP() async -> String? {
        guard let output = await runProcess("/usr/bin/curl", arguments: ["-s", "-m", "5", "https://api.ipify.org"]) else {
            return nil
        }
        let ip = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ip.isEmpty else { return nil }

        let isIPv4 = ip.range(of: #"^\d{1,3}(\.\d{1,3}){3}$"#, options: .regularExpression) != nil
        let isIPv6 = ip.contains(":") && ip.range(of: #"^[0-9a-fA-F:]+$"#, options: .regularExpression) != nil
        guard isIPv4 || isIPv6 else {
            logger.warning("Public IP response doesn't look like an IP: \(ip.prefix(100))")
            return nil
        }
        return ip
    }

    func getInterfaceStats(_ interface: String) async -> InterfaceStats {
        guard let output = await runProcess("/usr/sbin/netstat", arguments: ["-ib", "-I", interface]) else {
            logger.debug("Failed to get interface stats for \(interface)")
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
                let parts = trimmed.split(separator: ":", maxSplits: 2)
                if parts.count >= 2 {
                    return parts[1...].joined(separator: ":").trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return nil
    }

    // Runs a subprocess off the actor's executor to enable true concurrency.
    // Each call gets its own thread via DispatchQueue.global(), so multiple
    // runProcess calls can execute simultaneously instead of serializing
    // through the actor.
    private nonisolated func runProcess(
        _ executable: String,
        arguments: [String],
        checkStatus: Bool = false,
        timeout: TimeInterval? = nil
    ) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { [logger] in
                let pipe = Pipe()
                let errPipe = Pipe()
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.standardOutput = pipe
                process.standardError = errPipe

                do {
                    try process.run()
                } catch {
                    logger.error("Failed to run \(executable): \(error.localizedDescription)")
                    continuation.resume(returning: nil)
                    return
                }

                if let timeout {
                    let deadline = Date().addingTimeInterval(timeout)
                    while process.isRunning && Date() < deadline {
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                    if process.isRunning {
                        process.terminate()
                        process.waitUntilExit()
                        let cmd = ([executable] + arguments).joined(separator: " ")
                        logger.warning("Process timed out after \(timeout)s: \(cmd)")
                        continuation.resume(returning: nil)
                        return
                    }
                }

                // Read stdout BEFORE waitUntilExit to avoid pipe buffer deadlock
                let data = pipe.fileHandleForReading.readDataToEndOfFile()

                if timeout == nil {
                    process.waitUntilExit()
                }

                if process.terminationStatus != 0 {
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    let stderr = String(data: errData, encoding: .utf8) ?? ""
                    let cmd = ([executable] + arguments).joined(separator: " ")
                    logger.debug("Process exited with status \(process.terminationStatus): \(cmd)\(stderr.isEmpty ? "" : " stderr: \(stderr)")")
                    if checkStatus {
                        continuation.resume(returning: nil)
                        return
                    }
                }

                continuation.resume(returning: String(data: data, encoding: .utf8))
            }
        }
    }
}
