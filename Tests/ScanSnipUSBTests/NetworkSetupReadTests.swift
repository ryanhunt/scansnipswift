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
    static let settings = "[system]\nScannerName=Desk\nWifiMode=0\n[conn]\nPwdMode=1\nPwdCode=157142\nPwdDisp=1\n"
        + "ReadyNotificationPort=53220\n[ap]\nEssid=iX500-AB12345678\n[wlan]\nEssid=Net-A\nApAuth=WPA2\nApCiphers=AES\nSecKey=205190\n"
    var baseSettings = SimulatedSetupScanner.settings
    /// The settings file: `baseSettings` with `[wlan]`'s address keys after it, as `0x1003` rewrites them.
    var settings: String {
        baseSettings + "DhcpMode=\(dhcp ? 1 : 0)\nIpAddress=\(fixed.0)\nIpNetmask=\(fixed.1)\nIpGateway=\(fixed.2)\n"
    }
    /// How the scanner gets its address, and the address it has (documentation addresses).
    var dhcp = true
    var fixed = ("", "", "")
    var leased = ("192.0.2.20", "255.255.255.0", "192.0.2.1")
    /// The payload of each address write (`0x1003`).
    private(set) var addressWrites: [[UInt8]] = []
    /// The power-off bytes `GET POWOFF TIME ` answers; `SET POWOFF TIME ` replaces them.
    var powerOff: [UInt8] = [0x10, 0x1E]
    func setPowerOffBytes(_ bytes: [UInt8]) { powerOff = bytes }
    /// What each `SET POWOFF TIME ` carried.
    private(set) var powerOffWrites: [[UInt8]] = []
    var busyReplies = 1
    var echoWrongOpcode = false
    /// The payload of each name write (`0x1002`), which renames the scanner in `baseSettings`.
    private(set) var nameWrites: [[UInt8]] = []
    /// The payload of each startup-notice port write (`0x100A`).
    private(set) var portWrites: [[UInt8]] = []
    /// The u32 each `0xF001` carried (1 before the run, 0 after), and the payload of each run (`0xF003`).
    private(set) var maintenanceValues: [UInt32] = []
    private(set) var runPayloads: [[UInt8]] = []
    /// The exit status `0xF003` answers with (`00 00 00 00` in Home's capture and on the iX100).
    var exitStatus: UInt32 = 0
    func setExitStatus(_ status: UInt32) { exitStatus = status }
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

    func setSettings(_ text: String) { baseSettings = text }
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
            case "GET POWOFF TIME ": pending = powerOff
            case "SET POWOFF TIME ":
                powerOff = Array(output[16...])
                powerOffWrites.append(powerOff)
                pending = []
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
                if opcode == 0x1003 {
                    let payload = Array(output[36...])
                    addressWrites.append(payload)
                    func text(_ range: Range<Int>) -> String { String(decoding: payload[range].prefix { $0 != 0 }, as: UTF8.self) }
                    dhcp = payload[0] == 1
                    fixed = dhcp ? ("0.0.0.0", "0.0.0.0", "0.0.0.0") : (text(4..<20), text(20..<36), text(36..<52))
                }
                if opcode == 0x1002 {
                    let payload = Array(output[36...])
                    nameWrites.append(payload)
                    let name = String(decoding: payload[0..<76].prefix { $0 != 0 }, as: UTF8.self)
                    baseSettings = baseSettings.split(separator: "\n", omittingEmptySubsequences: false)
                        .map { $0.hasPrefix("ScannerName=") ? "ScannerName=" + name : String($0) }
                        .joined(separator: "\n")
                }
                if opcode == 0x100A { portWrites.append(Array(output[36...])) }
                if opcode == 0xF001 { maintenanceValues.append(UInt32(output[36]) | UInt32(output[37]) << 8) }
                if opcode == 0xF003 { runPayloads.append(Array(output[36...])) }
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

    private(set) var closeCount = 0
    func close() async { closeCount += 1 }

    private func le(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(value >> (8 * $0) & 0xFF) } }

    private func reply(_ opcode: UInt32, result: UInt32 = 0) -> [UInt8] {
        let missing = opcode == 0x06 && scansMissing > 0
        if missing { scansMissing -= 1 }
        let data: [UInt8] = switch opcode {
        case 0x0A: Array("02.02".utf8) + [UInt8](repeating: 0, count: 11)
        case 0x01: le(UInt32(settings.utf8.count))
        case 0x02: Array(settings.utf8)
        case 0x07: {
            var state = [UInt8](repeating: 0, count: 560)
            state[116] = 1
            state.replaceSubrange(304..<321, with: Array("02:00:5e:10:00:01".utf8))
            let (address, netmask, gateway) = dhcp ? leased : fixed
            state.replaceSubrange(424..<424 + address.utf8.count, with: Array(address.utf8))
            state.replaceSubrange(440..<440 + netmask.utf8.count, with: Array(netmask.utf8))
            state.replaceSubrange(456..<456 + gateway.utf8.count, with: Array(gateway.utf8))
            return state
        }()
        case 0xF003: le(exitStatus)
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

    @Test func readsTheWiFiMACAddressAlone() async throws {
        let device = SimulatedSetupScanner()
        let mac = try await USBScanner(channel: device).readWiFiMACAddress()
        #expect(mac == [0x02, 0x00, 0x5E, 0x10, 0x00, 0x01])
        #expect(await device.sent == ["SETUP NET START ", "SETUP NET CMD   7", "SETUP NET END   "])
        #expect(try await USBScanner(channel: device).readNetworkSetup().macAddress == mac)
    }

    @Test func endsTheSessionWhenTheMACReadFails() async throws {
        let device = SimulatedSetupScanner()
        await device.setFaults(echoWrongOpcode: true)
        await #expect(throws: ScannerError.self) { try await USBScanner(channel: device).readWiFiMACAddress() }
        #expect(await device.sent == ["SETUP NET START ", "SETUP NET CMD   7", "SETUP NET END   "])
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
        #expect(try await eventually { await device.sent.contains("SETUP NET START ") })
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

    // MARK: Address (0x1003) and power-off, as ScanSnap Home for Windows sent them (USB capture, 2026-12-03)

    static let readsOnly = ["SETUP NET CMD   a", "SETUP NET CMD   1", "SETUP NET CMD   2", "SETUP NET CMD   7",
                            "GET HOSTID LEN  ", "GET HOSTID DATA "]

    @Test func setsAFixedAddressThenDHCPAgain() async throws {
        let device = SimulatedSetupScanner()
        let scanner = USBScanner(channel: device)
        let fixed = try await scanner.setAddressing(.fixed(address: "192.0.2.10", netmask: "255.255.255.0",
                                                           gateway: "192.0.2.1"))
        #expect(fixed.before.usesDHCP == true && fixed.after.usesDHCP == false)
        #expect(fixed.after.addresses?.address == "192.0.2.10")
        #expect(await device.sent == ["SETUP NET START "] + Self.readsOnly + ["SETUP NET CMD   1003"] + Self.readsOnly
                + ["SETUP NET END   "])
        let dhcp = try await scanner.setAddressing(.dhcp)
        #expect(dhcp.after.usesDHCP == true && dhcp.after.addresses?.address == "192.0.2.20")
        let writes = await device.addressWrites
        #expect(writes.count == 2)
        // The DHCP write carries the fixed address the file held, as Home's did.
        #expect(writes.last == FujitsuUSB.NetworkSetup.addressPayload(.dhcp, previous: ("192.0.2.10", "255.255.255.0",
                                                                                        "192.0.2.1")))
    }

    @Test func refusesAnAddressOutsideTheCurrentSubnet() async throws {
        let device = SimulatedSetupScanner()
        let elsewhere = FujitsuUSB.NetworkSetup.Addressing.fixed(address: "198.51.100.10", netmask: "255.255.255.0",
                                                                 gateway: "198.51.100.1")
        await #expect(throws: ScannerError.self) { try await USBScanner(channel: device).setAddressing(elsewhere) }
        #expect(await device.addressWrites.isEmpty)
        #expect(await device.sent.last == "SETUP NET END   ")
        _ = try await USBScanner(channel: device).setAddressing(elsewhere, allowingOtherSubnet: true)
        #expect(await device.addressWrites.count == 1)
    }

    @Test func refusesAnImpossibleAddressBeforeOpeningASession() async throws {
        let device = SimulatedSetupScanner()
        await #expect(throws: ScannerError.self) {
            try await USBScanner(channel: device).setAddressing(.fixed(address: "192.0.2.255", netmask: "255.255.255.0",
                                                                       gateway: "192.0.2.1"))
        }
        #expect(await device.sent.isEmpty)
    }

    @Test func setsPowerOffWithHomesBytes() async throws {
        let device = SimulatedSetupScanner()
        var configuration = USBScanner.Configuration(resolution: 300)
        configuration.model = .iX500
        let scanner = USBScanner(channel: device, configuration: configuration)
        #expect(try await scanner.readPowerOff().choice == .fourHours)
        let change = try await scanner.setPowerOff(.never)
        #expect(change.before.choice == .fourHours && change.after.choice == .never)
        _ = try await scanner.setPowerOff(.fourHours)
        #expect(await device.powerOffWrites == [[0x80, 0x1E], [0x10, 0x1E]])
    }

    @Test func refusesToSetPowerOffOnAnIX100() async throws {
        let device = SimulatedSetupScanner()
        var configuration = USBScanner.Configuration(resolution: 300)
        configuration.model = .iX100
        let scanner = USBScanner(channel: device, configuration: configuration)
        await #expect(throws: ScannerError.self) { try await scanner.setPowerOff(.oneHour) }
        #expect(await device.powerOffWrites.isEmpty)
    }

    @Test func writesByteOneAsHomeDoesWhateverItReads() async throws {
        let device = SimulatedSetupScanner()
        await device.setPowerOffBytes([0x10, 0x00])   // as this Mac read the iX500, 2026-12-03
        var configuration = USBScanner.Configuration(resolution: 300)
        configuration.model = .iX500
        let scanner = USBScanner(channel: device, configuration: configuration)
        let change = try await scanner.setPowerOff(.oneHour)
        #expect(change.before.bytes == [0x10, 0x00])
        #expect(await device.powerOffWrites == [[0x04, 0x1E]])
    }
}

// Renaming, as ScanSnap Home's Wi-Fi tool does (0x1002 then 0x100A, USB capture of Home for Windows, 2026-12-03).
extension NetworkSetupReadTests {
    @Test func renamesKeepingThePasswordAndPort() async throws {
        let device = SimulatedSetupScanner()
        let change = try await USBScanner(channel: device).rename(to: "Front-desk")
        #expect(change.before.settings.scannerName == "Desk")
        #expect(change.after.settings.scannerName == "Front-desk")
        #expect(change.after.password == change.before.password)
        #expect(await device.sent == ["SETUP NET START "] + Self.readsOnly
                + ["SETUP NET CMD   1002", "SETUP NET CMD   100a"] + Self.readsOnly + ["SETUP NET END   "])
        #expect(await device.nameWrites == [FujitsuUSB.NetworkSetup.namePayload(name: "Front-desk",
                                                                               encodedPassword: "157142")])
        #expect(await device.portWrites == [FujitsuUSB.NetworkSetup.portPayload(port: 53220)])
    }

    @Test func restoresTheFactoryName() async throws {
        let device = SimulatedSetupScanner()
        let scanner = USBScanner(channel: device)
        _ = try await scanner.rename(to: "Front-desk")
        let change = try await scanner.restoreFactoryName()
        #expect(change.after.settings.scannerName == "iX500-AB12345678")
    }

    @Test func refusesABadNameBeforeOpeningASession() async throws {
        let device = SimulatedSetupScanner()
        await #expect(throws: ScannerError.self) { try await USBScanner(channel: device).rename(to: "front desk") }
        #expect(await device.sent.isEmpty)
    }

    @Test func refusesToRenameWithPasswordFieldsNotSeen() async throws {
        let device = SimulatedSetupScanner()
        await device.setSettings("[system]\nScannerName=Desk\nWifiMode=0\n[conn]\nPwdMode=1\nPwdCode=157142\nPwdDisp=0\n"
                                 + "ReadyNotificationPort=53220\n[wlan]\n")
        await #expect(throws: ScannerError.self) { try await USBScanner(channel: device).rename(to: "Front-desk") }
        #expect(await device.nameWrites.isEmpty)
        #expect(await device.sent.last == "SETUP NET END   ")
    }

    @Test func refusesToRenameWithoutAPort() async throws {
        let device = SimulatedSetupScanner()
        await device.setSettings("[system]\nScannerName=Desk\nWifiMode=0\n[conn]\nPwdMode=1\nPwdCode=157142\nPwdDisp=1\n"
                                 + "[wlan]\n")
        await #expect(throws: ScannerError.self) { try await USBScanner(channel: device).rename(to: "Front-desk") }
        #expect(await device.nameWrites.isEmpty)
    }

    @Test func refusesToRestoreWithoutAFactoryName() async throws {
        let device = SimulatedSetupScanner()
        await device.setSettings("[system]\nScannerName=Desk\nWifiMode=0\n[conn]\nPwdMode=1\nPwdCode=157142\nPwdDisp=1\n"
                                 + "ReadyNotificationPort=53220\n[wlan]\n")
        await #expect(throws: ScannerError.self) { try await USBScanner(channel: device).restoreFactoryName() }
        #expect(await device.nameWrites.isEmpty)
    }
}

// Turning the iX100's ScanSnap Cloud mode off: Home's Initialize runs erase_token between 0xF001 1 and 0 (USB capture,
// iX500, 2026-11-30); on the iX100 it turned Cloud mode off (2026-12-12).
extension NetworkSetupReadTests {
    static func iX100Scanner(_ device: SimulatedSetupScanner) -> USBScanner {
        var configuration = USBScanner.Configuration()
        configuration.model = .iX100
        return USBScanner(channel: device, configuration: configuration)
    }

    @Test func turnsCloudModeOffWithEraseTokenOnly() async throws {
        let device = SimulatedSetupScanner()
        try await Self.iX100Scanner(device).turnOffCloudMode()
        #expect(await device.sent == ["SETUP NET START ", "SETUP NET CMD   f001", "SETUP NET CMD   f003",
                                      "SETUP NET CMD   f001", "SETUP NET END   "])
        #expect(await device.maintenanceValues == [1, 0])
        let runs = await device.runPayloads
        #expect(runs.count == 1)
        let path = Array("/usr/local/scanner/bin/cldcmu/erase_token".utf8)
        #expect(runs.first.map { Array($0.prefix(path.count)) } == path)
        #expect(runs.first?.count == 4080)
        #expect(runs.first?.dropFirst(path.count).allSatisfy { $0 == 0 } == true)
    }

    @Test func aFailedRunStillLeavesMaintenanceAndEndsTheSession() async throws {
        let device = SimulatedSetupScanner()
        await device.setExitStatus(1)
        await #expect(throws: ScannerError.self) { try await Self.iX100Scanner(device).turnOffCloudMode() }
        #expect(await device.maintenanceValues == [1, 0])
        #expect(await device.sent.last == "SETUP NET END   ")
    }

    @Test func turningCloudModeOffIsRefusedOnOtherModels() async throws {
        for model in [ScanSnapModel.iX500, .iX1500] {
            let device = SimulatedSetupScanner()
            var configuration = USBScanner.Configuration()
            configuration.model = model
            await #expect(throws: ScannerError.self) {
                try await USBScanner(channel: device, configuration: configuration).turnOffCloudMode()
            }
            #expect(await device.sent.isEmpty)
            #expect(await device.runPayloads.isEmpty)
        }
    }
}

// The iX1500 over USB (firmware AB00, 2026-12-06): its setup reads and power-off read answered as the iX500's; no write
// was tried, so every write is refused before `SETUP NET START`.
extension NetworkSetupReadTests {
    @Test func anIX1500ReadsItsSetupButRefusesEveryWrite() async throws {
        let device = SimulatedSetupScanner()
        var configuration = USBScanner.Configuration(resolution: 300)
        configuration.model = .iX1500
        let scanner = USBScanner(channel: device, configuration: configuration)
        #expect(try await scanner.readNetworkSetup().hostCount == 1)
        #expect(try await scanner.readPowerOff().choice == .fourHours)
        #expect(try await scanner.readHostTable().count == 1)
        let reads = await device.sent
        func refused(_ what: String) -> ScannerError { .unsupportedModel("iX1500: \(what) is not yet checked over USB") }
        await #expect(throws: refused("re-applying its network")) { try await scanner.reapplyNetwork() }
        await #expect(throws: refused("joining a network")) {
            try await scanner.joinNetwork(ssid: "Net-A", passphrase: "12345678")
        }
        await #expect(throws: refused("setting its address")) { try await scanner.setAddressing(.dhcp) }
        await #expect(throws: refused("renaming it")) { try await scanner.rename(to: "Desk2") }
        await #expect(throws: refused("renaming it")) { try await scanner.restoreFactoryName() }
        await #expect(throws: refused("writing the host table")) {
            try await scanner.pair(hostID: [2, 0, 0, 0, 0, 2, 0, 0])
        }
        await #expect(throws: refused("writing the host table")) { try await scanner.unpairAll() }
        await #expect(throws: ScannerError.unsupportedModel("not an iX500")) { try await scanner.setPowerOff(.oneHour) }
        #expect(await device.sent == reads)
        #expect(await device.joins.isEmpty)
        #expect(await device.addressWrites.isEmpty)
        #expect(await device.nameWrites.isEmpty)
        #expect(await device.powerOffWrites.isEmpty)
        #expect(await device.hosts == [[2, 0, 0, 0, 0, 1, 0, 0]])
    }
}

#if os(macOS) || os(iOS)
struct DriverKitAttachmentTests {
    typealias Attachment = DriverKitChannel.Attachment

    @Test func selectionAndIdentity() async throws {
        let first = Attachment(driverBundleID: "example.Driver", id: 1, vendorID: 0x04C5, productID: 0x132B)
        let second = Attachment(driverBundleID: "example.Driver", id: 2, vendorID: 0x04C5, productID: 0x132B)
        #expect(second.model == .iX500)
        #expect(Set([first, second]).count == 2)
        let device = SimulatedSetupScanner()
        let address = try await second.readWiFiMACAddress { selected in
            #expect(selected == second)
            return device
        }
        #expect(address == [2, 0, 0x5E, 0x10, 0, 1])
        #expect(await device.closeCount == 1)
        await device.setFaults(echoWrongOpcode: true)
        await #expect(throws: ScannerError.self) {
            try await second.readWiFiMACAddress { _ in device }
        }
        #expect(await device.closeCount == 2)
    }

    @Test func cancellationDuringClaimReleasesBeforeRecovery() async throws {
        let device = SimulatedSetupScanner()
        let selection = Attachment(driverBundleID: "example.Driver", id: 12, vendorID: 0x04C5, productID: 0x132B)
        let task = Task {
            try await selection.readWiFiMACAddress { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return device
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await device.closeCount == 1)
        #expect(await device.sent.isEmpty)
        _ = try await selection.readWiFiMACAddress { _ in device }
        #expect(await device.closeCount == 2)
    }

    @Test func invalidScopeCannotBecomeAWildcardOrPrefix() {
        for name in ["", "example.Driver\0.other"] {
            #expect(throws: ScannerError.self) { try DriverKitChannel.attachedScanners(driverBundleID: name) }
            #expect(throws: ScannerError.self) { try DriverKitChannel.open(driverBundleID: name) }
        }
    }
}
#endif
