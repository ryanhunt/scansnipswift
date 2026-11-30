import Foundation
import Testing
import ScanSnipProtocol

/// The iPad driver's matching (`Drivers/ScanSnipUSBDriver/ScanSnipUSBDriver/Info.plist`): the iPad gives the app no
/// scanner the driver does not match, and no Mac test would notice one missing.
@Suite struct DriverPersonalityTests {
    private struct Personality {
        let name: String
        let vendor: Int, product: Int, configuration: Int, interface: Int
    }

    private func personalities() throws -> [Personality] {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Drivers/ScanSnipUSBDriver/ScanSnipUSBDriver/Info.plist")
        let plist = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
            as? [String: Any])
        let all = try #require(plist["IOKitPersonalities"] as? [String: [String: Any]])
        return try all.map { name, entry in
            Personality(name: name,
                        vendor: try #require(entry["idVendor"] as? Int),
                        product: try #require(entry["idProduct"] as? Int),
                        configuration: try #require(entry["bConfigurationValue"] as? Int),
                        interface: try #require(entry["bInterfaceNumber"] as? Int))
        }.sorted { $0.name < $1.name }
    }

    /// Both models' one interface, checked on hardware: the iX100 (0x13F4 = 5108) on the iPad, 2026-11-29, and the
    /// iX500 (0x132B = 4907) on a Mac, 2026-11-30 (configuration 1, interface 0, vendor class, two endpoints).
    @Test func matchesTheIX500AndIX100() throws {
        let found = try personalities()
        #expect(found.map(\.name) == ["ScanSnapIX100", "ScanSnapIX500"])
        #expect(found.map(\.product) == [5108, 4907])
        for personality in found {
            #expect(personality.vendor == 1221)
            #expect(personality.configuration == 1 && personality.interface == 0)
        }
        #expect(found.map { ScanSnapModel.matching(usbVendorID: UInt16(1221), productID: UInt16($0.product)) }
                == [.iX100, .iX500])
    }
}
