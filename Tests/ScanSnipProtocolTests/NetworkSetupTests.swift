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

    @Test func networkNamedIgnoresQuoteStyle() {
        func network(_ ssid: String, _ dBm: Int = -50) -> Setup.Network {
            .init(ssid: ssid, authentication: "WPA2", cipher: "AES", signalDBm: dBm, quality: 3)
        }
        // As the iX500 listed an iPhone's hotspot: a straight apostrophe (0x27).
        let seen = [network("Net-A"), network("Sam's Phone")]
        #expect(Setup.Network.named("Net-A", in: seen)?.ssid == "Net-A")
        #expect(Setup.Network.named("Sam's Phone", in: seen)?.ssid == "Sam's Phone")
        // Typed or copied with the phone's curly apostrophe (U+2019): the scanner's name comes back.
        #expect(Setup.Network.named("Sam\u{2019}s Phone", in: seen)?.ssid == "Sam's Phone")
        // The other way round: the scanner lists a curly one, the user types a straight one.
        #expect(Setup.Network.named("Kim's Phone", in: [network("Kim\u{2019}s Phone")])?.ssid == "Kim\u{2019}s Phone")
        #expect(Setup.Network.named("\u{201C}Lab\u{201D}", in: [network("\"Lab\"")])?.ssid == "\"Lab\"")
        // Nothing else is loosened: case, spaces and other letters still count.
        #expect(Setup.Network.named("net-a", in: seen) == nil)
        #expect(Setup.Network.named("Sams Phone", in: seen) == nil)
        // The same name twice (two access points) is one network; two different names that match loosely are not.
        #expect(Setup.Network.named("Kim\u{2019}s", in: [network("Kim's", -40), network("Kim's", -70)])?.signalDBm == -40)
        #expect(Setup.Network.named("Kim\u{2018}s", in: [network("Kim's"), network("Kim\u{2019}s")]) == nil)
        // An exact match wins over loose ones.
        #expect(Setup.Network.named("Kim\u{2019}s", in: [network("Kim's"), network("Kim\u{2019}s")])?.ssid == "Kim\u{2019}s")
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

    @Test func hostTableWrites() {
        // "CLR HOSTID ADATA" is 16 characters; "REG HOSTID DATA " (with its space) then 8 + 8 bytes is 32, as Home sent.
        #expect(Setup.clearHostIDs == [0x43, 0x4C, 0x52, 0x20, 0x48, 0x4F, 0x53, 0x54, 0x49, 0x44, 0x20,
                                       0x41, 0x44, 0x41, 0x54, 0x41])
        let id: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00]
        let register = Setup.registerHostID(id)
        #expect(register.count == 32)
        #expect(register.prefix(16) == [0x52, 0x45, 0x47, 0x20, 0x48, 0x4F, 0x53, 0x54, 0x49, 0x44, 0x20,
                                        0x44, 0x41, 0x54, 0x41, 0x20])
        #expect(Array(register[16..<24]) == id && register.suffix(8).allSatisfy { $0 == 0 })
        #expect(Setup.hostCommandReplyLength == 2)
        // Done: 00 00, and 80 00 (CLR of an empty table, 2026-12-01). Refused: ff 00 (a second REG, 2026-11-30).
        #expect(Setup.hostCommandSucceeded([0x00, 0x00]))
        #expect(Setup.hostCommandSucceeded([0x80, 0x00]))
        #expect(!Setup.hostCommandSucceeded([0xFF, 0x00]))
        #expect(!Setup.hostCommandSucceeded([0x00]))
    }

    @Test func hostTableLayout() {
        let a: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0x00, 0x0A, 0x00, 0x00]
        let b: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0x00, 0x0B, 0x00, 0x00]
        let zeros8 = [UInt8](repeating: 0, count: 8)
        // One host, as the iX500 answered: 24 bytes, count 1, the host ID at 8.
        let one = Setup.HostTable(data: [1] + [UInt8](repeating: 0, count: 7) + a + zeros8)
        #expect(one.count == 1 && one.hostIDs == [a])
        #expect(one.contains(a) && !one.contains(b))
        // Two hosts in the same 16-byte records: 40 bytes.
        let two = Setup.HostTable(data: [2] + [UInt8](repeating: 0, count: 7) + a + zeros8 + b + zeros8)
        #expect(two.hostIDs == [a, b] && two.contains(b))
        // Empty: 8 bytes.
        #expect(Setup.HostTable(data: zeros8).hostIDs == [])
        // Not that layout: the count disagrees with the length, or a record has more than a host ID.
        #expect(Setup.HostTable(data: [2] + [UInt8](repeating: 0, count: 7) + a + zeros8).hostIDs == nil)
        #expect(Setup.HostTable(data: [1] + [UInt8](repeating: 0, count: 7) + a + [1] + zeros8.dropLast()).hostIDs == nil)
        // contains() still finds a host ID whatever the layout.
        #expect(Setup.HostTable(data: [2] + [UInt8](repeating: 0, count: 7) + a).contains(a))
        #expect(Setup.HostTable(data: []).count == nil && !Setup.HostTable(data: []).contains(a))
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

    @Test func encodeSecret() {
        // The inverse of decodeSecret: '1' is 97 + 49 + 11 = 157, '2' 81 + 50 + 11 = 142; 'A' is 97 + 65 + 11 = 173,
        // 'a' 81 + 97 + 11 = 189.
        #expect(Setup.encodeSecret("12") == "157142")
        #expect(Setup.encodeSecret("Aa") == "173189")
        #expect(Setup.encodeSecret("") == "")
        #expect(Setup.encodeSecret("é") == nil)                                    // not ASCII
        #expect(Setup.encodeSecret("a\tb") == nil)                                 // not printable
        #expect(Setup.encodeSecret(String(repeating: "x", count: 65)) == nil)      // longer than the key
        let phrase = "correct horse ~ battery {staple} 0123456789 !@#$%^&*()_+-=[]|;':,./<>?ZZZZZ"
        let fits = String(phrase.prefix(64))
        #expect(Setup.encodeSecret(fits).flatMap(Setup.decodeSecret) == fits)
    }

    @Test func passphraseRule() {
        #expect(!Setup.isValidPassphrase("1234567"))
        #expect(Setup.isValidPassphrase("12345678"))
        #expect(Setup.isValidPassphrase(String(repeating: "a", count: 63)))
        #expect(!Setup.isValidPassphrase(String(repeating: "a", count: 64)))
        #expect(!Setup.isValidPassphrase("pässwort1"))
    }

    @Test func joinFailureResult() throws {
        // A done join reply as the iX500 answered a wrong passphrase: opcode 0x1006 echoed at 4, 00 10 00 00 at 8.
        let bytes: [UInt8] = [0, 0, 0, 0, 0x06, 0x10, 0, 0, 0x00, 0x10, 0, 0] + [UInt8](repeating: 0, count: 8)
        let reply = try #require(Setup.Reply(bytes))
        #expect(!reply.isBusy && reply.opcode == 0x1006 && reply.result == Setup.joinFailedResult)
        #expect(Setup.joinFailedResult == 4096)
        let joined = try #require(Setup.Reply([0, 0, 0, 0, 0x06, 0x10] + [UInt8](repeating: 0, count: 14)))
        #expect(joined.result == 0)
    }

    @Test func settingsSecrets() {
        let settings = Setup.Settings(text: "[conn]\nPwdMode=1\nPwdCode=157142\n[ap]\nSecKey=\n")
        #expect(settings.secret("PwdCode", in: "conn") == "12")
        #expect(settings.secret("SecKey", in: "ap") == nil)
        #expect(settings.secret("PwdMode", in: "conn") == nil)
        #expect(settings.secret("PwdCode", in: "ap") == nil)
    }

    @Test func joinPayloadAndRequest() throws {
        let payload = try #require(Setup.joinPayload(ssid: "Net-A", authentication: "WPA2", cipher: "AES",
                                                     encodedKey: "205190"))
        #expect(payload.count == 248)
        #expect(Array(payload[0..<6]) == Array("Net-A".utf8) + [0])
        #expect(Array(payload[36..<41]) == Array("WPA2".utf8) + [0])
        #expect(Array(payload[44..<48]) == Array("AES".utf8) + [0])
        #expect(Array(payload[52..<59]) == Array("205190".utf8) + [0])
        #expect(payload.enumerated().allSatisfy { index, byte in
            [0..<5, 36..<40, 44..<47, 52..<58].contains { $0.contains(index) } || byte == 0
        })
        // 16 + 248 = 264 = 0x0108, big-endian; opcode 06 10 00 00; 248 = 0xF8 at 16.
        let request = Setup.joinRequest(payload)
        #expect(request.count == 284)
        #expect(Array(request[0..<16]) == Array("SETUP NET CMD   ".utf8))
        #expect(Array(request[16..<36]) == [0x01, 0x08, 0, 0, 0x06, 0x10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xF8, 0, 0, 0])
        #expect(Array(request[36...]) == payload)
    }

    @Test func joinPayloadRejectsWhatDoesNotFit() {
        let longest = String(repeating: "s", count: 35)
        #expect(Setup.joinPayload(ssid: longest, authentication: "WPA2", cipher: "AES", encodedKey: "205") != nil)
        #expect(Setup.joinPayload(ssid: longest + "s", authentication: "WPA2", cipher: "AES", encodedKey: "205") == nil)
        #expect(Setup.joinPayload(ssid: "", authentication: "WPA2", cipher: "AES", encodedKey: "205") == nil)
        #expect(Setup.joinPayload(ssid: "Net-A", authentication: "WPA2-PSK", cipher: "AES", encodedKey: "205") == nil)
        #expect(Setup.joinPayload(ssid: "Net-A", authentication: "WPA2", cipher: "AES", encodedKey: "2051") == nil)
        #expect(Setup.joinPayload(ssid: "Net-A", authentication: "WPA2", cipher: "AES", encodedKey: "20a") == nil)
        #expect(Setup.joinPayload(ssid: "Net-A", authentication: "WPA2", cipher: "AES",
                                  encodedKey: String(repeating: "205", count: 64)) == nil)
    }

    @Test func rejoinPayloadComesFromWlan() {
        let text = "[wlan]\nEssid=Net-A\nApAuth=WPA2\nApCiphers=AES\nSecKey=205190\n[ap]\nEssid=Other\nSecKey=157142\n"
        #expect(Setup.Settings(text: text).rejoinPayload
            == Setup.joinPayload(ssid: "Net-A", authentication: "WPA2", cipher: "AES", encodedKey: "205190"))
        #expect(Setup.Settings(text: "[wlan]\nEssid=Net-A\nApAuth=WPA2\nApCiphers=AES\n").rejoinPayload == nil)
    }

    @Test func joinsNetworksInModesZeroAndTwo() {
        #expect(Setup.Settings(text: "[system]\nWifiMode=0\n").joinsNetworks)
        #expect(Setup.Settings(text: "[system]\nWifiMode=2\n").joinsNetworks)
        #expect(!Setup.Settings(text: "[system]\nWifiMode=1\n").joinsNetworks)
        #expect(!Setup.Settings(text: "[system]\nWifiMode=\n").joinsNetworks)
        #expect(!Setup.Settings(text: "[wlan]\nWifiMode=0\n").joinsNetworks)
    }

    @Test func savedSecurityIsAPairAJoinCarried() {
        func saved(_ auth: String, _ cipher: String) -> [String]? {
            Setup.Settings(text: "[wlan]\nApAuth=\(auth)\nApCiphers=\(cipher)\n").savedSecurity.map { [$0.0, $0.1] }
        }
        #expect(saved("WPA2", "AES") == ["WPA2", "AES"])
        #expect(saved("MIX", "AUTO") == ["MIX", "AUTO"])
        #expect(saved("MIX", "AES") == nil)
        #expect(saved("WPA", "TKIP") == nil)
        #expect(saved("", "") == nil)
    }

    // 0x1003 as ScanSnap Home for Windows sent it to an iX500 (USB capture, 2026-12-03), with documentation addresses.
    @Test func fixedAddressRequest() throws {
        let payload = try #require(Setup.addressPayload(.fixed(address: "192.0.2.10", netmask: "255.255.255.0",
                                                               gateway: "192.0.2.1")))
        #expect(payload.count == 140)
        #expect(Array(payload[0..<4]) == [0, 0, 0, 0])   // 0: a fixed address
        // "192.0.2.10" then six NULs.
        #expect(Array(payload[4..<20]) == [0x31, 0x39, 0x32, 0x2E, 0x30, 0x2E, 0x32, 0x2E, 0x31, 0x30, 0, 0, 0, 0, 0, 0])
        // "255.255.255.0" then three NULs.
        #expect(Array(payload[20..<36]) == [0x32, 0x35, 0x35, 0x2E, 0x32, 0x35, 0x35, 0x2E, 0x32, 0x35, 0x35, 0x2E,
                                            0x30, 0, 0, 0])
        // "192.0.2.1" then seven NULs.
        #expect(Array(payload[36..<52]) == [0x31, 0x39, 0x32, 0x2E, 0x30, 0x2E, 0x32, 0x2E, 0x31, 0, 0, 0, 0, 0, 0, 0])
        #expect(payload[52...].allSatisfy { $0 == 0 })
        // Header: big-endian 156 (16 + 140) = 00 9c, opcode 03 10 00 00, 140 = 8c at 16.
        let request = Setup.addressRequest(payload)
        #expect(request.count == 16 + 20 + 140)
        #expect(Array(request[16..<36]) == [0x00, 0x9C, 0, 0, 0x03, 0x10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x8C, 0, 0, 0])
    }

    @Test func dhcpRequestCarriesThePreviousAddresses() throws {
        let payload = try #require(Setup.addressPayload(.dhcp, previous: ("192.0.2.10", "255.255.255.0", "192.0.2.1")))
        #expect(Array(payload[0..<4]) == [1, 0, 0, 0])
        #expect(Array(payload[4..<14]) == [0x31, 0x39, 0x32, 0x2E, 0x30, 0x2E, 0x32, 0x2E, 0x31, 0x30])
        let empty = try #require(Setup.addressPayload(.dhcp))
        #expect(empty == [1, 0, 0, 0] + [UInt8](repeating: 0, count: 136))
    }

    @Test func fixedAddressesThatCannotWorkAreRefused() {
        func problem(_ address: String, _ netmask: String, _ gateway: String) -> String? {
            Setup.Addressing.fixed(address: address, netmask: netmask, gateway: gateway).problem
        }
        #expect(problem("192.0.2.10", "255.255.255.0", "192.0.2.1") == nil)
        #expect(problem("192.0.2.10", "255.255.255.128", "192.0.2.1") == nil)
        #expect(problem("192.0.2.256", "255.255.255.0", "192.0.2.1") != nil)
        #expect(problem("192.0.2.010", "255.255.255.0", "192.0.2.1") != nil)
        #expect(problem("192.0.2", "255.255.255.0", "192.0.2.1") != nil)
        #expect(problem("192.0.2.10", "255.0.255.0", "192.0.2.1") != nil)      // not contiguous
        #expect(problem("192.0.2.10", "255.255.255.255", "192.0.2.1") != nil)  // no hosts
        #expect(problem("192.0.2.0", "255.255.255.0", "192.0.2.1") != nil)     // the network
        #expect(problem("192.0.2.255", "255.255.255.0", "192.0.2.1") != nil)   // broadcast
        #expect(problem("192.0.2.10", "255.255.255.0", "198.51.100.1") != nil) // gateway elsewhere
        #expect(problem("192.0.2.10", "255.255.255.0", "192.0.2.10") != nil)   // gateway is the address
        #expect(Setup.Addressing.dhcp.problem == nil)
        #expect(Setup.addressPayload(.fixed(address: "192.0.2.0", netmask: "255.255.255.0", gateway: "192.0.2.1")) == nil)
    }

    @Test func ipv4Parsing() {
        #expect(Setup.ipv4("192.0.2.1") == 0xC000_0201)
        #expect(Setup.ipv4("0.0.0.0") == 0)
        #expect(Setup.ipv4("255.255.255.255") == 0xFFFF_FFFF)
        #expect(Setup.ipv4("1.2.3.") == nil)
        #expect(Setup.ipv4("1.2.3.4.5") == nil)
        #expect(Setup.ipv4("1.2.3.-4") == nil)
        #expect(Setup.ipv4("１.2.3.4") == nil)
    }

    @Test func stateAddressesAreTextAt424() throws {
        var state = [UInt8](repeating: 0, count: 560)
        state.replaceSubrange(424..<434, with: Array("192.0.2.10".utf8))
        state.replaceSubrange(440..<453, with: Array("255.255.255.0".utf8))
        state.replaceSubrange(456..<465, with: Array("192.0.2.1".utf8))
        let addresses = try #require(Setup.stateAddresses(state))
        #expect([addresses.address, addresses.netmask, addresses.gateway] == ["192.0.2.10", "255.255.255.0", "192.0.2.1"])
        #expect(Setup.stateAddresses([UInt8](repeating: 0, count: 471)) == nil)
    }

    @Test func stateMACAddressIsTextAt304() throws {
        var state = [UInt8](repeating: 0, count: 560)
        state.replaceSubrange(304..<321, with: Array("02:AA:bb:CC:dd:0E".utf8))
        #expect(Setup.stateMACAddress(state) == [0x02, 0xAA, 0xBB, 0xCC, 0xDD, 0x0E])
        // The field one byte off is not a MAC address.
        var shifted = [UInt8](repeating: 0, count: 560)
        shifted.replaceSubrange(305..<322, with: Array("02:aa:bb:cc:dd:0e".utf8))
        #expect(Setup.stateMACAddress(shifted) == nil)
        #expect(Setup.stateMACAddress([UInt8](repeating: 0, count: 560)) == nil)
        var zeros = [UInt8](repeating: 0, count: 560)
        zeros.replaceSubrange(304..<321, with: Array("00:00:00:00:00:00".utf8))
        #expect(Setup.stateMACAddress(zeros) == nil)
        #expect(Setup.stateMACAddress(Array(state[0..<320])) == nil)
    }
}

// The scanner's name: 0x1002 and 0x100A as ScanSnap Home for Windows sent them to an iX500 (USB captures, 2026-11-30
// and 2026-12-03). Synthetic name, password and port; expected bytes worked out by hand.
extension NetworkSetupTests {
    @Test func nameRequest() throws {
        let payload = try #require(Setup.namePayload(name: "Desk-2", encodedPassword: "157142"))
        #expect(payload.count == 136)
        // "Desk-2", then NULs up to 76.
        #expect(Array(payload[0..<6]) == [0x44, 0x65, 0x73, 0x6B, 0x2D, 0x32])
        #expect(payload[6..<76].allSatisfy { $0 == 0 })
        #expect(Array(payload[76..<80]) == [1, 0, 0, 0])
        // "157142", then NULs up to 132.
        #expect(Array(payload[80..<86]) == [0x31, 0x35, 0x37, 0x31, 0x34, 0x32])
        #expect(payload[86..<132].allSatisfy { $0 == 0 })
        #expect(Array(payload[132..<136]) == [1, 0, 0, 0])
        // Header: big-endian 152 (16 + 136) = 00 98, opcode 02 10 00 00, 136 = 88 at 16 (the capture's header bytes).
        let request = Setup.nameRequest(payload)
        #expect(request.count == 16 + 20 + 136)
        #expect(Array(request[0..<16]) == Array("SETUP NET CMD   ".utf8))
        #expect(Array(request[16..<36]) == [0x00, 0x98, 0, 0, 0x02, 0x10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x88, 0, 0, 0])
    }

    @Test func namePayloadRefusesWhatDoesNotFit() {
        #expect(Setup.namePayload(name: "", encodedPassword: "157142") == nil)
        #expect(Setup.namePayload(name: "Desk 2", encodedPassword: "157142") == nil)   // space
        #expect(Setup.namePayload(name: "Desk_2", encodedPassword: "157142") == nil)   // underscore
        #expect(Setup.namePayload(name: "Désk", encodedPassword: "157142") == nil)     // not ASCII
        #expect(Setup.namePayload(name: String(repeating: "a", count: 65), encodedPassword: "157142") == nil)
        #expect(Setup.namePayload(name: String(repeating: "a", count: 64), encodedPassword: "157142")?.count == 136)
        #expect(Setup.namePayload(name: "Desk", encodedPassword: "") == nil)
        #expect(Setup.namePayload(name: "Desk", encodedPassword: "15714") == nil)       // not whole groups
        #expect(Setup.namePayload(name: "Desk", encodedPassword: "15714x") == nil)
        // 17 characters (51 digits) leave a NUL before 132; 18 (54) do not fit.
        #expect(Setup.namePayload(name: "Desk", encodedPassword: String(repeating: "157", count: 17)) != nil)
        #expect(Setup.namePayload(name: "Desk", encodedPassword: String(repeating: "157", count: 18)) == nil)
    }

    @Test func scannerNameRule() {
        #expect(Setup.isValidScannerName("ix500"))
        #expect(Setup.isValidScannerName("iX500-AB12345678"))
        #expect(Setup.isValidScannerName("Front-desk-9"))
        #expect(!Setup.isValidScannerName("front desk"))
        #expect(!Setup.isValidScannerName("desk."))
        #expect(!Setup.isValidScannerName("desk\u{2011}2"))   // a non-breaking hyphen
    }

    @Test func portRequest() {
        // 53220 = 0xCFE4, little-endian e4 cf, then 514 zero bytes.
        let payload = Setup.portPayload(port: 53220)
        #expect(payload.count == 516)
        #expect(Array(payload[0..<2]) == [0xE4, 0xCF])
        #expect(payload[2...].allSatisfy { $0 == 0 })
        // Header: big-endian 532 (16 + 516) = 02 14, opcode 0a 10 00 00, 516 = 0x204 = 04 02 at 16.
        let request = Setup.portRequest(payload)
        #expect(request.count == 16 + 20 + 516)
        #expect(Array(request[16..<36]) == [0x02, 0x14, 0, 0, 0x0A, 0x10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x04, 0x02, 0, 0])
    }

    @Test func renamePayloadKeepsThePassword() throws {
        func file(mode: String = "PwdMode=1\n", display: String = "PwdDisp=1\n") -> String {
            "[system]\nScannerName=iX500-AB12345678\n[conn]\n" + mode + "PwdCode=157142\n" + display
                + "ReadyNotificationPort=53220\n[ap]\nEssid=iX500-AB12345678\n"
        }
        let settings = Setup.Settings(text: file())
        #expect(settings.scannerName == "iX500-AB12345678")
        #expect(settings.factoryName == "iX500-AB12345678")
        #expect(settings.readyNotificationPort == 53220)
        #expect(settings.renamePayload(to: "Desk") == Setup.namePayload(name: "Desk", encodedPassword: "157142"))
        #expect(settings.renamePayload(to: "Desk 2") == nil)
        // Only PwdMode 1 and PwdDisp 1 have been seen.
        #expect(Setup.Settings(text: file(display: "PwdDisp=0\n")).renamePayload(to: "Desk") == nil)
        #expect(Setup.Settings(text: file(mode: "")).renamePayload(to: "Desk") == nil)
        #expect(Setup.Settings(text: "[conn]\nReadyNotificationPort=70000\n[ap]\nEssid=\n").readyNotificationPort == nil)
        #expect(Setup.Settings(text: "[ap]\nEssid=\n").factoryName == nil)
    }
}

// Turning ScanSnap Cloud off: 0xF001 and 0xF003 as ScanSnap Home sent them in its Wi-Fi tool's Initialize (USB capture,
// iX500, 2026-11-30); expected bytes worked out by hand from the protocol notes.
extension NetworkSetupTests {
    @Test func maintenanceRequest() {
        // Big-endian 20 (16 + 4) = 00 14, opcode 01 f0 00 00, 4 at 16, then u32 1 or 0 little-endian.
        let header: [UInt8] = [0x00, 0x14, 0, 0, 0x01, 0xF0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x04, 0, 0, 0]
        #expect(Setup.maintenanceRequest(on: true) == Array("SETUP NET CMD   ".utf8) + header + [1, 0, 0, 0])
        #expect(Setup.maintenanceRequest(on: false) == Array("SETUP NET CMD   ".utf8) + header + [0, 0, 0, 0])
    }

    @Test func eraseCloudTokenRequest() {
        let request = Setup.eraseCloudTokenRequest
        // 16 + 20 + 4080 = 4116 = 0x1014, SEND DIAGNOSTIC's length in the capture.
        #expect(request.count == 4116)
        #expect(Array(request[0..<16]) == Array("SETUP NET CMD   ".utf8))
        // The path is 41 characters: big-endian 57 = 00 39 at 0 (not the buffer's 4096), opcode 03 f0 00 00, 41 = 29 at 16.
        #expect(Array(request[16..<36]) == [0x00, 0x39, 0, 0, 0x03, 0xF0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x29, 0, 0, 0])
        // "/usr/local/scanner/bin/cldcmu/erase_token", then zeros to the end of the 4080-byte buffer.
        let path = Array("/usr/local/scanner/bin/cldcmu/erase_token".utf8)
        #expect(path.count == 41)
        #expect(Array(request[36..<77]) == path)
        #expect(request[77...].allSatisfy { $0 == 0 })
    }

    @Test func runReplyGivesTheExitStatus() throws {
        // Done, opcode 03 f0 00 00 echoed, data length 4, data 00 00 00 00 (as answered), then zero padding.
        let done: [UInt8] = [0, 0, 0, 0, 0x03, 0xF0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0]
            + [UInt8](repeating: 0, count: 4076)
        let reply = try #require(Setup.Reply(done))
        #expect(reply.opcode == 0xF003 && !reply.isBusy && reply.exitStatus == 0)
        var failed = done
        failed[20] = 2
        #expect(Setup.Reply(failed)?.exitStatus == 2)
        let empty: [UInt8] = [0, 0, 0, 0, 0x01, 0xF0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        #expect(Setup.Reply(empty)?.exitStatus == nil)
    }
}
