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
    var busyReplies = 1
    var echoWrongOpcode = false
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
            case "GET HOSTID LEN  ": pending = [0x00, 0x18, 0x00, 0x00]
            case "GET HOSTID DATA ": pending = [1] + [UInt8](repeating: 0, count: 7) + [2, 0, 0, 0, 0, 1, 0, 0]
                + [UInt8](repeating: 0, count: 8)
            case "SETUP NET CMD   ":
                let opcode = UInt32(output[20]) | UInt32(output[21]) << 8
                sent.append(name + String(opcode, radix: 16))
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
        case 0x01: [UInt8(Self.settings.utf8.count), 0, 0, 0]
        case 0x02: Array(Self.settings.utf8)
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
}
