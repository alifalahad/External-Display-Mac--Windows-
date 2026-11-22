// DEVICES.md D7: what the Mac window tells a PC to type when discovery is
// blocked. The addresses depend on this machine; their form does not.

import XCTest
@testable import ExternalDisplay

final class LocalAddressesTests: XCTestCase {

    func testOnlyAddressesAPCCanReach() {
        let addresses = LocalAddresses.ipv4()
        for address in addresses {
            XCTAssertFalse(address.hasPrefix("127."), "loopback is useless to a PC")
            XCTAssertEqual(address.split(separator: ".").count, 4, address)
        }
        // A direct cable's link-local address is kept, after the others
        if let firstLinkLocal = addresses.firstIndex(where: { $0.hasPrefix("169.254.") }) {
            XCTAssertTrue(addresses[firstLinkLocal...].allSatisfy { $0.hasPrefix("169.254.") })
        }
        if let name = LocalAddresses.localHostName() {
            XCTAssertTrue(name.hasSuffix(".local"), name)
        }
    }

    func testThePortOfASecondCopy() {
        let first = LocalAddresses.whatToType(port: ProtocolConstants.tcpPort)
        XCTAssertFalse(first.contains(":"), "the default port is not written: \(first)")
        let second = LocalAddresses.whatToType(port: 9886)
        guard second != "no network" else { return }
        for item in second.components(separatedBy: " · ") {
            XCTAssertTrue(item.hasSuffix(":9886"), item)
        }
    }
}
