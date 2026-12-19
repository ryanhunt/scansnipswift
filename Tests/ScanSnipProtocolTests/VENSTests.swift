import Foundation
import Testing
@testable import ScanSnipProtocol

// Byte-layout checks adapted from holgerkrupp/Scan (ScanTests/VENSProtocolTests.swift, MIT), with
// documentation addresses (192.0.2.x), locally administered MACs and a made-up serial number.

private let mac: [UInt8] = [0x02, 0x11, 0x22, 0x33, 0x44, 0x55]
private let hostIP: [UInt8] = [192, 0, 2, 10]
private let hostID: [UInt8] = [9, 8, 7, 6, 5, 4, 3, 2]

/// A discovery reply laid out as ScanSnack documents it.
private func announcement(name: String = "iX500-A0XX012345", hostID: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]) -> [UInt8] {
    var reply = [UInt8](repeating: 0, count: 132)
    reply.replaceSubrange(0..<4, with: Array("VENS".utf8))
    reply.replaceSubrange(8..<12, with: [0, 6, 0, 0x30])
    reply.replaceSubrange(16..<20, with: [192, 0, 2, 20])
    reply.replaceSubrange(28..<34, with: [0x02, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE])
    reply[39] = 4
    reply.replaceSubrange(40..<40 + name.utf8.count, with: Array(name.utf8))
    reply.replaceSubrange(104..<120, with: Array("ScanSnap iX500  ".utf8))
    reply.replaceSubrange(120..<124, with: hostIP)
    reply.replaceSubrange(124..<132, with: hostID)
    return reply
}

@Suite struct DiscoveryTests {
    @Test func probeLayout() {
        let probe = VENS.probe(hostIP: hostIP, hostMAC: mac, replyPort: 0xD7E0)
        #expect(probe.count == 32)
        #expect(Array(probe[0..<4]) == Array("VENS".utf8))
        #expect(Array(probe[4..<8]) == [0, 0, 0, 0])
        #expect(Array(probe[8..<12]) == hostIP)
        #expect(Array(probe[12..<18]) == mac)
        #expect(Array(probe[22..<26]) == [0xD7, 0xE0, 0x00, 0x10])
    }

    @Test func heartbeatProbe() {
        let probe = VENS.probe(hostIP: hostIP, hostMAC: mac, replyPort: 0, flag: VENS.heartbeatFlag, sequence: 1)
        #expect(Array(probe[4..<8]) == [0, 0, 0, 1])
        #expect(Array(probe[24..<26]) == [0x10, 0x00])
    }

    @Test func announcementParsing() throws {
        let info = try #require(VENS.Announcement(announcement()))
        #expect(info.interfaceVersion == 6)
        #expect(info.deviceType == 0x30)
        #expect(info.ipAddress == [192, 0, 2, 20])
        #expect(info.macAddress == [0x02, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE])
        #expect(info.state == 4)
        #expect(info.name == "iX500-A0XX012345")
        #expect(info.model == "ScanSnap iX500")
        #expect(info.serialNumber == "A0XX012345")
        #expect(info.factoryPassword == "2345")
        #expect(info.registeredHostIP == hostIP)
        #expect(info.registeredHostID == [1, 2, 3, 4, 5, 6, 7, 8])
        #expect(info.hasRegisteredHost)
        #expect(info.knownModel == .iX500)
    }

    @Test func macAddressText() {
        #expect(VENS.macAddress("02:aa:BB:0c:dd:ee") == [0x02, 0xAA, 0xBB, 0x0C, 0xDD, 0xEE])
        #expect(VENS.macAddress("02-AA-BB-0C-DD-EE") == [0x02, 0xAA, 0xBB, 0x0C, 0xDD, 0xEE])
        for bad in ["", "02:aa:bb:cc:dd", "02:aa:bb:cc:dd:ee:ff", "2:aa:bb:cc:dd:ee", "02:aa:bb:cc:dd:eg", "02aabbccddee",
                    "02::aa:bb:cc:dd"] {
            #expect(VENS.macAddress(bad) == nil, "\(bad)")
        }
        #expect(VENS.macAddressText([0x02, 0xAA, 0x0B, 0xCC, 0xDD, 0x00]) == "02:aa:0b:cc:dd:00")
    }

    @Test func announcementMatchesTheMACReadOverUSB() throws {
        let info = try #require(VENS.Announcement(announcement()))
        #expect(info.hasMACAddress([0x02, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE]))
        #expect(!info.hasMACAddress([0x02, 0xAA, 0xBB, 0xCC, 0xDD, 0xEF]))
        #expect(!info.hasMACAddress([0x02, 0xAA, 0xBB, 0xCC, 0xDD]))
        var unnamed = announcement()
        unnamed.replaceSubrange(28..<34, with: [UInt8](repeating: 0, count: 6))
        #expect(try !#require(VENS.Announcement(unnamed)).hasMACAddress([UInt8](repeating: 0, count: 6)))
    }

    @Test func announcementWithoutHostOrSerial() throws {
        let info = try #require(VENS.Announcement(announcement(name: "Office", hostID: [0, 0, 0, 0, 0, 0, 0, 0])))
        #expect(!info.hasRegisteredHost)
        // An idle iX100 announces an all-FF host ID (seen on hardware, 2026-11-27).
        let idle = try #require(VENS.Announcement(announcement(hostID: [UInt8](repeating: 0xFF, count: 8))))
        #expect(!idle.hasRegisteredHost)
        #expect(info.serialNumber == nil)
        #expect(info.factoryPassword == nil)
    }

    /// A renamed scanner gives no serial and no factory password, rather than a wrong one (an iX500 renamed
    /// `ix500-scansnip` gave `snip`, 2026-12-04).
    @Test func onlyAFactoryNameGivesTheSerial() throws {
        func serial(_ name: String) throws -> String? {
            try #require(VENS.Announcement(announcement(name: name))).serialNumber
        }
        #expect(try serial("iX500-A0XX012345") == "A0XX012345")
        #expect(try serial("ix500-scansnip") == nil)
        #expect(try serial("iX500-OFFICE") == nil)
        #expect(try serial("iX500-A0xx012345") == nil)
        #expect(try serial("iX100-A0XX012345") == nil)
        #expect(try serial("iX500-") == nil)
        #expect(try serial("iX500-A0X") == nil)
        #expect(try serial("Office-iX500-A0XX012345") == nil)
        #expect(VENS.Announcement(announcement(name: "ix500-scansnip")).map(\.factoryPassword) == .some(nil))
    }

    @Test func holderFromTheStateAndAddress() throws {
        // Bytes 36-39 and 120-123 as the scanners sent them on 2026-12-01 (addresses replaced).
        func holder(state: [UInt8], ip: [UInt8]) throws -> VENS.Announcement {
            var reply = announcement(hostID: [UInt8](repeating: 0, count: 8))
            reply.replaceSubrange(36..<40, with: state)
            reply.replaceSubrange(120..<124, with: ip)
            return try #require(VENS.Announcement(reply))
        }
        // An iX100 held by a mobile registration, and the same iX100 free (in Cloud mode).
        let held = try holder(state: [0x00, 0x80, 0x00, 0x03], ip: [192, 0, 2, 80])
        #expect(held.holdStatus == 3)
        #expect(held.holder == VENS.Announcement.Holder(ipAddress: [192, 0, 2, 80], kind: .mobile))
        // The iX100 while ScanSnap Home held its USB interface: no Wi-Fi holder, held over USB.
        let onUSB = try holder(state: [0x00, 0x80, 0x00, 0x02], ip: [0, 0, 0, 0])
        #expect(onUSB.holder == nil)
        #expect(onUSB.isHeldOverUSB)
        #expect(!held.isHeldOverUSB)
        let free = try holder(state: [0x00, 0x80, 0x00, 0x07], ip: [0, 0, 0, 0])
        #expect(free.holdStatus == 7)
        #expect(free.holder == nil)
        // An iX500 free, and during a Wi-Fi setup session over USB: no address, so no holder named.
        #expect(try holder(state: [0, 0, 0, 1], ip: [0, 0, 0, 0]).holder == nil)
        #expect(try holder(state: [0, 0, 0, 5], ip: [0, 0, 0, 0]).holder == nil)
        // ScanSnack's iX500 held by ScanSnap Home, and a status not yet understood.
        #expect(try holder(state: [0, 0, 0, 4], ip: [192, 0, 2, 81]).holder?.kind == .pairedHost)
        #expect(try holder(state: [0, 0, 0, 6], ip: [192, 0, 2, 81]).holder?.kind == .other(6))
    }

    @Test func rejectsShortOrForeignReplies() {
        #expect(VENS.Announcement(Array(announcement().prefix(100))) == nil)
        var foreign = announcement()
        foreign.replaceSubrange(0..<4, with: Array("V2ss".utf8))
        #expect(VENS.Announcement(foreign) == nil)
        #expect(VENS.Announcement(announcement())?.wiFiProtocol == .vens)
    }

    /// The iX1500's 144-byte `ssNR` reply, laid out as an iX1500 (firmware AB00) sent it on 2026-12-06 with its
    /// name, addresses and last 12 bytes made up: interface version 0x0100, device type 0x30, state `00400001`.
    @Test func iX1500Announcement() throws {
        var reply = [UInt8](repeating: 0, count: 144)
        reply.replaceSubrange(0..<4, with: Array("ssNR".utf8))
        reply.replaceSubrange(8..<12, with: [0x01, 0x00, 0x00, 0x30])
        reply.replaceSubrange(16..<20, with: [192, 0, 2, 40])
        reply.replaceSubrange(28..<34, with: [0x02, 0x15, 0x00, 0x00, 0x00, 0x01])
        reply.replaceSubrange(36..<40, with: [0x00, 0x40, 0x00, 0x01])
        reply.replaceSubrange(40..<57, with: Array("iX1500-A0XX012345".utf8))
        reply.replaceSubrange(104..<120, with: Array("ScanSnap iX1500 ".utf8))
        reply.replaceSubrange(132..<144, with: [UInt8](repeating: 0x5A, count: 12))
        let info = try #require(VENS.Announcement(reply))
        #expect(info.wiFiProtocol == .ssnr)
        #expect(info.interfaceVersion == 0x0100)
        #expect(info.deviceType == 0x30)
        #expect(info.ipAddress == [192, 0, 2, 40])
        #expect(info.macAddress == [0x02, 0x15, 0x00, 0x00, 0x00, 0x01])
        #expect(info.holdStatus == 1)
        #expect(info.holder == nil)
        #expect(info.model == "ScanSnap iX1500")
        #expect(info.knownModel == .iX1500)
        #expect(info.serialNumber == "A0XX012345")
        #expect(info.hasMACAddress([0x02, 0x15, 0x00, 0x00, 0x00, 0x01]))
    }

    @Test func discoveryProbesMatchHome() throws {
        let probes = VENS.discoveryProbes(hostIP: hostIP, replyPort: 0xD7E0)
        try #require(probes.count == 3)
        #expect(Array(probes[0][0..<4]) == Array("VENS".utf8))
        #expect(Array(probes[0][22..<26]) == [0xD7, 0xE0, 0x00, 0x10])
        #expect(Array(probes[1][0..<4]) == Array("ssNR".utf8))
        #expect(Array(probes[1][22..<26]) == [0xD7, 0xE0, 0x01, 0x00])
        #expect(Array(probes[2][0..<4]) == Array("V2ss".utf8))
        #expect(Array(probes[2][22..<26]) == [0xD7, 0xE0, 0x10, 0x00])
        #expect(probes.allSatisfy { $0.count == 32 && Array($0[12..<18]) == [0, 0, 0, 0, 0, 0] })
    }

    @Test func noticeParsing() throws {
        var notice = [UInt8](repeating: 0, count: 48)
        notice[3] = 0x30
        notice.replaceSubrange(4..<8, with: Array("VENS".utf8))
        notice[11] = 0x01
        notice[16] = 7
        #expect(try #require(VENS.Notice(notice)) == VENS.Notice(event: .scanButton, counter: 7))
        notice[11] = 0x10
        #expect(VENS.Notice(notice)?.event == .lidClosed)
        notice[11] = 0x21
        #expect(VENS.Notice(notice)?.event == .lidOpened)
        // Event 0x11 as the iX500 sent it when a USB session took it (2026-12-03): reason 00 at byte 17.
        notice[11] = 0x11
        #expect(VENS.Notice(notice)?.event == .taken(by: .usb))
        notice[17] = 0x01  // a mobile registration took it
        #expect(VENS.Notice(notice)?.event == .taken(by: .mobileRegistration))
        notice[17] = 0x03
        #expect(VENS.Notice(notice)?.event == .taken(by: .other(3)))
        notice[17] = 0
        notice[11] = 0x55
        #expect(VENS.Notice(notice)?.event == .other(0x55))
        #expect(VENS.Notice(Array(notice.prefix(40))) == nil)
        notice[4] = 0
        #expect(VENS.Notice(notice) == nil)
    }
}

@Suite struct RegistrationTests {
    @Test func hostIDFromMAC() {
        // 0x021122334455 << 16 = 0x0211223344550000, big-endian.
        #expect(VENS.hostID(mac: mac) == [0x02, 0x11, 0x22, 0x33, 0x44, 0x55, 0x00, 0x00])
    }

    @Test func passwordEncoding() throws {
        // "2345": p(112)+'2'(50)+11 = 173, F(70)+'3'(51)+11 = 132, u(117)+'4'(52)+11 = 180, s(115)+'5'(53)+11 = 179.
        #expect(String(decoding: try VENS.encodedPassword("2345"), as: UTF8.self) == "173132180179")
        #expect(try VENS.encodedPassword("").isEmpty)
        // Every key byte, worked out by hand: key[i] + '0'(48) + 11.
        let zeros = try VENS.encodedPassword(String(repeating: "0", count: 16))
        #expect(String(decoding: zeros, as: UTF8.self)
            == "171129176174126124137174137156171129164139161176")
        #expect(throws: VENSError.passwordTooLong) { try VENS.encodedPassword(String(repeating: "x", count: 17)) }
    }

    @Test func bodyOffsets() throws {
        let date = Date(timeIntervalSince1970: 1_794_000_000)  // 2026-11-06 21:20:00 UTC
        let zone = try #require(TimeZone(secondsFromGMT: 3600))
        let body = try VENS.registrationBody(
            interfaceVersion: 6, hostIP: hostIP, password: "2345", registrant: .pairedHost(hostID: hostID), date: date,
            timeZone: zone)
        #expect(body.count == 96)
        #expect(Array(body[0..<4]) == [0, 6, 0x1E, 0])
        #expect(Array(body[4..<8]) == [0, 0, 0, 0])  // reserve mode 0: a paired host
        #expect(Array(body[8..<12]) == [0, 0, 0, 1])
        #expect(Array(body[12..<16]) == hostIP)
        #expect(Array(body[16..<20]) == VENS.bigEndian(UInt32(55265)))
        #expect(Array(body[20..<32]) == Array("173132180179".utf8))
        #expect(Array(body[32..<68]) == [UInt8](repeating: 0, count: 36))
        #expect(Array(body[68..<75]) == [0x07, 0xEA, 11, 6, 22, 20, 0])  // local time, UTC+1
        #expect(Array(body[76..<84]) == hostID)
        #expect(Array(body[84..<88]) == VENS.bigEndian(Int32(-3600)))
    }

    @Test func mobileRegistration() throws {
        // As the ScanSnap iOS app registers with an iX100: reserve mode 1 and no host ID (UTC+11 here).
        let zone = try #require(TimeZone(secondsFromGMT: 39600))
        let body = try VENS.registrationBody(
            interfaceVersion: 6, hostIP: hostIP, password: "2345", registrant: .mobile, date: Date(), timeZone: zone,
            notificationPort: 55275)
        #expect(body.count == 96)
        #expect(Array(body[4..<8]) == [0, 0, 0, 1])
        #expect(Array(body[16..<20]) == [0, 0, 0xD7, 0xEB])  // the iOS app's notification port, 55275
        #expect(Array(body[8..<12]) == [0, 0, 0, 1])
        #expect(Array(body[76..<84]) == [UInt8](repeating: 0, count: 8))
        #expect(Array(body[84..<88]) == [0xFF, 0xFF, 0x65, 0x50])  // -39600, as the app sent it
    }

    @Test func oldInterfaceHasNoTimeZone() throws {
        let zone = try #require(TimeZone(secondsFromGMT: 36000))
        let body = try VENS.registrationBody(
            interfaceVersion: 3, hostIP: hostIP, password: "2345", registrant: .pairedHost(hostID: hostID),
            date: Date(), timeZone: zone)
        #expect(Array(body[84..<88]) == [0, 0, 0, 0])
    }

    @Test func statusReply() throws {
        func reply(_ status: Int32) -> [UInt8] {
            VENS.bigEndian(UInt32(20)) + Array("VENS".utf8) + VENS.bigEndian(status) + [UInt8](repeating: 0, count: 8)
        }
        #expect(try VENS.RegistrationStatus(reply: reply(0)) == .accepted)
        #expect(try VENS.RegistrationStatus(reply: reply(-3)) == .wrongPassword)
        #expect(try VENS.RegistrationStatus(reply: reply(-4)) == .busy)
        #expect(try VENS.RegistrationStatus(reply: reply(-7)) == .unknownHost)
        #expect(try VENS.RegistrationStatus(reply: reply(-6)) == .notPaired)
        #expect(try VENS.RegistrationStatus(reply: reply(-5)) == .other(-5))
        #expect(throws: VENSError.truncated(expected: 20, actual: 12)) {
            try VENS.RegistrationStatus(reply: Array(reply(0).prefix(12)))
        }
    }
}

@Suite struct FramingTests {
    @Test func clientFrameHeader() {
        let frame = VENS.clientFrame(command: 0x11, mac: mac, body: [0xAA])
        #expect(frame.count == 33)
        #expect(Array(frame[0..<4]) == [0, 0, 0, 33])
        #expect(Array(frame[4..<8]) == Array("VENS".utf8))
        #expect(Array(frame[8..<12]) == [0, 0, 0, 0x11])
        #expect(Array(frame[16..<22]) == mac)
        #expect(Array(frame[22..<32]) == [UInt8](repeating: 0, count: 10))
        #expect(frame[32] == 0xAA)
    }

    @Test func releaseFrame() {
        // Per open-scansnap: 32 bytes on 53219, command 0x12, MAC at 16.
        let frame = VENS.clientFrame(command: VENS.ControlCommand.release.rawValue, mac: mac)
        #expect(frame == [0, 0, 0, 0x20, 0x56, 0x45, 0x4E, 0x53, 0, 0, 0, 0x12, 0, 0, 0, 0]
            + [0x02, 0x11, 0x22, 0x33, 0x44, 0x55, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    }

    @Test func scsiFrameLayout() {
        let window = VENS.windowBlock(.init())
        let frame = VENS.scsiFrame(mac: mac, cdb: VENS.Command.setPreReadMode, output: window)
        #expect(frame.count == 32 + 16 + 16 + 32)
        #expect(Array(frame[8..<12]) == [0, 0, 0, 1])
        #expect(Array(frame[32..<48]) == [0, 0, 0, 10, 0, 0, 0, 0, 0, 0, 0, 32, 0, 0, 0, 0])
        #expect(Array(frame[48..<58]) == VENS.Command.setPreReadMode)
        #expect(Array(frame[58..<64]) == [0, 0, 0, 0, 0, 0])
        #expect(Array(frame[64...]) == window)
    }

    @Test func frameLength() throws {
        #expect(try VENS.frameLength(header: [0, 0, 0, 16] + Array("VENS".utf8)) == 16)
        #expect(throws: VENSError.badMagic) { try VENS.frameLength(header: [0, 0, 0, 16] + Array("ssNR".utf8)) }
        #expect(throws: VENSError.badLength(8)) { try VENS.frameLength(header: [0, 0, 0, 8] + Array("VENS".utf8)) }
        #expect(throws: VENSError.badLength(0x7F00_0000)) {
            try VENS.frameLength(header: [0x7F, 0, 0, 0] + Array("VENS".utf8))
        }
    }

    @Test func scsiReply() throws {
        var frame = VENS.bigEndian(UInt32(43)) + Array("VENS".utf8) + [UInt8](repeating: 0, count: 32) + [1, 2, 3]
        frame[15] = 2
        let reply = try VENS.SCSIReply(frame: frame)
        #expect(reply.isCheckCondition)
        #expect(reply.data == [1, 2, 3])
        #expect(throws: VENSError.truncated(expected: 40, actual: 20)) { try VENS.SCSIReply(frame: Array(frame.prefix(20))) }
    }

    @Test func imageChunk() throws {
        let chunk = try VENS.ImageChunk(data: [3, 1, 0xFF, 0xD8], imageIndex: 3, chunk: 1)
        #expect(Array(chunk.bytes) == [0xFF, 0xD8])
        #expect(throws: VENSError.unexpectedImageChunk(expectedIndex: 2, expectedChunk: 0, actualIndex: 3, actualChunk: 0)) {
            try VENS.ImageChunk(data: [3, 0, 0xFF], imageIndex: 2, chunk: 0)
        }
    }
}

@Suite struct ScanCommandTests {
    @Test func readCommandsForFrontAndBack() {
        #expect(VENS.readImageCommand(back: false, imageIndex: 2) == [0x28, 0, 0, 2, 0, 0, 0x30, 0, 0, 0, 2, 0])
        #expect(VENS.readImageCommand(back: true, imageIndex: 3) == [0x28, 0, 0, 2, 0, 0x80, 0x30, 0, 0, 0, 3, 0])
        #expect(VENS.imageInfoCommand(imageIndex: 3) == [0x28, 0, 0x80, 0, 0, 0x80, 0, 0, 0x20, 0, 3, 0])
        #expect(VENS.readImageCommand(back: false, imageIndex: 256)[10] == 0)
    }

    @Test func windowBlock() {
        let block = VENS.windowBlock(.init(resolution: 600, pageSize: .a4))
        #expect(block.count == 32)
        #expect(Array(block[0..<13]) == [0x02, 0x58, 0x02, 0x58, 0, 0, 0x26, 0xC1, 0, 0, 0x36, 0xD0, 0x05])
    }

    /// The colour / 300 dpi / automatic block, byte for byte as ScanSnack's table documents it.
    @Test func parameterBlockMatchesScanSnapHome() {
        let block = VENS.parameterBlock(.init(resolution: 300, pageSize: .automatic, detectsDoubleFeed: true))
        var expected = [UInt8](repeating: 0, count: 80)
        expected[1] = 3
        expected[2] = 1
        expected[3] = 1
        expected[4] = 0xD0
        expected[6] = 0xC1
        for index in [7, 8, 9, 11, 12] { expected[index] = 0x80 }
        expected[10] = 0x90
        expected[31] = 0x30
        expected.replaceSubrange(32..<41, with: [0x00, 0x10, 0x01, 0x2C, 0x01, 0x2C, 5, 0x81, 0])
        expected.replaceSubrange(42..<51, with: [0, 0, 0x28, 0xD0, 0, 0, 0x44, 0xDC, 4])
        #expect(block == expected)
    }

    @Test func longPage() {
        // 863 mm = 40772 / 1200 in; automatic detection stays on.
        let block = VENS.parameterBlock(.init(resolution: 150, pageSize: .longPage))
        #expect(Array(block[2...3]) == [1, 1])
        #expect(Array(block[42..<50]) == [0, 0, 0x28, 0xD0, 0, 0, 0x9F, 0x44])
        #expect(Array(VENS.windowBlock(.init(resolution: 150, pageSize: .longPage))[8..<12]) == [0, 0, 0x9F, 0x44])
    }

    @Test func scanButtonInTheHardwareStatus() {
        // Byte 4 as read straight after the Scan-button notice on an iX500: 01 for a press, 21 for a hold.
        func status(_ byte4: UInt8) -> [UInt8] { [0, 0, 0, 0x80, byte4, 1] + [UInt8](repeating: 0, count: 26) }
        #expect(VENS.scanButton(status(0x01)) == .pressed)
        #expect(VENS.scanButton(status(0x21)) == .held)
        #expect(VENS.scanButton(status(0x00)) == .notPressed)
        #expect(VENS.scanButton([0, 0, 0, 0x80]) == nil)
    }

    @Test func blankPageRemoval() {
        // Off by default, as ScanSnap Home sends it; on sets byte 8 to 0xE0, the iX100's value, and nothing else.
        #expect(!VENS.ScanParameters().removesBlankPages)
        let on = VENS.parameterBlock(.init(resolution: 150, removesBlankPages: true))
        #expect(Array(on[0..<16]) == [0, 3, 1, 1, 0xD0, 0, 0xC1, 0x80, 0xE0, 0x80, 0x80, 0x80, 0x80, 0, 0, 0])
        let off = VENS.parameterBlock(.init(resolution: 150))
        #expect(on.indices.filter { on[$0] != off[$0] } == [8])
        #expect(off[8] == 0x80)
    }

    @Test func parameterBlockVariants() {
        let fixed = VENS.parameterBlock(.init(resolution: 600, pageSize: .letter, detectsDoubleFeed: false))
        #expect(Array(fixed[2...4]) == [0, 0, 0])
        #expect(fixed[10] == 0x80)
        #expect(fixed[13] == 0x80)
        #expect(fixed[40] == 0x0A)
        #expect(Array(fixed[42..<50]) == [0, 0, 0x27, 0xD8, 0, 0, 0x33, 0x90])
        #expect(VENS.parameterBlock(.init(resolution: 150))[40] == 5)
        #expect(!VENS.ScanParameters(resolution: 400).isValid)
    }

    @Test func blankRemovalRefusedAt600() {
        #expect(VENS.ScanParameters(resolution: 600).isValid)
        #expect(VENS.ScanParameters(resolution: 300, removesBlankPages: true).isValid)
        let hangs = VENS.ScanParameters(resolution: 600, removesBlankPages: true)
        #expect(!hangs.isValid)
        #expect(hangs.invalidReason?.contains("600 dpi") == true)
    }

    @Test func hopperSensor() {
        #expect(VENS.hopperHasPaper([0, 0, 0, 0x00]) == true)
        #expect(VENS.hopperHasPaper([0, 0, 0, 0x80]) == false)
        #expect(VENS.hopperHasPaper([0, 0]) == nil)
    }
}
