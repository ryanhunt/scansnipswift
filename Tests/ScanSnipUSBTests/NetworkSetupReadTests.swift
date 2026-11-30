import Foundation
import Testing
import ScanSnipProtocol
import ScanSnipScanner
@testable import ScanSnipUSB

/// An iX500 that answers the Wi-Fi setup reads as in ScanSnap Home's captures (2026-11-29 and 30): each SEND
/// DIAGNOSTIC is answered by the next RECEIVE DIAGNOSTIC, a setup command's reply is busy (`01`) `busyReplies` times
/// first, then the 20-byte header (opcode echoed at 4, data length at 16) and the data, zero-padded to the length
/// asked. Synthetic values only.
actor SimulatedSetupScanner: SCSIChannel {
    static let settings = "[system]\nScannerName=Desk\nWifiMode=0\n[conn]\nPwdMode=1\nPwdCode=157142\n"
        + "[wlan]\nEssid=Net-A\nApAuth=WPA2\nApCiphers=AES\nSecKey=205190\n"
    var settings = SimulatedSetupScanner.settings
    var busyReplies = 1
    var echoWrongOpcode = false
    /// The payload of each join (`0x1006`).
    private(set) var joins: [[UInt8]] = []
    /// The host table's host IDs, in the layout the iX500 answered with one host. `REG HOSTID DATA ` adds to it
    /// unless `registerReplaces` (which of the two the scanner does is what the hardware check is for).
    var hosts: [[UInt8]] = [[2, 0, 0, 0, 0, 1, 0, 0]]
    var registerReplaces = false
    var refuseRegister = false
    func setHostBehaviour(registerReplaces: Bool = false, refuseRegister: Bool = false) {
        self.registerReplaces = registerReplaces
        self.refuseRegister = refuseRegister
    }

    func setSettings(_ text: String) { settings = text }
    private var pending: [UInt8] = []
    private var busyLeft = 0
    /// The 16-character name of each SEND DIAGNOSTIC, and the opcode for setup commands.
    private(set) var sent: [String] = []

    func setFaults(echoWrongOpcode: Bool) { self.echoWrongOpcode = echoWrongOpcode }

    func run(_ cdb: [UInt8], output: [UInt8], inputLength: Int, timeout: Duration) async throws -> SCSIResult {
        switch cdb[0] {
        case 0x1D:
            let name = String(decoding: output.prefix(16), as: UTF8.self)
            switch name {
            case "SETUP NET START ", "SETUP NET END   ": pending = [0]
            case "GET HOSTID LEN  ": pending = [0x00, UInt8(8 + 16 * hosts.count), 0x00, 0x00]
            case "GET HOSTID DATA ":
                pending = [UInt8(hosts.count)] + [UInt8](repeating: 0, count: 7)
                    + hosts.flatMap { $0 + [UInt8](repeating: 0, count: 8) }
            case "CLR HOSTID ADATA":
                hosts = []
                pending = [0, 0]
            case "REG HOSTID DATA ":
                let id = Array(output[16..<24])
                if refuseRegister {
                    pending = [0xFF, 0x00]   // as the iX500 answered, 2026-11-30
                } else {
                    hosts = registerReplaces ? [id] : hosts + [id]
                    pending = [0, 0]
                }
            case "SETUP NET CMD   ":
                let opcode = UInt32(output[20]) | UInt32(output[21]) << 8
                sent.append(name + String(opcode, radix: 16))
                if opcode == 0x1006 { joins.append(Array(output[36...])) }
                pending = reply(opcode)
                busyLeft = busyReplies
                return SCSIResult(data: [], status: SimulatedUSBScanner.status(FujitsuUSB.StatusPacket.good))
            default: pending = []
            }
            sent.append(name)
        case 0x1C:
            var data = pending
            if busyLeft > 0 {
                busyLeft -= 1
                data = [1]
            }
            return SCSIResult(data: Array((data + [UInt8](repeating: 0, count: inputLength)).prefix(inputLength)),
                              status: SimulatedUSBScanner.status(FujitsuUSB.StatusPacket.good))
        default: break
        }
        return SCSIResult(data: [], status: SimulatedUSBScanner.status(FujitsuUSB.StatusPacket.good))
    }

    func close() async {}

    private func le(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(value >> (8 * $0) & 0xFF) } }

    private func reply(_ opcode: UInt32) -> [UInt8] {
        let data: [UInt8] = switch opcode {
        case 0x0A: Array("02.02".utf8) + [UInt8](repeating: 0, count: 11)
        case 0x01: [UInt8(settings.utf8.count), 0, 0, 0]
        case 0x02: Array(settings.utf8)
        case 0x07: { var state = [UInt8](repeating: 0, count: 560); state[116] = 1; return state }()
        case 0x06: [1, 0, 0, 0, 1, 0, 0, 0] + Array("Net-A".utf8) + [UInt8](repeating: 0, count: 31)
            + Array("WPA2".utf8) + [0, 0, 0, 0] + Array("AES".utf8) + [0, 0, 0, 0, 0] + [0xD9, 0xFF, 0xFF, 0xFF, 3, 0, 0, 0]
        default: []
        }
        let echoed = echoWrongOpcode ? opcode + 1 : opcode
        let header: [UInt8] = [0, 0, 0, 0] + le(echoed) + [UInt8](repeating: 0, count: 8)
            + le(UInt32(data.count))
        return header + data
    }
}

@Suite struct NetworkSetupReadTests {
    @Test func readsTheSetupAndEndsTheSession() async throws {
        let device = SimulatedSetupScanner()
        let reading = try await USBScanner(channel: device).readNetworkSetup(listNetworks: true)
        #expect(reading.version == "02.02")
        #expect(reading.settings.value("ScannerName", in: "system") == "Desk")
        #expect(reading.password == "12")
        #expect(reading.isJoined)
        #expect(reading.hostCount == 1)
        #expect(reading.networks == [.init(ssid: "Net-A", authentication: "WPA2", cipher: "AES", signalDBm: -39,
                                           quality: 3)])
        #expect(await device.sent == ["SETUP NET START ", "SETUP NET CMD   a", "SETUP NET CMD   1",
                                      "SETUP NET CMD   2", "SETUP NET CMD   7", "SETUP NET CMD   6",
                                      "GET HOSTID LEN  ", "GET HOSTID DATA ", "SETUP NET END   "])
    }

    @Test func endsTheSessionWhenAReadFails() async throws {
        let device = SimulatedSetupScanner()
        await device.setFaults(echoWrongOpcode: true)
        await #expect(throws: ScannerError.self) { try await USBScanner(channel: device).readNetworkSetup() }
        #expect(await device.sent == ["SETUP NET START ", "SETUP NET CMD   a", "SETUP NET END   "])
    }

    @Test func reappliesTheNetworkFromTheSettings() async throws {
        let device = SimulatedSetupScanner()
        let result = try await USBScanner(channel: device).reapplyNetwork()
        #expect(result.settingsUnchanged && result.after.isJoined)
        #expect(await device.joins == [FujitsuUSB.NetworkSetup.joinPayload(ssid: "Net-A", authentication: "WPA2",
                                                                            cipher: "AES", encodedKey: "205190")])
        #expect(await device.sent == ["SETUP NET START ", "SETUP NET CMD   a", "SETUP NET CMD   1",
                                      "SETUP NET CMD   2", "SETUP NET CMD   7", "SETUP NET CMD   6",
                                      "GET HOSTID LEN  ", "GET HOSTID DATA ", "SETUP NET CMD   1006",
                                      "SETUP NET CMD   a", "SETUP NET CMD   1", "SETUP NET CMD   2",
                                      "SETUP NET CMD   7", "GET HOSTID LEN  ", "GET HOSTID DATA ", "SETUP NET END   "])
    }

    @Test func refusesToReapplyAnythingButWPA2AES() async throws {
        let device = SimulatedSetupScanner()
        await device.setSettings("[system]\nWifiMode=0\n[wlan]\nEssid=Cafe\nApAuth=WPA\nApCiphers=TKIP\nSecKey=205190\n")
        await #expect(throws: ScannerError.self) { try await USBScanner(channel: device).reapplyNetwork() }
        #expect(await device.joins.isEmpty)
        #expect(await device.sent.last == "SETUP NET END   ")
    }

    static let original: [UInt8] = [2, 0, 0, 0, 0, 1, 0, 0]
    static let added: [UInt8] = [2, 0, 0, 0, 0, 2, 0, 0]

    @Test func addsAHostWithoutClearing() async throws {
        let device = SimulatedSetupScanner()
        let change = try await USBScanner(channel: device).addHost(Self.added)
        #expect(change.before.hostIDs == [Self.original])
        #expect(change.after.hostIDs == [Self.original, Self.added])
        #expect(await device.sent == ["SETUP NET START ", "GET HOSTID LEN  ", "GET HOSTID DATA ", "REG HOSTID DATA ",
                                      "GET HOSTID LEN  ", "GET HOSTID DATA ", "SETUP NET END   "])
    }

    @Test func showsAnAddThatReplaced() async throws {
        let device = SimulatedSetupScanner()
        await device.setHostBehaviour(registerReplaces: true)
        let change = try await USBScanner(channel: device).addHost(Self.added)
        #expect(change.after.hostIDs == [Self.added] && !change.after.contains(Self.original))
    }

    @Test func replacesTheTableAsHomePairs() async throws {
        let device = SimulatedSetupScanner()
        _ = try await USBScanner(channel: device).addHost(Self.added)
        let change = try await USBScanner(channel: device).replaceHosts(with: [Self.original])
        #expect(change.before.hostIDs == [Self.original, Self.added])
        #expect(change.after.hostIDs == [Self.original])
        #expect(await device.sent.suffix(8) == ["SETUP NET START ", "GET HOSTID LEN  ", "GET HOSTID DATA ",
                                                "CLR HOSTID ADATA", "REG HOSTID DATA ", "GET HOSTID LEN  ",
                                                "GET HOSTID DATA ", "SETUP NET END   "])
    }

    @Test func endsTheSessionWhenAWriteIsRefused() async throws {
        let device = SimulatedSetupScanner()
        await device.setHostBehaviour(refuseRegister: true)
        await #expect(throws: ScannerError.self) { try await USBScanner(channel: device).addHost(Self.added) }
        #expect(await device.sent.last == "SETUP NET END   ")
        #expect(await device.hosts == [Self.original])
    }

    @Test func readsTheHostTableAlone() async throws {
        let device = SimulatedSetupScanner()
        let table = try await USBScanner(channel: device).readHostTable()
        #expect(table.count == 1 && table.data.count == 24 && table.hostIDs == [Self.original])
        #expect(await device.sent == ["SETUP NET START ", "GET HOSTID LEN  ", "GET HOSTID DATA ", "SETUP NET END   "])
    }

    @Test func refusesToReapplyInAccessPointMode() async throws {
        let device = SimulatedSetupScanner()
        await device.setSettings(SimulatedSetupScanner.settings.replacingOccurrences(of: "WifiMode=0", with: "WifiMode=1"))
        await #expect(throws: ScannerError.self) { try await USBScanner(channel: device).reapplyNetwork() }
        #expect(await device.joins.isEmpty)
        #expect(await device.sent.last == "SETUP NET END   ")
    }
}

