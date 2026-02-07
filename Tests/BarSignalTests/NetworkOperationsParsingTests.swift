import XCTest
@testable import BarSignal

final class NetworkOperationsParsingTests: XCTestCase {
    func testParseDefaultGatewaysReturnsIPv4AndIPv6() {
        let output = """
        Routing tables

        Internet:
        Destination        Gateway            Flags               Netif Expire
        default            192.168.1.1        UGScg                 en0

        Internet6:
        Destination                             Gateway                         Flags               Netif Expire
        default                                 fe80::1%en0                     UGcIg               en0
        """

        let gateways = NetworkOperations.parseDefaultGateways(from: output)

        XCTAssertEqual(gateways.ipv4, "192.168.1.1")
        XCTAssertEqual(gateways.ipv6, "fe80::1%en0")
    }

    func testParseFirstDNSReturnsFirstServer() {
        let output = """
        resolver #1
          nameserver[0] : 1.1.1.1
          nameserver[1] : 9.9.9.9
        """

        XCTAssertEqual(NetworkOperations.parseFirstDNS(from: output), "1.1.1.1")
    }

    func testParsePingTimeReturnsMilliseconds() {
        let output = "64 bytes from 1.1.1.1: icmp_seq=0 ttl=58 time=23.619 ms"
        let ping = NetworkOperations.parsePingTime(from: output)
        XCTAssertNotNil(ping)
        XCTAssertEqual(ping ?? 0, 23.619, accuracy: 0.0001)
    }

    func testParsePingTimeReturnsNilWhenMissing() {
        XCTAssertNil(NetworkOperations.parsePingTime(from: "Request timeout for icmp_seq 0"))
    }

    func testParseActiveInterfaceAddressesFiltersLoopbackAndInactive() {
        let output = """
        lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST> mtu 16384
            inet 127.0.0.1 netmask 0xff000000
        en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
            inet 192.168.1.77 netmask 0xffffff00 broadcast 192.168.1.255
            inet6 fe80::1234%en0 prefixlen 64 secured scopeid 0x4
            status: active
        en7: flags=8822<BROADCAST,SMART,SIMPLEX,MULTICAST> mtu 1500
            inet 10.10.10.2 netmask 0xffffff00 broadcast 10.10.10.255
            status: inactive
        """

        let addresses = NetworkOperations.parseActiveInterfaceAddresses(from: output)

        XCTAssertEqual(addresses.count, 1)
        XCTAssertEqual(addresses.first?.name, "en0")
        XCTAssertEqual(addresses.first?.addresses.sorted(), ["192.168.1.77", "fe80::1234%en0"])
    }

    func testParseInterfaceStatsUsesLargestCounters() {
        let output = """
        Name  Mtu   Network       Address            Ipkts Ierrs    Opkts Oerrs  Coll  Drop     Ibytes    Obytes
        en0   1500  <Link#4>      11:22:33:44:55:66 100   0        90    0      0     0        4096      2048
        en0   1500  192.168.1     192.168.1.77       120   0        110   0      0     0        8192      3072
        """

        let stats = NetworkOperations.parseInterfaceStats(from: output, interface: "en0")

        XCTAssertEqual(stats.bytesIn, 8192)
        XCTAssertEqual(stats.bytesOut, 3072)
    }

    func testParseInterfaceReturnsRouteInterfaceName() {
        let output = """
        route to: default
        interface: en0
        flags: <UP,GATEWAY,DONE,STATIC>
        """

        XCTAssertEqual(NetworkOperations.parseInterface(from: output), "en0")
    }
}
