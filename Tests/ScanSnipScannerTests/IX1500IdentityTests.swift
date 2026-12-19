import Foundation
import Testing
@testable import ScanSnipScanner
import ScanSnipProtocol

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

    @Test func aSavedNameIsNormalisedWithoutChangingTheIdentity() throws {
        let json = Data("""
            {"mac":"021122334455","user_id":"0123456789ABCDEF0123456789ABCDEF","host_port":55266,
             "name":"ChockaDocs - Alex’s MacBook Air","color_id":4}
            """.utf8)
        var identity = try JSONDecoder().decode(IX1500Scanner.Identity.self, from: json)
        #expect(identity.name == "ChockaDocs - Alexs MacBook Ai")
        #expect(identity.mac == [0x02, 0x11, 0x22, 0x33, 0x44, 0x55])
        #expect(identity.userID == "0123456789ABCDEF0123456789ABCDEF")
        #expect(identity.hostPort == 55266)
        #expect(identity.colorID == 4)
        identity.name = "‘’'"
        #expect(identity.name == "ScanSnip")
        #expect(IX1500Scanner.Identity.generate(name: "  Alex’s   desk").name == "Alexs desk")
    }

    /// A transport that records being used: a colour the scanner refuses must stop `addUser()` before any of it.
    private final class UnusedTransport: VENSTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var uses = 0
        var used: Bool { lock.withLock { uses > 0 } }
        private func use() -> ScannerError { lock.withLock { uses += 1 }; return .noAnswer }
        func connect(port: UInt16) async throws -> any VENSStream { throw use() }
        func datagramSocket(port: UInt16) async throws -> any VENSDatagramSocket { throw use() }
        func noticeListener(port: UInt16) async throws -> any VENSNoticeListener { throw use() }
    }

    @Test(arguments: [(9, nil), (1, 9), (1, 0)] as [(Int, Int?)])
    func aColourTheScannerRefusesIsRefusedBeforeConnecting(user: Int, tile: Int?) async {
        let transport = UnusedTransport()
        let identity = IX1500Scanner.Identity(mac: [0x02, 0x11, 0x22, 0x33, 0x44, 0x55],
                                              userID: String(repeating: "C", count: 32), hostPort: 55266,
                                              name: "ScanSnip", colorID: user)
        let tiles = [SSNR.PanelProfile(id: String(repeating: "C", count: 30) + "01", name: "S", iconID: 84, colorID: tile)]
        let scanner = IX1500Scanner(transport: transport, configuration: .init(identity: identity, profiles: tiles))
        await #expect(throws: ScannerError.self) { try await scanner.addUser() }
        #expect(!transport.used)
    }
}
