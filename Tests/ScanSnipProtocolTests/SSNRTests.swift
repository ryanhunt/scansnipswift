import Foundation
import Testing
@testable import ScanSnipProtocol

// Expected bytes come from ScanSnack's iX1500 notes and from ScanSnap Home's frames in our captures (2026-12-06),
// with documentation addresses (192.0.2.x, 198.51.100.x), locally administered MACs and made-up IDs.

private let mac: [UInt8] = [0x02, 0x11, 0x22, 0x33, 0x44, 0x55]
private let hostIP: [UInt8] = [192, 0, 2, 10]

private func bytes(_ hex: String) -> [UInt8] {
    let digits = Array(hex.filter { !$0.isWhitespace })
    return stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16)! }
}

/// A frame from the scanner: the 16-byte header, then `body`.
private func serverFrame(status: UInt32 = 0, body: [UInt8] = []) -> [UInt8] {
    VENS.bigEndian(UInt32(16 + body.count)) + Array("ssNR".utf8) + [0, 0, 0, 0] + VENS.bigEndian(status) + body
}

@Suite struct SSNRFramingTests {
    @Test func controlFrame() {
        #expect(SSNR.clientFrame(command: 0x13, mac: mac) == bytes("""
            00000020 73734e52 00000013 00000000 021122334455 0000 00000000 00000000
            """))
    }

    @Test func cancelCarriesOneInTheExtraField() {
        let frame = SSNR.clientFrame(command: SSNR.ControlCommand.cancel.rawValue, mac: mac, extra: [0, 0, 0, 1])
        #expect(Array(frame[24..<28]) == [0, 0, 0, 1])
    }

    @Test func scsiFrameCarriesTheHostAddress() {
        let frame = SSNR.scsiFrame(mac: mac, hostIP: hostIP, cdb: SSNR.hardwareStatus, inputLength: 0x30)
        #expect(frame == bytes("""
            00000040 73734e52 00000001 00000000 021122334455 0000 c000020a 00000000
            0000000a 00000030 00000000 00000000
            c2000000000000003000 000000000000
            """))
    }

    @Test func scsiFrameWithData() {
        let frame = SSNR.scsiFrame(mac: mac, hostIP: hostIP, cdb: VENS.Command.startJob, output: [0, 0, 0, 0, 0, 0, 0, 0],
                                   inputLength: 8)
        #expect(frame.count == 72)
        #expect(Array(frame[32..<48]) == bytes("00000006 00000008 00000008 00000000"))
        #expect(Array(frame[48..<54]) == [0xD5, 0, 0, 0, 8, 8])
    }

    @Test func frameLength() throws {
        #expect(try SSNR.frameLength(header: serverFrame()) == 16)
        #expect(throws: VENSError.badMagic) { try SSNR.frameLength(header: VENS.bigEndian(UInt32(16)) + Array("VENS".utf8)) }
        #expect(throws: VENSError.badLength(8)) { try SSNR.frameLength(header: VENS.bigEndian(UInt32(8)) + Array("ssNR".utf8)) }
    }

    @Test func scsiReply() throws {
        let frame = serverFrame(status: 2, body: [UInt8](repeating: 0, count: 24) + [0xAA, 0xBB])
        let reply = try SSNR.scsiReply(frame: frame)
        #expect(reply.isCheckCondition)
        #expect(reply.data == [0xAA, 0xBB])
    }

    @Test func startJobSetsByteThree() {
        // The iOS app's D5 (iX1500 capture, 2026-12-06): the iX500's with byte 3 = 1.
        #expect(SSNR.startJob == [0xD5, 0x00, 0x00, 0x01, 0x08, 0x08])
        #expect(VENS.Command.startJob == [0xD5, 0x00, 0x00, 0x00, 0x08, 0x08])
    }

    @Test func panelState() {
        func state(_ byte: UInt8) -> SSNR.PanelState {
            var status = [UInt8](repeating: 0, count: 0x30)
            status[16] = byte
            return SSNR.PanelState(status: status)
        }
        #expect(state(0x80) == .idle)
        #expect(state(0xE0) == .connected)
        #expect(state(0xE1) == .pairing)
        #expect(state(0xC0) == .scanButtonClient)
        #expect(state(0xD0) == .other(0xD0))
    }

    @Test func hostIDIsTheMACShifted() {
        #expect(SSNR.hostID(mac: mac) == mac + [0, 0])
    }
}

@Suite struct SSNRRegistrationTests {
    /// ScanSnap Home's pairing registration had these bytes set (all others zero): 0 `01`, 2 `1e`, 7 `05`, the IP at
    /// 12, port 55265 at 18, the time at 68, the host ID at 76, and `ffff6550` (UTC+11) at 84.
    @Test func pairingBody() {
        let hostID: [UInt8] = [0x02, 0x11, 0x22, 0x33, 0x44, 0x55, 0, 0]
        let time = SSNR.Timestamp(year: 2026, month: 12, day: 6, hour: 1, minute: 12, second: 30, utcOffset: 39600)
        let body = SSNR.registrationBody(.pair, hostIP: hostIP, hostPort: 55265, hostID: hostID, time: time)
        var expected = [UInt8](repeating: 0, count: 352)
        expected[0] = 0x01
        expected[2] = 0x1E
        expected[7] = 0x05
        expected.replaceSubrange(12..<16, with: hostIP)
        expected.replaceSubrange(18..<20, with: [0xD7, 0xE1])
        expected.replaceSubrange(68..<76, with: [0x07, 0xEA, 12, 6, 1, 12, 30, 0])
        expected.replaceSubrange(76..<84, with: hostID)
        expected.replaceSubrange(84..<88, with: [0xFF, 0xFF, 0x65, 0x50])
        #expect(body == expected)
    }

    /// The ScanSnap iOS app's registration (captured 2026-12-06): mode 1, no host ID, its name at 96, at UTC+11.
    @Test func scanButtonBody() {
        let time = SSNR.Timestamp(year: 2026, month: 12, day: 6, hour: 9, minute: 24, second: 18, utcOffset: 39600)
        let body = SSNR.registrationBody(.scanButton, hostIP: hostIP, hostPort: 55275,
                                         hostID: [UInt8](repeating: 0, count: 8), time: time, name: "iPhone")
        var expected = [UInt8](repeating: 0, count: 352)
        expected[0] = 0x01
        expected[2] = 0x1E
        expected[7] = 0x01
        expected.replaceSubrange(12..<16, with: hostIP)
        expected.replaceSubrange(18..<20, with: [0xD7, 0xEB])
        expected.replaceSubrange(68..<76, with: [0x07, 0xEA, 12, 6, 9, 24, 18, 0])
        expected.replaceSubrange(84..<88, with: [0xFF, 0xFF, 0x65, 0x50])
        expected.replaceSubrange(96..<102, with: [0x69, 0x50, 0x68, 0x6F, 0x6E, 0x65])
        #expect(body == expected)
    }

    @Test func registrationNameIsASCIIAndCut() {
        let time = SSNR.Timestamp(year: 2026, month: 1, day: 1, hour: 0, minute: 0, second: 0, utcOffset: 0)
        let accented = SSNR.registrationBody(.scanButton, hostIP: hostIP, hostPort: 1, hostID: [UInt8](repeating: 0, count: 8),
                                             time: time, name: "Zoë's\u{7F}")
        #expect(Array(accented[96..<103]) == [0x5A, 0x6F, 0x3F, 0x27, 0x73, 0x3F, 0])
        let long = SSNR.registrationBody(.scanButton, hostIP: hostIP, hostPort: 1, hostID: [UInt8](repeating: 0, count: 8),
                                         time: time, name: String(repeating: "x", count: 200))
        #expect(long[96 + 62] == 0x78)
        #expect(long[96 + 63] == 0)
        #expect(long.count == 352)
    }

    @Test func connectBodyDiffersOnlyInMode() {
        let time = SSNR.Timestamp(year: 2026, month: 1, day: 1, hour: 0, minute: 0, second: 0, utcOffset: 0)
        let pair = SSNR.registrationBody(.pair, hostIP: hostIP, hostPort: 1, hostID: [UInt8](repeating: 1, count: 8), time: time)
        let connect = SSNR.registrationBody(.connect, hostIP: hostIP, hostPort: 1, hostID: [UInt8](repeating: 1, count: 8),
                                            time: time)
        #expect(connect[7] == 0)
        #expect(Array(connect[0..<7]) == Array(pair[0..<7]))
        #expect(Array(connect[8...]) == Array(pair[8...]))
        #expect(Array(connect[84..<88]) == [0, 0, 0, 0])
    }

    @Test func registrationResults() {
        #expect(SSNR.RegistrationResult(frame: serverFrame(status: 0x0100_0000, body: [0, 0, 0, 0])) == .accepted)
        #expect(SSNR.RegistrationResult(frame: serverFrame(status: 0)) == .accepted)
        #expect(SSNR.RegistrationResult(frame: serverFrame(status: 0xFFFF_FFF9)) == .notChosenOnPanel)
        #expect(SSNR.RegistrationResult(frame: serverFrame(status: 0xFFFF_FFFC)) == .pairing)
        #expect(SSNR.RegistrationResult(frame: serverFrame(status: 0xFFFF_FFFE)) == .refused(0xFFFF_FFFE))
    }
}

@Suite struct SSNRJSONTests {
    /// ScanSnap Home's `0x0100` body: 20 bytes, no JSON.
    @Test func readProfilesBody() {
        #expect(SSNR.jsonBody(.readProfiles) == bytes("00000010 0100 00000000000000000000 00000000"))
    }

    /// ScanSnap Home's announce: a 13-character address and a 32-character user ID made 160 bytes of JSON, and the
    /// body started `000000b0 0210 ... a0000000`.
    @Test func announceMatchesHomesLayout() {
        let json = SSNR.announceJSON(hostAddress: "198.51.100.12", userID: String(repeating: "A", count: 32), hostPort: 55265)
        #expect(json.count == 160)
        #expect(String(decoding: json, as: UTF8.self) == """
            {\n  "host_address" : "198.51.100.12",\n  "function_level" : 2,\n  "current_user_id" : \
            "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",\n  "host_port" : 55265,\n  "version" : 1\n}
            """)
        let body = SSNR.jsonBody(.announce, json: json)
        #expect(Array(body[0..<20]) == bytes("000000b0 0210 00000000000000000000 a0000000"))
        #expect(Array(body[20...]) == json)
    }

    @Test func acknowledgement() throws {
        let frame = serverFrame(body: bytes("00000010 0210 0000 00000000 00000000 00000000"))
        let reply = try SSNR.JSONReply(frame: frame)
        #expect(reply.call == 0x0210)
        #expect(reply.json == nil)
        #expect(reply.status == 0)
    }

    @Test func refusedAcknowledgement() throws {
        let frame = serverFrame(body: bytes("00000010 0110 0000 ffffffff 00000000 00000000"))
        #expect(try SSNR.JSONReply(frame: frame).status == 0xFFFF_FFFF)
    }

    @Test func panelProfileReply() throws {
        let json = Array("""
            {"profiles" : [{"prof_id" : "0123456789ABCDEF0123456789ABCDEF", "prof_name" : "ScanSnip",
            "user_id" : "FEDCBA9876543210FEDCBA9876543210", "user_name" : "ScanSnip", "icon_id" : 68,
            "color_id" : 2, "disp_order" : 6, "scan_info" : []}], "version" : 3}
            """.utf8)
        let count = UInt32(json.count)
        let body = VENS.bigEndian(UInt32(16 + json.count)) + [0x02, 0x00] + [UInt8](repeating: 0, count: 10)
            + [UInt8(count & 0xFF), UInt8(count >> 8 & 0xFF), 0, 0] + json
        let reply = try SSNR.JSONReply(frame: serverFrame(body: body))
        #expect(reply.call == 0x0200)
        let list = try JSONDecoder().decode(SSNR.ProfileList.self, from: Data(try #require(reply.json)))
        #expect(list.version == 3)
        #expect(list.profiles == [SSNR.Profile(id: "0123456789ABCDEF0123456789ABCDEF", name: "ScanSnip",
                                               userID: "FEDCBA9876543210FEDCBA9876543210", userName: "ScanSnip",
                                               iconID: 68, colorID: 2, displayOrder: 6, scanInfo: [])])
    }

    @Test func truncatedReply() {
        #expect(throws: VENSError.truncated(expected: 36, actual: 20)) {
            try SSNR.JSONReply(frame: serverFrame(body: [0, 0, 0, 4]))
        }
    }
}

@Suite struct SSNRNoticeTests {
    private func notice(kind: UInt32, counter: UInt8) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 48)
        bytes.replaceSubrange(0..<4, with: [0, 0, 0, 0x30])
        bytes.replaceSubrange(4..<8, with: Array("ssNR".utf8))
        bytes.replaceSubrange(8..<12, with: VENS.bigEndian(kind))
        bytes[16] = counter
        bytes.replaceSubrange(20..<24, with: [192, 0, 2, 20])
        bytes.replaceSubrange(24..<30, with: [0x02, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE])
        return bytes
    }

    @Test func scanButton() {
        let parsed = SSNR.Notice(notice(kind: 1, counter: 9))
        #expect(parsed?.kind == .scanButton)
        #expect(parsed?.counter == 9)
    }

    @Test func profilesChanged() {
        #expect(SSNR.Notice(notice(kind: 0x30, counter: 0x0A))?.kind == .profilesChanged)
    }

    @Test func userChosen() {
        #expect(SSNR.Notice(notice(kind: 0x11, counter: 0x10))?.kind == .userChosen)
    }

    @Test func notANotice() {
        #expect(SSNR.Notice(Array(notice(kind: 1, counter: 1).prefix(40))) == nil)
        var vens = notice(kind: 1, counter: 1)
        vens.replaceSubrange(4..<8, with: Array("VENS".utf8))
        #expect(SSNR.Notice(vens) == nil)
    }
}

@Suite struct SSNRScanSettingsTests {
    /// ScanSnap Home's `D4` data for a scan from the iX1500's panel (colour, 300 dpi, automatic size), 2026-12-06.
    @Test func parameterBlockMatchesHome() {
        #expect(SSNR.homeParameterBlock(VENS.ScanParameters()) == bytes("""
            00030101d000c1808080908080000000000000000000000000000000000000300010012c012c05810d00000028d0000044dc040000000000000000000000000000000000000000000000000000000000
            """))
    }

    /// The default (colour, 300 dpi, automatic size, double-feed detection) has the scanner crop, worked out by hand
    /// from the iOS app's block.
    @Test func croppingBlockByHand() {
        var expected = [UInt8](repeating: 0, count: 80)
        expected.replaceSubrange(0..<14, with: [0, 3, 1, 1, 0xD0, 1, 0xC1, 0x80, 0x80, 0xC8, 0x80, 0x80, 0x80, 0])
        expected[31] = 0x30
        expected.replaceSubrange(32..<57, with: [0x00, 0x10, 0x01, 0x2C, 0x01, 0x2C, 5, 0x82, 0x0B, 0,
                                                 0, 0, 0x28, 0xD0, 0, 0, 0x44, 0xDC, 4, 0, 0, 0, 1, 1, 1])
        #expect(SSNR.croppingParameterBlock(VENS.ScanParameters()) == expected)
        #expect(SSNR.parameterBlock(VENS.ScanParameters()) == expected)
    }

    /// The iX500 over Wi-Fi took the iX1500's cropping block at 300 dpi and the automatic size (2026-12-12): a slip came
    /// back 922 pixels wide of the 2608-pixel window. It gets the same block, with only the resolution and the window's
    /// height changed, at 150, 200 and 600 dpi (byte 13 is `80` at 600 dpi, as the block sets it) and as a long page
    /// below 600 dpi. A long page at 600 dpi and a fixed size get Home's block. Worked out by hand:
    /// `00 03 01 01 D0 01 C1 80 80 C8 80 80 80 00`, `30` at 31, then `00 10`, the resolution twice, `05 82 0B 00`,
    /// width `28D0`, height (`44DC` automatic, `9F44` long page) and `04 00 00 00 01 01 01`.
    @Test func theIX500Crops() {
        // The window's width and height are u32s after `05 82 0B 00`: `00 00 28 D0`, then `00 00 44 DC` or `00 00 9F 44`.
        func full(dpi: [UInt8], height: [UInt8], byte13: UInt8 = 0) -> [UInt8] {
            var expected = [UInt8](repeating: 0, count: 80)
            expected.replaceSubrange(0..<14, with: [0, 3, 1, 1, 0xD0, 1, 0xC1, 0x80, 0x80, 0xC8, 0x80, 0x80, 0x80, byte13])
            expected[31] = 0x30
            expected.replaceSubrange(32..<57, with: [0x00, 0x10] + dpi + dpi + [5, 0x82, 0x0B, 0, 0, 0, 0x28, 0xD0]
                                     + height + [4, 0, 0, 0, 1, 1, 1])
            return expected
        }
        let automatic: [UInt8] = [0, 0, 0x44, 0xDC], long: [UInt8] = [0, 0, 0x9F, 0x44]
        #expect(VENS.iX500ParameterBlock(VENS.ScanParameters()) == full(dpi: [0x01, 0x2C], height: automatic))
        #expect(VENS.iX500ParameterBlock(VENS.ScanParameters(resolution: 150))
                == full(dpi: [0x00, 0x96], height: automatic))
        #expect(VENS.iX500ParameterBlock(VENS.ScanParameters(resolution: 200))
                == full(dpi: [0x00, 0xC8], height: automatic))
        #expect(VENS.iX500ParameterBlock(VENS.ScanParameters(resolution: 600))
                == full(dpi: [0x02, 0x58], height: automatic, byte13: 0x80))
        #expect(VENS.iX500ParameterBlock(VENS.ScanParameters(pageSize: .longPage))
                == full(dpi: [0x01, 0x2C], height: long))
        #expect(VENS.iX500ParameterBlock(VENS.ScanParameters(resolution: 150, pageSize: .longPage))
                == full(dpi: [0x00, 0x96], height: long))
        // Home's block: cropping off, a fixed size, and a long page at 600 dpi.
        let home = VENS.iX500ParameterBlock(VENS.ScanParameters(cropsToPaper: false))
        #expect(Array(home[0..<14]) == [0, 3, 1, 1, 0xD0, 0, 0xC1, 0x80, 0x80, 0x80, 0x90, 0x80, 0x80, 0])
        #expect(Array(home[38...40]) == [5, 0x81, 0])
        #expect(home == VENS.parameterBlock(VENS.ScanParameters(cropsToPaper: false)))
        for other in [VENS.ScanParameters(resolution: 600, pageSize: .longPage), .init(pageSize: .a4),
                      .init(resolution: 150, pageSize: .a4), .init(resolution: 600, pageSize: .a4),
                      .init(cropsToPaper: false), .init(resolution: 150, cropsToPaper: false),
                      .init(resolution: 600, cropsToPaper: false)] {
            #expect(!VENS.iX500CropsToPaper(other))
            #expect(VENS.iX500ParameterBlock(other) == VENS.parameterBlock(other))
            #expect(VENS.iX500ParameterBlock(other)[5] == 0)
            #expect(VENS.iX500ParameterBlock(other)[9] == 0x80)
        }
    }

    /// The ScanSnap iOS app's `D4` data for the iX1500 (200 dpi, automatic size and colour, 2026-12-06), whose
    /// JPEGs came back cropped to the slip. Ours differs only in byte 7 and the grey window (automatic colour) and the
    /// height (the app's `45A4`, ours `44DC` as in `E9`).
    @Test func croppingBlockFollowsTheApp() {
        let app = bytes("""
            00030101d001c1c180c880808000000000000000000000000000000000000030\
            001000c800c805820b00000028d0000045a4040000000101010000000000000000000000000000000000000000000000\
            011000c800c802820b00000028d0000045a4040000000101010000000000000000000000000000000000000000000000
            """)
        #expect(app.count == 128)
        let ours = SSNR.croppingParameterBlock(.init(resolution: 200))
        #expect(ours.count == 80)
        #expect(ours.indices.filter { ours[$0] != app[$0] } == [7, 48, 49])
    }

    @Test func croppingForAutomaticAndLongPageOnly() {
        let long = SSNR.parameterBlock(.init(resolution: 150, pageSize: .longPage, detectsDoubleFeed: false))
        #expect(Array(long[2...5]) == [1, 1, 0, 1])
        #expect(Array(long[38...40]) == [5, 0x82, 0x0B])
        #expect(Array(long[42..<50]) == [0, 0, 0x28, 0xD0, 0, 0, 0x9F, 0x44])
        #expect(SSNR.parameterBlock(.init(pageSize: .a4)) == SSNR.homeParameterBlock(.init(pageSize: .a4)))
        #expect(SSNR.parameterBlock(.init(pageSize: .a4))[5] == 0)
        for size in [VENS.PageSize.automatic, .longPage] {
            let whole = VENS.ScanParameters(pageSize: size, cropsToPaper: false)
            #expect(SSNR.parameterBlock(whole) == SSNR.homeParameterBlock(whole))
        }
        #expect(VENS.ScanParameters().cropsToPaper)
        let fine = SSNR.croppingParameterBlock(.init(resolution: 600, removesBlankPages: false))
        #expect(Array(fine[8...13]) == [0x80, 0xC8, 0x80, 0x80, 0x80, 0x80])
        #expect(SSNR.croppingParameterBlock(.init(resolution: 150, removesBlankPages: true))[8] == 0xE0)
    }

    /// At 600 dpi the cropping block hung the scanner (2026-12-11): Home's block goes instead, whatever `cropsToPaper`
    /// says. Home's 600 dpi quality byte (40) is `0A`, the cropping block's `0B`.
    @Test func noCroppingBlockAt600dpi() {
        for size in [VENS.PageSize.automatic, .longPage] {
            let fine = VENS.ScanParameters(resolution: 600, pageSize: size)
            #expect(fine.cropsToPaper)
            #expect(SSNR.parameterBlock(fine) == SSNR.homeParameterBlock(fine))
            #expect(SSNR.parameterBlock(fine)[5] == 0)
            #expect(Array(SSNR.parameterBlock(fine)[38...40]) == [5, 0x81, 0x0A])
        }
        #expect(SSNR.parameterBlock(.init(resolution: 300))[5] == 1)
    }

    /// At 600 dpi the iX1500 refused a long page (sense 05/26/00, cropping on and off) and hung with cropping
    /// (2026-12-11), so it is sent the automatic size, uncropped. Other resolutions go as given.
    @Test func wiFiParametersAt600dpi() {
        let long = SSNR.wiFiParameters(.init(resolution: 600, pageSize: .longPage, detectsDoubleFeed: false))
        #expect(long.resolution == 600)
        #expect(long.pageSize == .automatic)
        #expect(!long.cropsToPaper)
        #expect(!long.detectsDoubleFeed)
        #expect(SSNR.wiFiParameters(.init(resolution: 600, pageSize: .a4)).pageSize == .a4)
        for dpi in [150, 200, 300] {
            let given = VENS.ScanParameters(resolution: dpi, pageSize: .longPage)
            let sent = SSNR.wiFiParameters(given)
            #expect(sent.pageSize == .longPage)
            #expect(sent.cropsToPaper)
            #expect(SSNR.parameterBlock(sent) == SSNR.parameterBlock(given))
        }
    }

    /// Black and white at 600 dpi (automatic size, double-feed detection): the cropping block's 32 bytes, then the
    /// iX100 app's black-and-white window at 300 dpi, worked out by hand from the iOS app's capture (2026-12-12).
    @Test func blackAndWhiteBlockByHand() {
        var expected = [UInt8](repeating: 0, count: 80)
        expected.replaceSubrange(0..<14, with: [0, 3, 1, 1, 0xD0, 1, 0xC1, 0x80, 0x80, 0xC8, 0x80, 0x80, 0x80, 0])
        expected[31] = 0x30
        expected.replaceSubrange(32..<61, with: [0x00, 0x40, 0x01, 0x2C, 0x01, 0x2C, 0, 0x03, 0, 0,
                                                 0, 0, 0x28, 0xD0, 0, 0, 0x44, 0xDC, 4, 0, 0, 0, 1, 1, 1, 1, 0, 0, 6])
        let best = VENS.ScanParameters(resolution: 600, colorMode: .blackAndWhite)
        #expect(SSNR.blackAndWhiteParameterBlock(best) == expected)
        #expect(SSNR.parameterBlock(best) == expected)
    }

    /// The ScanSnap iOS app's `D4` data for its Best black and white (300 dpi window, automatic size, 2026-12-12),
    /// whose G4 TIFF came back at 600 dpi, cropped. Ours differs in byte 1 (both sides; the app's 1 reads the front only)
    /// and the height (the app's `45A4`, ours `44DC`).
    @Test func blackAndWhiteBlockFollowsTheApp() {
        let app = bytes("""
            00010101d001c18080c880808000000000000000000000000000000000000030\
            0040012c012c00030000000028d0000045a4040000000101010100000600000000000000000000000000000000000000
            """)
        #expect(app.count == 80)
        let ours = SSNR.parameterBlock(.init(resolution: 600, colorMode: .blackAndWhite))
        #expect(ours.indices.filter { ours[$0] != app[$0] } == [1, 48, 49])
    }

    /// The window is half the pages' resolution: 150 dpi for 300, 200 for 400, 300 for 600; never 600 (it gave broken
    /// data marked 1200 dpi, 2026-12-12). A long page keeps its height; byte 8 and 4 follow the settings.
    @Test func blackAndWhiteSendsHalfTheResolution() {
        for (pages, window) in [(300, [UInt8(0x00), 0x96]), (400, [0x00, 0xC8]), (600, [0x01, 0x2C])] {
            let parameters = VENS.ScanParameters(resolution: pages, colorMode: .blackAndWhite)
            #expect(parameters.isValid)
            #expect(parameters.windowResolution == pages / 2)
            let block = SSNR.parameterBlock(parameters)
            #expect(Array(block[34..<38]) == window + window)
            #expect(block[13] == 0)
        }
        let long = SSNR.parameterBlock(.init(resolution: 400, pageSize: .longPage, detectsDoubleFeed: false,
                                             removesBlankPages: true, colorMode: .blackAndWhite))
        #expect(Array(long[42..<50]) == [0, 0, 0x28, 0xD0, 0, 0, 0x9F, 0x44])
        #expect(long[4] == 0)
        #expect(long[8] == 0xE0)
        // cropsToPaper off still crops: black and white has only the app's block.
        let uncropped = VENS.ScanParameters(resolution: 600, cropsToPaper: false, colorMode: .blackAndWhite)
        #expect(SSNR.parameterBlock(uncropped) == SSNR.parameterBlock(.init(resolution: 600, colorMode: .blackAndWhite)))
        #expect(VENS.ScanParameters(resolution: 300).windowResolution == 300)
    }

    /// 300, 400 and 600 dpi only, at the automatic size or a long page; colour keeps its own resolutions.
    @Test func blackAndWhiteResolutionsAndSizes() {
        for dpi in [150, 200, 1200] {
            #expect(!VENS.ScanParameters(resolution: dpi, colorMode: .blackAndWhite).isValid)
        }
        #expect(!VENS.ScanParameters(resolution: 400).isValid)
        for size in [VENS.PageSize.a4, .letter, .legal, .b5, .a5, .b6] {
            #expect(!VENS.ScanParameters(resolution: 600, pageSize: size, colorMode: .blackAndWhite).isValid)
        }
        #expect(VENS.ScanParameters(resolution: 600, pageSize: .longPage, colorMode: .blackAndWhite).isValid)
        #expect(VENS.ScanParameters().colorMode == .color)
    }

    /// Black and white sends no `E9`, as the iOS app; colour does, as Home. `wiFiParameters` leaves a 600 dpi black and
    /// white alone (its window is 300 dpi): long page and cropping as given.
    @Test func blackAndWhiteSendsNoPreReadModeAndKeepsALongPage() {
        let best = VENS.ScanParameters(resolution: 600, pageSize: .longPage, colorMode: .blackAndWhite)
        #expect(!SSNR.sendsPreReadMode(best))
        #expect(SSNR.sendsPreReadMode(VENS.ScanParameters()))
        #expect(SSNR.wiFiParameters(best) == best)
    }

    /// Home's `E9` data was the iX500's for the same settings.
    @Test func windowBlockMatchesHome() {
        #expect(VENS.windowBlock(VENS.ScanParameters()) == bytes("012c012c000028d0000044dc05") + [UInt8](repeating: 0, count: 19))
    }

    @Test func probeIsVENSLayoutWithItsOwnMagic() {
        let probe = SSNR.probe(hostIP: hostIP, hostMAC: mac, replyPort: 0xD7E0, flag: SSNR.heartbeatFlag, sequence: 1)
        #expect(probe.count == 32)
        #expect(Array(probe[0..<8]) == Array("ssNR".utf8) + [0, 0, 0, 1])
        #expect(Array(probe[8..<18]) == hostIP + mac)
        #expect(Array(probe[22..<26]) == [0xD7, 0xE0, 0x10, 0x00])
    }
}


@Suite struct SSNRProfileWriteTests {
    @Test func usersAndSelection() throws {
        let json = Data("""
            {"conn_user" : {"users" : [{"name" : "Mac", "app_ver" : 1, "prof_stat" : 1, "scloud_user" : "",
            "host_id" : "02aabbccddee0000", "icon_id" : 9, "color_id" : 1}], "select" : {"id" : "02aabbccddee0000",
            "kind" : 1}}, "version" : 3, "profiles" : []}
            """.utf8)
        let list = try JSONDecoder().decode(SSNR.ProfileList.self, from: json)
        #expect(list.users?.select == SSNR.ProfileList.Selection(id: "02aabbccddee0000", kind: 1))
        #expect(list.users?.users == [SSNR.ProfileList.User(name: "Mac", hostID: "02aabbccddee0000", colorID: 1)])
        #expect(list.profiles.isEmpty)
    }

    @Test func hostIDText() {
        #expect(SSNR.hostIDText(mac: [0x02, 0xAA, 0xBB, 0xCC, 0xDD, 0x0E]) == "02aabbccdd0e0000")
    }

    @Test func writeIsJSONWithOurUserAndTile() throws {
        let body = SSNR.profileWriteJSON(
            userName: "Scan \"Snip\"", userID: "FEDCBA9876543210FEDCBA9876543210", hostID: "02aabbccddee0000",
            colorID: 2, hostAddress: "192.0.2.20",
            selection: SSNR.ProfileList.Selection(id: "02aabbccddee0000", kind: 1),
            profiles: [SSNR.PanelProfile(id: "0123456789ABCDEF0123456789ABCD01", name: "Tile", iconID: 68,
                                         description: "Scan to it")])
        let object = try #require(try JSONSerialization.jsonObject(with: Data(body)) as? [String: Any])
        #expect(object["version"] as? Int == 3)
        let users = try #require(object["conn_user"] as? [String: Any])
        let user = try #require((users["users"] as? [[String: Any]])?.first)
        #expect(user["name"] as? String == "Scan \"Snip\"")
        #expect(user["host_id"] as? String == "02aabbccddee0000")
        #expect(user["color_id"] as? Int == 2)
        let select = try #require(users["select"] as? [String: Any])
        #expect(select["id"] as? String == "02aabbccddee0000")
        #expect(select["kind"] as? Int == 1)
        let list = try JSONDecoder().decode(SSNR.ProfileList.self, from: Data(body))
        #expect(list.profiles == [SSNR.Profile(id: "0123456789ABCDEF0123456789ABCD01", name: "Tile",
                                               userID: "FEDCBA9876543210FEDCBA9876543210", userName: "Scan \"Snip\"",
                                               iconID: 68, colorID: 2, displayOrder: 1, description: "Scan to it",
                                               // The tile written offers every choice and starts at automatic.
                                               scanInfo: [SSNR.ScanSettings(colorMode: .automatic, sides: .both,
                                                                            quality: .automatic)])])
        let profile = try #require((object["profiles"] as? [[String: Any]])?.first)
        #expect(profile["prof_desc"] as? String == "Scan to it")
        #expect(profile["host_address"] as? String == "192.0.2.20")
    }
}

@Suite struct SSNRMergeTests {
    private let current = Array("""
        {"conn_user" : {"users" : [{"name" : "Mac", "app_ver" : 1, "prof_stat" : 1, "scloud_user" : "",
        "host_id" : "02aabbccddee0000", "icon_id" : 9, "color_id" : 1}], "select" : {"id" : "02aabbccddee0000",
        "kind" : 1}}, "version" : 3, "profiles" : [{"prof_id" : "11111111111111111111111111111111",
        "prof_name" : "Folder", "user_id" : "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", "icon_id" : 7, "disp_order" : 1}]}
        """.utf8)

    private func ours(_ profiles: [SSNR.PanelProfile]) -> [UInt8] {
        SSNR.profileWriteJSON(userName: "ScanSnip", userID: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB",
                              hostID: "0211223344550000", colorID: 2, hostAddress: "192.0.2.20",
                              selection: SSNR.ProfileList.Selection(id: "0211223344550000", kind: 1),
                              profiles: profiles)
    }

    private let tile = SSNR.PanelProfile(id: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBB01", name: "ScanSnip", iconID: 68)

    private func decode(_ bytes: [UInt8]?) throws -> SSNR.ProfileList {
        try JSONDecoder().decode(SSNR.ProfileList.self, from: Data(try #require(bytes)))
    }

    @Test func addingAUserKeepsTheOthersTheChoiceAndTheProfiles() throws {
        let list = try decode(SSNR.mergedProfileList(current, adding: ours([tile]), userID: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", replacingProfiles: false))
        #expect(list.users?.users.map(\.hostID) == ["02aabbccddee0000", "0211223344550000"])
        #expect(list.users?.select == SSNR.ProfileList.Selection(id: "02aabbccddee0000", kind: 1))
        #expect(list.profiles.map(\.name) == ["Folder"])
        #expect(list.version == 3)
    }

    @Test func aUserAlreadyListedIsNotAddedTwice() throws {
        let once = try #require(SSNR.mergedProfileList(current, adding: ours([tile]), userID: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", replacingProfiles: false))
        let list = try decode(SSNR.mergedProfileList(once, adding: ours([tile]), userID: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", replacingProfiles: false))
        #expect(list.users?.users.count == 2)
    }

    @Test func writingOurProfilesReplacesOnlyOurs() throws {
        let first = try #require(SSNR.mergedProfileList(current, adding: ours([tile]), userID: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", replacingProfiles: true))
        let second = SSNR.PanelProfile(id: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBB02", name: "Two", iconID: 67)
        let list = try decode(SSNR.mergedProfileList(first, adding: ours([second]), userID: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", replacingProfiles: true))
        #expect(list.profiles.map(\.name) == ["Folder", "Two"])
    }

    @Test func writingOurProfilesAlsoUpdatesOurUsersColour() throws {
        let red = try #require(SSNR.mergedProfileList(current, adding: ours([tile]), userID: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", replacingProfiles: true))
        let green = SSNR.profileWriteJSON(userName: "ScanSnip", userID: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB",
                                          hostID: "0211223344550000", colorID: 5, hostAddress: "192.0.2.20",
                                          selection: SSNR.ProfileList.Selection(id: "0211223344550000", kind: 1),
                                          profiles: [tile])
        let list = try decode(SSNR.mergedProfileList(red, adding: green, userID: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", replacingProfiles: true))
        #expect(list.users?.users.map(\.colorID) == [1, 5])
        #expect(list.profiles.map(\.colorID) == [nil, 5])
        let added = try decode(SSNR.mergedProfileList(red, adding: green, userID: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", replacingProfiles: false))
        #expect(added.users?.users.map(\.colorID) == [1, 2])
    }

    @Test func aTileCanHaveItsOwnColour() throws {
        let green = SSNR.PanelProfile(id: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBB02", name: "Green", iconID: 67, colorID: 4)
        let body = SSNR.profileWriteJSON(userName: "ScanSnip", userID: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB",
                                         hostID: "0211223344550000", colorID: 8, hostAddress: "192.0.2.20",
                                         selection: SSNR.ProfileList.Selection(id: "0211223344550000", kind: 1),
                                         profiles: [tile, green])
        let list = try decode(body)
        #expect(list.users?.users.map(\.colorID) == [8])
        #expect(list.profiles.map(\.colorID) == [8, 4])
    }

    @Test func notAProfileList() {
        #expect(SSNR.mergedProfileList(Array("[]".utf8), adding: ours([tile]), userID: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", replacingProfiles: true) == nil)
    }
}

@Suite struct SSNRStatusTests {
    @Test func chosenHostIDIsBytes32To39() {
        var status = [UInt8](repeating: 0, count: 0x30)
        status.replaceSubrange(32..<40, with: [0x02, 0x11, 0x22, 0x33, 0x44, 0x55, 0, 0])
        status[16] = 0xD0
        #expect(SSNR.chosenHostID(status: status) == [0x02, 0x11, 0x22, 0x33, 0x44, 0x55, 0, 0])
        #expect(SSNR.chosenHostID(status: status) == SSNR.hostID(mac: [0x02, 0x11, 0x22, 0x33, 0x44, 0x55]))
        #expect(SSNR.PanelState(status: status) == .other(0xD0))
    }

    @Test func userColoursAreOneToEight() {
        #expect(SSNR.userColorIDs == 1...8)
    }

    @Test func aShortStatusNamesNoOne() {
        #expect(SSNR.chosenHostID(status: [UInt8](repeating: 0, count: 39)) == nil)
    }
}

@Suite struct SSNRPanelEditTests {
    @Test func aNameGivesItsLetterIcon() {
        #expect(SSNR.PanelProfile.letterIconID(for: "Alpha") == 66)
        #expect(SSNR.PanelProfile.letterIconID(for: "c") == 68)
        #expect(SSNR.PanelProfile.letterIconID(for: "Snip") == 84)
        #expect(SSNR.PanelProfile.letterIconID(for: "zed") == 91)
        #expect(SSNR.PanelProfile.letterIconID(for: "9 lives") == nil)
        #expect(SSNR.PanelProfile.letterIconID(for: "Émile") == nil)
        #expect(SSNR.PanelProfile.letterIconID(for: "") == nil)
    }

    private let hostID = "0211223344550000"
    private let userID = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"
    private let tile = SSNR.PanelProfile(id: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBB01", name: "Tile", iconID: 84,
                                         description: "Scan to Tile")

    /// The scanner's list as it would read after `tiles` were written for "ScanSnip" (colour 8), beside a "Mac" user.
    private func scanner(_ tiles: [SSNR.PanelProfile], userName: String = "ScanSnip") -> [UInt8] {
        let mac = Array("""
            {"conn_user" : {"users" : [{"name" : "Mac", "host_id" : "02aabbccddee0000", "color_id" : 1}],
            "select" : {"id" : "0211223344550000", "kind" : 1}}, "version" : 3,
            "profiles" : [{"prof_id" : "11111111111111111111111111111111", "prof_name" : "Folder",
            "user_id" : "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", "icon_id" : 7}]}
            """.utf8)
        return SSNR.mergedProfileList(mac, adding: ours(tiles, userName: userName), userID: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", replacingProfiles: true)!
    }

    private func ours(_ tiles: [SSNR.PanelProfile], userName: String = "ScanSnip", colorID: Int = 8) -> [UInt8] {
        SSNR.profileWriteJSON(userName: userName, userID: userID, hostID: hostID, colorID: colorID,
                              hostAddress: "192.0.2.20", selection: SSNR.ProfileList.Selection(id: hostID, kind: 1),
                              profiles: tiles)
    }

    private func decode(_ bytes: [UInt8]?) throws -> SSNR.ProfileList {
        try JSONDecoder().decode(SSNR.ProfileList.self, from: Data(try #require(bytes)))
    }

    private func differs(_ list: [UInt8], name: String = "ScanSnip", colorID: Int = 8,
                         _ tiles: [SSNR.PanelProfile]?) throws -> Bool {
        SSNR.differs(try decode(list), hostID: hostID, userID: userID, userName: name, colorID: colorID, profiles: tiles)
    }

    @Test(arguments: [
        ("ChockaDocs - Alex's MacBook Air", "ChockaDocs - Alexs MacBook Ai"),
        ("ChockaDocs - Alex’s MacBook Air", "ChockaDocs - Alexs MacBook Ai"),
        ("  Alex‘s\t  Desk\n", "Alexs Desk"),
        (String(repeating: "a", count: 29), String(repeating: "a", count: 29)),
        (String(repeating: "a", count: 30), String(repeating: "a", count: 29)),
        (String(repeating: "a", count: 31), String(repeating: "a", count: 29)),
        (String(repeating: "a", count: 300), String(repeating: "a", count: 29)),
        ("", "ScanSnip"),
        ("  '‘’ʼ＇  ", "ScanSnip"),
        ("  Cafe\u{301} d’aujourd’hui  📄 ", "Café daujourdhui 📄"),
        (String(repeating: "📄", count: 15), String(repeating: "📄", count: 7)),
    ]) func namesInTheWriteAndReadback(input: String, expected: String) throws {
        var profile = tile
        profile.name = input
        let body = ours([profile], userName: input)
        let list = try decode(body)
        #expect(list.users?.users.first?.name == expected)
        #expect(list.profiles.map(\.name) == [expected])
        #expect(list.profiles.map(\.userName) == [expected])
        #expect(list.profiles.map(\.id) == [tile.id])
        #expect(list.profiles.map(\.userID) == [userID])
        #expect(try !differs(body, name: input, [profile]))
    }

    @Test(arguments: [0, 47, 48, 49, 300])
    func profileDescriptionLimit(count: Int) throws {
        let input = String(repeating: "a", count: count)
        let expected = String(repeating: "a", count: min(count, 48))
        var profile = SSNR.PanelProfile(id: tile.id, name: tile.name, iconID: tile.iconID, description: input)
        #expect(profile.description == expected)
        let body = ours([profile])
        #expect(try decode(body).profiles.first?.description == expected)
        #expect(try !differs(body, [profile]))
        profile.description = String(repeating: "b", count: 49)
        #expect(profile.description == String(repeating: "b", count: 48))
        #expect(try differs(body, [profile]))
    }

    @Test func collisionSuffixesAndExistingTagsFitAfterTruncation() throws {
        let base = String(repeating: "a", count: 29)
        let shortBase = String(repeating: "a", count: 25)
        var first = tile
        first.name = base + " first"
        let second = SSNR.PanelProfile(id: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBB02", name: base + " second", iconID: 84)
        let tagged = SSNR.PanelProfile(id: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBB03", name: base + " (2)", iconID: 84)
        let tiles = [first, second, tagged]
        let body = ours(tiles, userName: base + " [A1]")
        let list = try decode(body)
        #expect(list.users?.users.first?.name == String(repeating: "a", count: 24) + " [A1]")
        #expect(list.profiles.map(\.name) == [base, shortBase + " (3)", shortBase + " (2)"])
        #expect(list.profiles.map(\.id) == tiles.map(\.id))
        #expect(try !differs(body, name: base + " [A1]", Array(tiles.reversed())))
    }

    @Test func aUserNameCollisionTagsOurUserAndOnlyOurTileOwner() throws {
        let base = String(repeating: "a", count: 29)
        let tagged = String(repeating: "a", count: 25) + " (2)"
        let current = Array("""
            {"conn_user":{"select":{"id":"\(hostID)"},"users":[
                {"name":"\(base)","host_id":"02aabbccddee0000"},
                {"name":"Other’s Mac","host_id":"02aabbccddef0000"}]},
             "profiles":[{"prof_id":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA01","prof_name":"Other’s tile",
               "user_id":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","user_name":"Other’s Mac"}]}
            """.utf8)
        let body = try #require(SSNR.mergedProfileList(current, adding: ours([tile], userName: base + " long"),
                                                       userID: userID, replacingProfiles: true))
        let list = try decode(body)
        #expect(list.users?.users.map(\.name) == [base, "Other’s Mac", tagged])
        #expect(list.users?.users.last?.hostID == hostID)
        #expect(list.profiles.map(\.name) == ["Other’s tile", "Tile"])
        #expect(list.profiles.map(\.userName) == ["Other’s Mac", tagged])
        #expect(try !differs(body, name: base + " long", [tile]))
    }

    @Test func theSameUserAndTilesNeedNoWrite() throws {
        #expect(try !differs(scanner([tile]), [tile]))
        #expect(try !differs(scanner([tile]), nil))
    }

    @Test func aRenamedUserOrNewColourNeedsAWrite() throws {
        #expect(try differs(scanner([tile]), name: "Renamed", nil))
        #expect(try differs(scanner([tile]), colorID: 4, nil))
    }

    @Test func aRenamedRemovedOrChangedTileNeedsAWrite() throws {
        var renamed = tile
        renamed.name = "Receipts"
        var icon = tile
        icon.iconID = 24
        var described = tile
        described.description = "Scan receipts"
        var green = tile
        green.colorID = 4
        for changed in [renamed, icon, described, green] {
            #expect(try differs(scanner([tile]), [changed]))
        }
        #expect(try differs(scanner([tile]), []))
        #expect(try !differs(scanner([]), []))
    }

    /// A tile's settings are compared only where the app gives one: the scanner then shows the app's again after a
    /// person changed them on the panel.
    @Test func changedTileSettingsNeedAWrite() throws {
        var mono = tile
        mono.scanSettings = SSNR.ScanSettings(colorMode: .blackAndWhite, sides: .front, quality: .best)
        #expect(try !differs(scanner([mono]), [mono]))
        // Written with Home's template (automatic, both sides): every wanted field differs.
        #expect(try differs(scanner([tile]), [mono]))
        var changedOnPanel = mono
        changedOnPanel.scanSettings = SSNR.ScanSettings(colorMode: .blackAndWhite, sides: .both, quality: .best)
        #expect(try differs(scanner([changedOnPanel]), [mono]))
        // Only the colour wanted: the sides and quality on the scanner are left alone.
        var colourOnly = tile
        colourOnly.scanSettings = SSNR.ScanSettings(colorMode: .blackAndWhite, sides: nil, quality: nil)
        #expect(try !differs(scanner([changedOnPanel]), [colourOnly]))
        // No settings wanted: the panel's changes are kept.
        #expect(try !differs(scanner([changedOnPanel]), [tile]))
    }

    @Test func aUserTheListLacksDiffers() throws {
        let list = try decode(scanner([tile]))
        #expect(SSNR.differs(list, hostID: "0299999999990000", userID: userID, userName: "ScanSnip", colorID: 8,
                             profiles: nil))
    }

    @Test func updatingTheUserAloneRenamesItAndKeepsTheTiles() throws {
        let list = try decode(SSNR.mergedProfileList(scanner([tile]), adding: ours([], userName: "Renamed", colorID: 4), userID: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB",
                                                     updatingUser: true, replacingProfiles: false))
        let user = try #require(list.users?.users.first { $0.hostID == hostID })
        #expect(user.name == "Renamed")
        #expect(user.colorID == 4)
        #expect(list.profiles.map(\.name) == ["Folder", "Tile"])
    }

    @Test func writingNoTilesRemovesOursOnly() throws {
        let list = try decode(SSNR.mergedProfileList(scanner([tile]), adding: ours([]), userID: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB", replacingProfiles: true))
        #expect(list.profiles.map(\.name) == ["Folder"])
        #expect(list.users?.users.count == 2)
    }

    @Test func removingAUserDropsItsEntryAndTilesOnly() throws {
        let list = try decode(SSNR.profileList(scanner([tile]), removingHostID: hostID, userID: userID))
        #expect(list.users?.users.map(\.hostID) == ["02aabbccddee0000"])
        #expect(list.users?.select?.id == hostID)
        #expect(list.profiles.map(\.name) == ["Folder"])
        #expect(SSNR.profileList(Array("[]".utf8), removingHostID: hostID, userID: userID) == nil)
    }
}
