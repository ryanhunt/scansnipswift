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
    /// The name of the one network the scanner sees (WPA2/AES, -39 dBm).
    private var seenName = "Net-A"
    func setSeenName(_ name: String) { seenName = name }
    /// How many network scans (`0x06`) come back empty before the network shows up, as one did on the iX500.
    private var scansMissing = 0
    func setScansMissing(_ count: Int) { scansMissing = count }
    /// The result each join answers with, in turn (0, joined, once they run out); a wrong passphrase answered
    /// `0x1000` (2026-11-30).
    private var joinResults: [UInt32] = []
    func setJoinResults(_ results: [UInt32]) { joinResults = results }
    /// Joins whose first reply read fails with a USB error, as a dropped transfer would (not seen on hardware).
    private var joinsLost = 0
    private var failNextReply = false
    func setJoinsLost(_ count: Int) { joinsLost = count }
    private var pending: [UInt8] = []
    private var busyLeft = 0
    /// The 16-character name of each SEND DIAGNOSTIC, and the opcode for setup commands.
    private(set) var sent: [String] = []

    func setBusyReplies(_ count: Int) { busyReplies = count }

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
                var result: UInt32 = 0
                if opcode == 0x1006 {
                    joins.append(Array(output[36...]))
                    if !joinResults.isEmpty { result = joinResults.removeFirst() }
                    if joinsLost > 0 {
                        joinsLost -= 1
                        failNextReply = true
                    }
                }
                pending = reply(opcode, result: result)
                busyLeft = busyReplies
                return SCSIResult(data: [], status: SimulatedUSBScanner.status(FujitsuUSB.StatusPacket.good))
            default: pending = []
            }
            sent.append(name)
        case 0x1C:
            if failNextReply {
                failNextReply = false
                throw ScannerError.network("USB read: timed out")
            }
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

    private func reply(_ opcode: UInt32, result: UInt32 = 0) -> [UInt8] {
        let missing = opcode == 0x06 && scansMissing > 0
        if missing { scansMissing -= 1 }
        let data: [UInt8] = switch opcode {
        case 0x0A: Array("02.02".utf8) + [UInt8](repeating: 0, count: 11)
        case 0x01: [UInt8(settings.utf8.count), 0, 0, 0]
        case 0x02: Array(settings.utf8)
        case 0x07: { var state = [UInt8](repeating: 0, count: 560); state[116] = 1; return state }()
        case 0x06 where missing: [UInt8](repeating: 0, count: 8)
        case 0x06: [1, 0, 0, 0, 1, 0, 0, 0] + Array(seenName.utf8) + [UInt8](repeating: 0, count: 36 - seenName.utf8.count)
            + Array("WPA2".utf8) + [0, 0, 0, 0] + Array("AES".utf8) + [0, 0, 0, 0, 0] + [0xD9, 0xFF, 0xFF, 0xFF, 3, 0, 0, 0]
        default: []
        }
        let echoed = echoWrongOpcode ? opcode + 1 : opcode
        let header: [UInt8] = [0, 0, 0, 0] + le(echoed) + le(result) + [0, 0, 0, 0] + le(UInt32(data.count))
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

    // "Net-A" is the network the simulator sees and has saved, with key "ab" ("205190").
    static let readsThenJoin = ["SETUP NET START ", "SETUP NET CMD   a", "SETUP NET CMD   1", "SETUP NET CMD   2",
                                "SETUP NET CMD   7", "SETUP NET CMD   6", "GET HOSTID LEN  ", "GET HOSTID DATA ",
                                "SETUP NET CMD   1006"]

    @Test func joinsANetworkWithAPassphrase() async throws {
        let device = SimulatedSetupScanner()
        let result = try await USBScanner(channel: device).joinNetwork(ssid: "Net-A", passphrase: "12345678")
        #expect(result.after.isJoined)
        // '1'...'8' with key letters a Q w e S r T y: 97+49+11 = 157, 81+50+11 = 142, 119+51+11 = 181,
        // 101+52+11 = 164, 83+53+11 = 147, 114+54+11 = 179, 84+55+11 = 150, 121+56+11 = 188.
        #expect(await device.joins == [FujitsuUSB.NetworkSetup.joinPayload(
            ssid: "Net-A", authentication: "WPA2", cipher: "AES", encodedKey: "157142181164147179150188")])
        #expect(await device.sent == Self.readsThenJoin + ["SETUP NET CMD   a", "SETUP NET CMD   1",
                                                           "SETUP NET CMD   2", "SETUP NET CMD   7",
                                                           "GET HOSTID LEN  ", "GET HOSTID DATA ", "SETUP NET END   "])
    }

    @Test func aWrongPassphraseRejoinsTheNetworkItHadBefore() async throws {
        let device = SimulatedSetupScanner()
        await device.setJoinResults([FujitsuUSB.NetworkSetup.joinFailedResult, 0])
        await #expect(throws: ScannerError.networkJoinFailed(result: 0x1000, restored: true)) {
            try await USBScanner(channel: device).joinNetwork(ssid: "Net-A", passphrase: "wrong-passphrase")
        }
        let joins = await device.joins
        #expect(joins.count == 2)
        #expect(joins.last == FujitsuUSB.NetworkSetup.joinPayload(ssid: "Net-A", authentication: "WPA2",
                                                                  cipher: "AES", encodedKey: "205190"))
        #expect(await device.sent == Self.readsThenJoin + ["SETUP NET CMD   1006", "SETUP NET END   "])
    }

    @Test func aJoinWithNoAnswerAlsoRejoinsTheNetworkItHadBefore() async throws {
        let device = SimulatedSetupScanner()
        await device.setJoinsLost(1)
        await #expect(throws: ScannerError.network("USB read: timed out")) {
            try await USBScanner(channel: device).joinNetwork(ssid: "Net-A", passphrase: "another-passphrase")
        }
        let joins = await device.joins
        #expect(joins.count == 2)
        #expect(joins.last == FujitsuUSB.NetworkSetup.joinPayload(ssid: "Net-A", authentication: "WPA2",
                                                                  cipher: "AES", encodedKey: "205190"))
        #expect(await device.sent == Self.readsThenJoin + ["SETUP NET CMD   1006", "SETUP NET END   "])
    }

    @Test func nothingElseRunsDuringASetupSession() async throws {
        let device = SimulatedSetupScanner()
        await device.setBusyReplies(2)
        let scanner = USBScanner(channel: device, configuration: quickConfiguration())
        let reading = Task { try await scanner.readNetworkSetup() }
        for _ in 0..<400 where !(await device.sent.contains("SETUP NET START ")) {
            try await Task.sleep(for: .milliseconds(5))
        }
        // The session waits on busy replies (half a second each): nothing else may be sent meanwhile.
        await #expect(throws: ScannerError.alreadyScanning) { try await scanner.readInfo() }
        await #expect(throws: ScannerError.alreadyScanning) { try await scanner.recover() }
        await #expect(throws: ScannerError.alreadyScanning) { try await scanner.readHostTable() }
        await #expect(throws: ScannerError.alreadyScanning) {
            for try await _ in await scanner.scan() {}
        }
        await scanner.waitUntilIdle()
        // waitUntilIdle returned once the session ended.
        #expect(await device.sent.last == "SETUP NET END   ")
        _ = try await reading.value
        #expect(await device.sent.filter { $0 == "SETUP NET START " }.count == 1)
    }

    @Test func aWrongPassphraseWithNothingToGoBackToSaysSo() async throws {
        let device = SimulatedSetupScanner()
        // Just after Initialize: no network saved.
        await device.setSettings("[system]\nWifiMode=0\n[wlan]\nEssid=\nApAuth=\nApCiphers=\nSecKey=\n")
        await device.setJoinResults([FujitsuUSB.NetworkSetup.joinFailedResult])
        await #expect(throws: ScannerError.networkJoinFailed(result: 0x1000, restored: false)) {
            try await USBScanner(channel: device).joinNetwork(ssid: "Net-A", passphrase: "wrong-passphrase")
        }
        #expect(await device.joins.count == 1)
        #expect(await device.sent.last == "SETUP NET END   ")
    }

    @Test func aFailedRestoreIsReported() async throws {
        let device = SimulatedSetupScanner()
        await device.setJoinResults([0x1000, 0x1000])
        await #expect(throws: ScannerError.networkJoinFailed(result: 0x1000, restored: false)) {
            try await USBScanner(channel: device).joinNetwork(ssid: "Net-A", passphrase: "wrong-passphrase")
        }
        #expect(await device.joins.count == 2)
    }

    @Test func joinsAHotspotNamedWithACurlyApostrophe() async throws {
        let device = SimulatedSetupScanner()
        await device.setSeenName("Sam's Phone")
        _ = try await USBScanner(channel: device).joinNetwork(ssid: "Sam\u{2019}s Phone",
                                                              passphrase: "12345678")
        // The join carries the name as the scanner listed it, straight apostrophe and all.
        #expect(await device.joins == [FujitsuUSB.NetworkSetup.joinPayload(
            ssid: "Sam's Phone", authentication: "WPA2", cipher: "AES",
            encodedKey: "157142181164147179150188")])
    }

    @Test func scansAgainForANetworkTheFirstScanMissed() async throws {
        let device = SimulatedSetupScanner()
        await device.setScansMissing(2)
        _ = try await USBScanner(channel: device).joinNetwork(ssid: "Net-A", passphrase: "12345678")
        #expect(await device.joins.count == 1)
        // Three scans (6), the third finding it, then the join.
        let sent = await device.sent
        #expect(sent.filter { $0 == "SETUP NET CMD   6" }.count == 3)
        #expect(Array(sent.drop { $0 != "GET HOSTID DATA " }.dropFirst().prefix(3))
                == ["SETUP NET CMD   6", "SETUP NET CMD   6", "SETUP NET CMD   1006"])
    }

    @Test func givesUpAfterThreeScans() async throws {
        let device = SimulatedSetupScanner()
        await device.setScansMissing(3)
        await #expect(throws: ScannerError.setupRefused("the scanner does not see that network (3 scans; the last saw 0 networks)")) {
            try await USBScanner(channel: device).joinNetwork(ssid: "Net-A", passphrase: "12345678")
        }
        #expect(await device.joins.isEmpty)
        #expect(await device.sent.filter { $0 == "SETUP NET CMD   6" }.count == 3)
        #expect(await device.sent.last == "SETUP NET END   ")
    }

    @Test func refusesToJoinBeforeWriting() async throws {
        let device = SimulatedSetupScanner()
        let scanner = USBScanner(channel: device)
        // Too short to be a WPA2 passphrase: refused before the session starts.
        await #expect(throws: ScannerError.self) { try await scanner.joinNetwork(ssid: "Net-A", passphrase: "1234567") }
        #expect(await device.sent.isEmpty)
        // A network the scanner does not see.
        await #expect(throws: ScannerError.self) { try await scanner.joinNetwork(ssid: "Net-B", passphrase: "12345678") }
        #expect(await device.joins.isEmpty)
        #expect(await device.sent.last == "SETUP NET END   ")
    }

    @Test func aFailedReapplyThrows() async throws {
        let device = SimulatedSetupScanner()
        await device.setJoinResults([0x1000])
        await #expect(throws: ScannerError.networkJoinFailed(result: 0x1000, restored: false)) {
            try await USBScanner(channel: device).reapplyNetwork()
        }
        #expect(await device.joins.count == 1)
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

    @Test func pairingLeavesOnlyTheNewDevice() async throws {
        let device = SimulatedSetupScanner()
        let change = try await USBScanner(channel: device).pair(hostID: Self.added)
        #expect(change.before.hostIDs == [Self.original])
        #expect(change.after.hostIDs == [Self.added])
        #expect(await device.sent == ["SETUP NET START ", "GET HOSTID LEN  ", "GET HOSTID DATA ", "CLR HOSTID ADATA",
                                      "REG HOSTID DATA ", "GET HOSTID LEN  ", "GET HOSTID DATA ", "SETUP NET END   "])
    }

    @Test func unpairingAllClearsWithoutRegistering() async throws {
        let device = SimulatedSetupScanner()
        let change = try await USBScanner(channel: device).unpairAll()
        #expect(change.after.hostIDs == [])
        #expect(await device.hosts.isEmpty)
        #expect(!(await device.sent).contains("REG HOSTID DATA "))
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

    /// The iX100's settings as read on 2026-11-30, with synthetic values: automatic mode, `MIX`/`AUTO` saved.
    static let iX100Settings = "[system]\nScannerName=Bag\nWifiMode=2\n[conn]\nPwdMode=1\nPwdCode=157142\n"
        + "[wlan]\nEssid=Net-A\nMode=Managed\nApAuth=MIX\nApCiphers=AUTO\nSecKey=205190\n"

    @Test func reappliesTheIX100sNetworkAsSaved() async throws {
        let device = SimulatedSetupScanner()
        await device.setSettings(Self.iX100Settings)
        _ = try await USBScanner(channel: device).reapplyNetwork()
        #expect(await device.joins == [FujitsuUSB.NetworkSetup.joinPayload(ssid: "Net-A", authentication: "MIX",
                                                                            cipher: "AUTO", encodedKey: "205190")])
    }

    @Test func joinsAnIX100InTheWordsItSaves() async throws {
        let device = SimulatedSetupScanner()
        await device.setSettings(Self.iX100Settings)
        _ = try await USBScanner(channel: device).joinNetwork(ssid: "Net-A", passphrase: "12345678")
        // The simulator sees Net-A as WPA2/AES; the join carries MIX/AUTO, as the iX100 saved them.
        #expect(await device.joins == [FujitsuUSB.NetworkSetup.joinPayload(
            ssid: "Net-A", authentication: "MIX", cipher: "AUTO", encodedKey: "157142181164147179150188")])
    }

    @Test func joinsWithTheNetworksWordsWhenNothingIsSaved() async throws {
        let device = SimulatedSetupScanner()
        // An iX100 just after Initialize: automatic mode, no network saved.
        await device.setSettings("[system]\nWifiMode=2\n[wlan]\nEssid=\nApAuth=\nApCiphers=\nSecKey=\n")
        _ = try await USBScanner(channel: device).joinNetwork(ssid: "Net-A", passphrase: "12345678")
        #expect(await device.joins == [FujitsuUSB.NetworkSetup.joinPayload(
            ssid: "Net-A", authentication: "WPA2", cipher: "AES", encodedKey: "157142181164147179150188")])
    }

    @Test func refusesToJoinInAccessPointMode() async throws {
        let device = SimulatedSetupScanner()
        await device.setSettings(Self.iX100Settings.replacingOccurrences(of: "WifiMode=2", with: "WifiMode=1"))
        await #expect(throws: ScannerError.self) {
            try await USBScanner(channel: device).joinNetwork(ssid: "Net-A", passphrase: "12345678")
        }
        #expect(await device.joins.isEmpty)
        #expect(await device.sent.last == "SETUP NET END   ")
    }
}
