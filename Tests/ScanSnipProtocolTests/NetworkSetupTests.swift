import Testing
@testable import ScanSnipProtocol

// Synthetic bytes laid out as in ScanSnap Home's iX500 Wi-Fi setup captures (2026-11-29); every expected value
// worked out by hand. No bytes from the captures themselves.
@Suite struct NetworkSetupTests {
    typealias Setup = FujitsuUSB.NetworkSetup

    @Test func sessionCommandsAreSixteenCharacters() {
        #expect(Setup.start == Array("SETUP NET START ".utf8) && Setup.start.count == 16)
        #expect(Setup.end.count == 16 && Setup.commandName.count == 16)
    }

    @Test func versionRequest() {
        // The name, then 00 10 (big-endian 16: no payload), 00 00, opcode 0A as u32 LE, 8 zeros, 16 as u32 LE.
        let expected = Array("SETUP NET CMD   ".utf8)
            + [0x00, 0x10, 0, 0, 0x0A, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x10, 0, 0, 0]
        #expect(Setup.request(.version, dataLength: 16) == expected)
        #expect(Setup.receiveLength(dataLength: 16) == 36)
    }

    @Test func settingsRequestCarriesTheLengthLittleEndian() {
        // 1204 = 4 × 256 + 180 = 0x04B4.
        let request = Setup.request(.settings, dataLength: 1204)
        #expect(request.count == 36)
        #expect(Array(request[20..<24]) == [0x02, 0, 0, 0])
        #expect(Array(request[32..<36]) == [0xB4, 0x04, 0, 0])
        #expect(Setup.receiveLength(dataLength: 560) == 580)
    }

    @Test func busyReply() throws {
        let reply = try #require(Setup.Reply([1] + [UInt8](repeating: 0, count: 23)))
        #expect(reply.isBusy && reply.opcode == 0 && reply.data.isEmpty)
    }

    @Test func settingsLengthReply() throws {
        let bytes: [UInt8] = [0, 0, 0, 0, 1, 0, 0, 0] + [UInt8](repeating: 0, count: 8) + [4, 0, 0, 0, 0xB4, 0x04, 0, 0]
        let reply = try #require(Setup.Reply(bytes))
        #expect(!reply.isBusy && reply.opcode == 1)
        #expect(reply.settingsLength == 1204)
    }

    @Test func versionReplyStopsAtTheFirstNUL() throws {
        var bytes = [UInt8](repeating: 0, count: 36)
        bytes[4] = 0x0A
        bytes[16] = 16
        bytes.replaceSubrange(20..<25, with: Array("02.02".utf8))
        let reply = try #require(Setup.Reply(bytes))
        #expect(reply.opcode == 0x0A && reply.data.count == 16 && reply.text == "02.02")
    }

    @Test func replyShorterThanItsLengthIsRejected() {
        #expect(Setup.Reply([UInt8](repeating: 0, count: 19)) == nil)
        var bytes = [UInt8](repeating: 0, count: 24)
        bytes[16] = 5 // claims 5 bytes, has 4
        #expect(Setup.Reply(bytes) == nil)
    }

    static func entry(_ ssid: String, _ auth: String, _ cipher: String, _ signal: [UInt8], _ quality: UInt8) -> [UInt8] {
        func padded(_ text: String, _ length: Int) -> [UInt8] {
            Array(text.utf8) + [UInt8](repeating: 0, count: length - text.utf8.count)
        }
        return padded(ssid, 36) + padded(auth, 8) + padded(cipher, 8) + signal + [quality, 0, 0, 0]
    }

    @Test func networkList() throws {
        // -39 is 256 - 39 = 217 = 0xD9 in the low byte; -70 is 186 = 0xBA.
        let data: [UInt8] = [2, 0, 0, 0, 2, 0, 0, 0]
            + Self.entry("Net-A", "WPA2", "AES", [0xD9, 0xFF, 0xFF, 0xFF], 3)
            + Self.entry("Cafe", "OPEN", "NONE", [0xBA, 0xFF, 0xFF, 0xFF], 2)
        #expect(data.count == 128)
        let list = try #require(Setup.Network.list(from: data))
        #expect(list == [
            .init(ssid: "Net-A", authentication: "WPA2", cipher: "AES", signalDBm: -39, quality: 3),
            .init(ssid: "Cafe", authentication: "OPEN", cipher: "NONE", signalDBm: -70, quality: 2),
        ])
    }

    @Test func networkListShorterThanItsCountIsRejected() {
        let data: [UInt8] = [3, 0, 0, 0, 3, 0, 0, 0] + Self.entry("Net-A", "WPA2", "AES", [0xD9, 0xFF, 0xFF, 0xFF], 3)
        #expect(Setup.Network.list(from: data) == nil)
        #expect(Setup.Network.list(from: [0, 0, 0, 0, 0, 0, 0, 0]) == [])
    }

    @Test func settingsFile() {
        let text = "[system]\nScannerName=Desk\nWifiMode=0\n[wlan]\nEssid=Home-Net\nEapMode=\n[ap]\nEssid=Direct\nNote=a=b\n"
        let settings = Setup.Settings(data: Array(text.utf8) + [0, 0, 0])
        #expect(settings.sections.map(\.name) == ["system", "wlan", "ap"])
        #expect(settings.value("ScannerName", in: "system") == "Desk")
        #expect(settings.value("Essid", in: "wlan") == "Home-Net")
        #expect(settings.value("Essid", in: "ap") == "Direct")
        #expect(settings.value("EapMode", in: "wlan") == "")
        #expect(settings.value("Note", in: "ap") == "a=b")
        #expect(settings.value("Essid", in: "system") == nil)
        #expect(settings.value("Essid", in: "conn") == nil)
    }

    @Test func settingsFileWithCRLF() {
        let settings = Setup.Settings(text: "ignored=1\r\n[conn]\r\nPwdMode=1\r\n")
        #expect(settings.sections.count == 1)
        #expect(settings.value("PwdMode", in: "conn") == "1")
    }

    @Test func replyLengthsAreHomes() {
        // From the captures: 36, 24, 4100, 580 and 1948 bytes asked.
        #expect([Setup.Opcode.version, .settingsLength, .settings, .networkState, .networks].map(\.replyLength)
            == [36, 24, 4100, 580, 1948])
    }

    @Test func hostTable() {
        #expect(Setup.getHostIDLength == Array("GET HOSTID LEN  ".utf8) && Setup.getHostIDData.count == 16)
        #expect(Setup.hostTableLength([0x00, 0x18, 0x00, 0x00]) == 24)
        #expect(Setup.hostTableLength([0x00, 0x18]) == nil)
    }

    @Test func decodeSecret() {
        // Key characters 'a' (97) and 'Q' (81): 'a' is 97 + 97 + 11 = 205, 'b' 81 + 98 + 11 = 190;
        // '1' is 97 + 49 + 11 = 157, '2' 81 + 50 + 11 = 142.
        #expect(Setup.decodeSecret("205190") == "ab")
        #expect(Setup.decodeSecret("157142") == "12")
        #expect(Setup.decodeSecret("20519") == nil)   // not whole groups
        #expect(Setup.decodeSecret("2a5190") == nil)  // not digits
        #expect(Setup.decodeSecret("011") == nil)     // 11 - 97 - 11 is below zero
        // 180 - 11 - k is printable for every key character k ('A' = 65 to 'z' = 122 gives 104 down to 47), so only
        // the length limits these: 64 characters decode, 65 are longer than the key.
        #expect(Setup.decodeSecret(String(repeating: "180", count: 64))?.count == 64)
        #expect(Setup.decodeSecret(String(repeating: "180", count: 65)) == nil)
    }

    @Test func settingsSecrets() {
        let settings = Setup.Settings(text: "[conn]\nPwdMode=1\nPwdCode=157142\n[ap]\nSecKey=\n")
        #expect(settings.secret("PwdCode", in: "conn") == "12")
        #expect(settings.secret("SecKey", in: "ap") == nil)
        #expect(settings.secret("PwdMode", in: "conn") == nil)
        #expect(settings.secret("PwdCode", in: "ap") == nil)
    }
}
