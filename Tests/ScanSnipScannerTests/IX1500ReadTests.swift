import Foundation
import Testing
@testable import ScanSnipScanner
@testable import ScanSnipTesting
import ScanSnipProtocol

/// `IX1500Scanner.readInfo()` and `readStatus()` against a scripted iX1500: a greeting on each connection, SCSI
/// answers on the scan channel and the profile list on the control channel. Neither read registers.
@Suite struct IX1500ReadTests {
    static let inquiry = FakeIX1500.inquiry
    static let counters = FakeIX1500.counters
    static func status(chosen: [UInt8]) -> [UInt8] { FakeIX1500.status(chosen: chosen) }

    @Test func infoReadsInquiryAndCountersWithoutRegistering() async throws {
        let scanner = FakeIX1500(status: Self.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil)
        let info = try await IX1500Scanner(transport: scanner).readInfo()
        #expect(info.inquiry?.product == "ScanSnap iX1500")
        #expect(info.inquiry?.revision == "AB00")
        #expect(info.counters?.pages == 1234)
        #expect(info.counters?.others == [1234, 1234])
        #expect(info.status == nil)
        #expect(scanner.controlCommands.isEmpty)
        #expect(scanner.cdbOpcodes == [0x12, 0xD9])
    }

    @Test func statusNamesTheChosenUserAndThisOne() async throws {
        let identity = IX1500Scanner.Identity(mac: [0x02, 0x53, 0x53, 0, 0, 1], userID: String(repeating: "A", count: 32),
                                              hostPort: 55266, name: "ScanSnip")
        let ours = SSNR.hostID(mac: identity.mac)
        let list = """
            {"profiles": [], "version": 3, "conn_user": {"select": {"id": "\(SSNR.hostIDText(mac: identity.mac))", "kind": 1},
             "users": [{"name": "Home Mac", "host_id": "0102030405060708", "color_id": 1},
                       {"name": "ScanSnip", "host_id": "\(SSNR.hostIDText(mac: identity.mac))", "color_id": 8}]}}
            """
        let scanner = FakeIX1500(status: Self.status(chosen: ours), profileList: Array(list.utf8))
        let client = IX1500Scanner(transport: scanner, configuration: .init(identity: identity, profiles: []))
        let status = try await client.readStatus()
        #expect(status.panel == .idle)
        #expect(status.hopperHasPaper == false)
        #expect(status.users.map(\.name) == ["Home Mac", "ScanSnip"])
        #expect(status.chosenUser?.name == "ScanSnip")
        #expect(status.thisUser?.name == "ScanSnip")
        #expect(status.isThisUserChosen)
        // Only the profile list was asked for: no registration.
        #expect(scanner.controlCommands == [SSNR.ControlCommand.json.rawValue])
    }

    @Test func statusWithAnotherUserChosen() async throws {
        let list = """
            {"profiles": [], "version": 3, "conn_user": {"select": {"id": "0102030405060708", "kind": 1},
             "users": [{"name": "Home Mac", "host_id": "0102030405060708"}]}}
            """
        let scanner = FakeIX1500(status: Self.status(chosen: [1, 2, 3, 4, 5, 6, 7, 8]), profileList: Array(list.utf8))
        let status = try await IX1500Scanner(transport: scanner).readStatus()
        #expect(status.chosenUser?.name == "Home Mac")
        #expect(status.thisUser == nil)
        #expect(!status.isThisUserChosen)
    }

    @Test func statusWithNobodyChosenAndNoUserList() async throws {
        let scanner = FakeIX1500(status: Self.status(chosen: [UInt8](repeating: 0, count: 8)),
                                 profileList: Array(#"{"profiles": [], "version": 3}"#.utf8))
        let status = try await IX1500Scanner(transport: scanner).readStatus()
        #expect(status.chosenHostID == nil)
        #expect(status.chosenUser == nil)
        #expect(status.users.isEmpty)
    }
}
