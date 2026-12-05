import Foundation
import Testing
@testable import ScanSnipScanner

@Suite struct IX1500IdentityTests {
    @Test func aNewIdentityHasALocallyAdministeredUnicastMAC() {
        for _ in 0..<50 {
            let identity = IX1500Scanner.Identity.generate(name: "ScanSnip")
            #expect(identity.mac.count == 6)
            #expect(identity.mac[0] & 0x02 == 0x02)
            #expect(identity.mac[0] & 0x01 == 0)
        }
    }

    @Test func aNewIdentityHasA32DigitUserIDAndTheDefaultPort() {
        let identity = IX1500Scanner.Identity.generate(name: "ScanSnip")
        #expect(identity.userID.count == 32)
        #expect(identity.userID.allSatisfy { $0.isHexDigit && !$0.isLowercase })
        #expect(identity.hostPort == 55266)
        #expect(identity.name == "ScanSnip")
        #expect(identity.colorID == 1)
        #expect(IX1500Scanner.Identity.generate(name: "ScanSnip").userID != identity.userID)
    }

    @Test func anIdentityRoundTripsThroughJSON() throws {
        let identity = IX1500Scanner.Identity(mac: [0x02, 0x11, 0x22, 0x33, 0x44, 0x55],
                                              userID: String(repeating: "C", count: 32), hostPort: 55266,
                                              name: "ScanSnip", colorID: 4)
        let json = try JSONEncoder().encode(identity)
        let text = try #require(String(data: json, encoding: .utf8))
        #expect(text.contains("\"mac\":\"021122334455\""))
        #expect(text.contains("\"color_id\":4"))
        #expect(try JSONDecoder().decode(IX1500Scanner.Identity.self, from: json) == identity)
    }

    @Test func anIdentityWithoutAColourIsBlue() throws {
        let json = Data("""
            {"mac" : "021122334455", "user_id" : "\(String(repeating: "C", count: 32))", "host_port" : 55266,
             "name" : "ScanSnip"}
            """.utf8)
        #expect(try JSONDecoder().decode(IX1500Scanner.Identity.self, from: json).colorID == 1)
    }
}
