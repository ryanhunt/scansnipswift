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

    /// Each model's one interface, checked on hardware: the iX100 (0x13F4 = 5108) on the iPad, 2026-11-29, the
    /// iX500 (0x132B = 4907) on a Mac, 2026-11-30, and the iX1500 (0x159F = 5535) on a Mac, 2026-12-06 (configuration
    /// 1, interface 0, vendor class, two endpoints). The models not yet checked on hardware take SANE's IDs with the
    /// same interface assumed: the iX1300 (0x162C = 5676), iX1400 (0x1630 = 5680), iX1600 (0x1632 = 5682) and iX500 EE
    /// (0x13F3 = 5107); and the S1500 (0x11A2 = 4514), S500 (0x10FE = 4350), S500M (0x1135 = 4405), S510 (0x1155 =
    /// 4437) and S510M (0x116F = 4463). Sorted by name, "ScanSnapIX1500" comes before "ScanSnapIX500".
    @Test func matchesEveryUSBModel() throws {
        let found = try personalities()
        #expect(found.map(\.name) == ["ScanSnapIX100", "ScanSnapIX1300", "ScanSnapIX1400", "ScanSnapIX1500",
                                      "ScanSnapIX1600", "ScanSnapIX500", "ScanSnapIX500EE", "ScanSnapS1500",
                                      "ScanSnapS500", "ScanSnapS500M", "ScanSnapS510", "ScanSnapS510M"])
        #expect(found.map(\.product) == [5108, 5676, 5680, 5535, 5682, 4907, 5107, 4514, 4350, 4405, 4437, 4463])
        for personality in found {
            #expect(personality.vendor == 1221)
            #expect(personality.configuration == 1 && personality.interface == 0)
        }
        #expect(found.map { ScanSnapModel.matching(usbVendorID: UInt16(1221), productID: UInt16($0.product)) }
                == [.iX100, .iX1300, .iX1400, .iX1500, .iX1600, .iX500, .iX500EE, .s1500, .s500, .s500, .s510, .s510])
        // Every model the library drives over USB can be reached on an iPad.
        for model in ScanSnapModel.usb {
            #expect(model.usbProductIDs.contains { found.map(\.product).contains(Int($0)) }, "\(model.name)")
        }
    }
}
