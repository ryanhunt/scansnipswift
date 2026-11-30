import Testing
@testable import ScanSnipProtocol

// Control command 0x40 (Wi-Fi setup over Wi-Fi). Synthetic bytes laid out as the ScanSnap iOS app's 0x0A request
// and the iX100's reply (captures of 2026-11-27); every expected value worked out by hand.
@Suite struct WiFiToolTests {
    typealias Tool = VENS.WiFiTool

    @Test func controlCommandIs0x40() {
        #expect(VENS.ControlCommand.wifiTool.rawValue == 0x40)
    }

    @Test func versionRequestIsTheAppsBytes() {
        // 00 00 10 00 (big-endian 4096), opcode 0A as u32 LE, 8 zeros, 16 as u32 LE, then zeros to 4100 bytes.
        let expected: [UInt8] = [0, 0, 0x10, 0, 0x0A, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x10, 0, 0, 0]
            + [UInt8](repeating: 0, count: 4080)
        #expect(Tool.request(.version, dataLength: 16) == expected)
        #expect(Tool.bodyLength == 4100)
    }

    @Test func requestsCarryOpcodeAndLengthLittleEndian() {
        // 1204 = 0x04B4; 1928 = 0x0788; 560 = 0x0230.
        let settings = Tool.request(.settings, dataLength: 1204)
        #expect(settings.count == 4100)
        #expect(Array(settings[0..<8]) == [0, 0, 0x10, 0, 0x02, 0, 0, 0])
        #expect(Array(settings[16..<20]) == [0xB4, 0x04, 0, 0])
        let networks = Tool.request(.networks, dataLength: 1928)
        #expect(Array(networks[4..<8]) == [0x06, 0, 0, 0] && Array(networks[16..<20]) == [0x88, 0x07, 0, 0])
        let state = Tool.request(.networkState, dataLength: 560)
        #expect(Array(state[4..<8]) == [0x07, 0, 0, 0] && Array(state[16..<20]) == [0x30, 0x02, 0, 0])
        let length = Tool.request(.settingsLength, dataLength: 0)
        #expect(Array(length[4..<8]) == [0x01, 0, 0, 0] && length[8...].allSatisfy { $0 == 0 })
    }

    /// A reply frame: u32 length (16 + body), `VENS`, 8 zero bytes, then the body.
    static func frame(_ body: [UInt8]) -> [UInt8] {
        let length = UInt32(16 + body.count)
        return [UInt8(length >> 24), UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)]
            + Array("VENS".utf8) + [UInt8](repeating: 0, count: 8) + body
    }

    static func body(opcode: UInt8, data: [UInt8]) -> [UInt8] {
        let head: [UInt8] = [0, 0, 0x10, 0, opcode, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(data.count), 0, 0, 0]
        return head + data + [UInt8](repeating: 0, count: 4100 - head.count - data.count)
    }

    @Test func versionReply() throws {
        let bytes = Self.frame(Self.body(opcode: 0x0A, data: Array("02.02".utf8) + [UInt8](repeating: 0, count: 11)))
        #expect(bytes.count == 0x1014) // the iX100's reply length
        let reply = try #require(Tool.reply(bytes))
        #expect(!reply.isBusy && reply.opcode == 0x0A && reply.data.count == 16 && reply.text == "02.02")
    }

    @Test func settingsLengthReply() throws {
        let reply = try #require(Tool.reply(Self.frame(Self.body(opcode: 0x01, data: [0xB4, 0x04, 0, 0]))))
        #expect(reply.opcode == 1 && reply.settingsLength == 1204)
    }

    @Test func replyNotInTheKnownShapeIsRejected() {
        // The USB busy reply's shape: 01, then zeros.
        #expect(Tool.reply(Self.frame([1] + [UInt8](repeating: 0, count: 4099))) == nil)
        // Too short for the header.
        #expect(Tool.reply(Self.frame([0, 0, 0x10, 0, 0x0A, 0, 0, 0])) == nil)
        // Not a VENS frame.
        var bytes = Self.frame(Self.body(opcode: 0x0A, data: []))
        bytes[4] = UInt8(ascii: "X")
        #expect(Tool.reply(bytes) == nil)
        // Claims more data than it carries.
        var short = Self.frame(Self.body(opcode: 0x0A, data: []))
        short = Array(short.prefix(36))
        short[32] = 5
        #expect(Tool.reply(short) == nil)
    }
}
