import Testing
@testable import ScanSnipProtocol

@Suite struct FujitsuUSBTests {
    @Test func commandBlockCarriesTheCDBAtOffset19() {
        // INQUIRY as sent to the iX100 on 2026-11-29: 43, 18 zeros, then 12 00 00 00 60 00, then 6 zeros.
        let block = FujitsuUSB.commandBlock([0x12, 0, 0, 0, 0x60, 0])
        #expect(block.count == 31)
        #expect(block[0] == 0x43)
        #expect(Array(block[1..<19]) == [UInt8](repeating: 0, count: 18))
        #expect(Array(block[19..<25]) == [0x12, 0, 0, 0, 0x60, 0])
        #expect(Array(block[25...]) == [UInt8](repeating: 0, count: 6))
    }

    @Test func aTwelveByteCDBFillsTheBlock() {
        let cdb: [UInt8] = [0x28, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x0C]
        #expect(FujitsuUSB.maximumCDBLength == 12)
        #expect(Array(FujitsuUSB.commandBlock(cdb)[19...]) == cdb)
    }

    @Test func statusPacket() throws {
        // As the iX100 answered: 53 then zeros (GOOD); and with 02 at byte 9 (CHECK CONDITION) for D9.
        let good = try #require(FujitsuUSB.StatusPacket([0x53] + [UInt8](repeating: 0, count: 12)))
        #expect(good.isGood && !good.isCheckCondition)
        var bytes = [0x53] + [UInt8](repeating: 0, count: 12)
        bytes[9] = 2
        let check = try #require(FujitsuUSB.StatusPacket(bytes))
        #expect(check.isCheckCondition && check.scsiStatus == 2)
        #expect(FujitsuUSB.StatusPacket([0x53, 0, 0]) == nil)
    }

    // Worked by hand for 150 dpi: 8.5 in is 1275 pixels, rounded down to even 1274 (10192 = 0x27D0 in 1/1200 in);
    // 14 in is 2100 lines (16800 = 0x41A0).
    @Test func windowAt150dpi() {
        let window = FujitsuUSB.Window(resolution: 150)
        #expect(window.widthPixels == 1274 && window.maximumLines == 2100 && window.bytesPerLine == 3822)
        // 0x40000 / 3822 = 68 whole lines = 259896 = 0x3F738 bytes, the read the iX100 answered on 2026-11-29.
        #expect(window.readLength() == 259_896)
        #expect(FujitsuUSB.Command.readImage(length: 259_896) == [0x28, 0, 0, 0, 0, 0, 0x03, 0xF7, 0x38, 0])
    }

    // The iX100 scanned at each of these on 2026-11-29 and its pages were 1700, 2550 and 5100 pixels wide. Worked
    // by hand: 8.5 in is 1700, 2550 and 5100 pixels (all even), 10200 = 0x27D8 in 1/1200 in; 14 in is 16800 =
    // 0x41A0. A read of up to 0x40000 bytes holds 51 lines of 5100 bytes, 34 of 7650 or 17 of 15300: 260100 bytes
    // each time.
    @Test(arguments: [(200, 1700, 2800, [0x00, 0xC8] as [UInt8]), (300, 2550, 4200, [0x01, 0x2C]), (600, 5100, 8400, [0x02, 0x58])])
    func windowAtOtherResolutions(resolution: Int, width: Int, lines: Int, resolutionBytes: [UInt8]) {
        let window = FujitsuUSB.Window(resolution: resolution)
        #expect(window.widthPixels == width && window.maximumLines == lines && window.bytesPerLine == width * 3)
        #expect(window.readLength() == 260_100)
        let data = window.windowData
        #expect(Array(data[10..<14]) == resolutionBytes + resolutionBytes)
        #expect(Array(data[22..<30]) == [0x00, 0x00, 0x27, 0xD8, 0x00, 0x00, 0x41, 0xA0])
        #expect(Array(window.preReadData[16..<20]) == resolutionBytes + resolutionBytes)
    }

    @Test func preReadData() {
        let data = FujitsuUSB.Window(resolution: 150).preReadData
        #expect(data.count == 32)
        #expect(String(decoding: data[0..<16], as: UTF8.self) == "SET PRE READMODE")
        #expect(Array(data[16...]) == [0x00, 0x96, 0x00, 0x96, 0x00, 0x00, 0x27, 0xD1, 0x00, 0x00, 0x41, 0xA2, 0x05,
                                       0, 0, 0])
        #expect(FujitsuUSB.Command.sendDiagnostic(length: 32) == [0x1D, 0, 0, 0, 0x20, 0])
        // 4116 = 16 × 256 + 20 and 4100 = 16 × 256 + 4: the lengths ScanSnap Home sent as 10 14 and 10 04.
        #expect(FujitsuUSB.Command.sendDiagnostic(length: 4116) == [0x1D, 0, 0, 0x10, 0x14, 0])
        #expect(FujitsuUSB.Command.receiveDiagnostic(length: 4100) == [0x1C, 0, 0, 0x10, 0x04, 0])
        #expect(FujitsuUSB.Command.receiveDiagnostic(length: 1) == [0x1C, 0, 0, 0, 1, 0])
    }

    @Test func windowData() {
        let data = FujitsuUSB.Window(resolution: 150).windowData
        #expect(data.count == 72)
        #expect(Array(data[0..<8]) == [0, 0, 0, 0, 0, 0, 0, 64])
        // The descriptor starts at 8, so its offsets are 8 more.
        #expect(Array(data[10..<14]) == [0x00, 0x96, 0x00, 0x96])
        #expect(Array(data[22..<30]) == [0x00, 0x00, 0x27, 0xD0, 0x00, 0x00, 0x41, 0xA0])
        #expect(data[33] == 5 && data[34] == 8)
        #expect(Array(data[48..<51]) == [0xC1, 0x80, 0x01])
        #expect(data[61] == 0xC0)
        #expect(Array(data[62..<70]) == [0x00, 0x00, 0x27, 0xD1, 0x00, 0x00, 0x41, 0xA2])
        #expect(data[14..<22].allSatisfy { $0 == 0 } && data[70...].allSatisfy { $0 == 0 })
        // As sent on 2026-11-29: 24 00 00 00 00 00 00 00 48 00.
        #expect(FujitsuUSB.Command.setWindow(length: 72) == [0x24, 0, 0, 0, 0, 0, 0, 0, 0x48, 0])
    }

    @Test func gammaAndModePages() {
        let gamma = FujitsuUSB.Window.linearGamma
        #expect(gamma.count == 266 && Array(gamma[0..<10]) == [0, 0, 0x10, 0, 1, 0, 1, 0, 0, 0])
        #expect(gamma[10] == 0 && gamma[265] == 255)
        #expect(FujitsuUSB.Command.sendGamma(length: 266) == [0x2A, 0, 0x83, 0, 0, 0, 0, 0x01, 0x0A, 0])
        #expect(FujitsuUSB.Window.modePages.map(\.count) == [12, 12, 14, 12])
        #expect(FujitsuUSB.Window.modePages[0] == [0, 0, 0, 0, 0x3C, 6, 0, 0x80, 0, 0, 0, 0])
        #expect(FujitsuUSB.Command.modeSelect(length: 12) == [0x15, 0x10, 0, 0, 0x0C, 0])
    }

    @Test func pixelSize() throws {
        // The iX100's answer on 2026-11-29 (first 8 of 32 bytes).
        let size = try #require(FujitsuUSB.PixelSize(data: [0, 0, 0x04, 0xFA, 0, 0, 0x08, 0x34]))
        #expect(size.width == 1274 && size.lines == 2100)
        #expect(FujitsuUSB.PixelSize(data: [0, 0, 4]) == nil)
    }

    @Test func samplesAreInvertedAndKeepTheirOrder() {
        // Two pixels: (0,0,0), which the scanner means as white, then (255,0,10). The order stays: the iX100's
        // lines come top edge first for a sheet fed top first.
        #expect(FujitsuUSB.pixelsFromSamples([0, 0, 0, 255, 0, 10]) == [255, 255, 255, 0, 255, 245])
    }

    // Worked by hand: 1274 pixels of one byte; 0x40000 / 1274 = 205 whole lines = 261170 bytes.
    @Test func grayWindow() {
        let window = FujitsuUSB.Window(resolution: 150, composition: .gray)
        #expect(window.widthPixels == 1274 && window.bytesPerLine == 1274 && window.readLength() == 261_170)
        let data = window.windowData
        // Composition 2 and 8 bits; no vendor colour code or RGB pixel order (descriptor 0x28 and 0x2A, so 48
        // and 50 here); downloaded gamma kept (0x80 at 49).
        #expect(data[33] == 2 && data[34] == 8)
        #expect(Array(data[48..<51]) == [0, 0x80, 0])
        // The geometry is colour's.
        #expect(Array(data[22..<30]) == Array(FujitsuUSB.Window(resolution: 150).windowData[22..<30]))
        // The pre-read's composition byte (after the name, two resolutions and two u32s: 16 + 4 + 8 = 28).
        #expect(window.preReadData[28] == 2 && FujitsuUSB.Window(resolution: 150).preReadData[28] == 5)
    }

    @Test func limits() throws {
        // The iX100's page F0 as ScanSnap Home read it (2026-11-29), up to the paper-handling byte, then zeros.
        let head: [UInt8] = [0x06, 0xF0, 0x02, 0x00, 0x8B, 0x02, 0x58, 0x02, 0x58, 0x11, 0x02, 0x58, 0x02, 0x58, 0x00,
                             0x32, 0x00, 0x32, 0xFF, 0xFC, 0x00, 0x00, 0x14, 0x40, 0x00, 0x00, 0x52, 0xA1, 0x8F, 0x00,
                             0x00, 0x00, 0x82]
        let limits = try #require(FujitsuUSB.VitalProductData(data: head + [UInt8](repeating: 0, count: 0x90 - head.count)))
        // 0x0258 = 600, 0x0032 = 50.
        #expect(limits.basicResolution == 600 && limits.resolutions == 50...600)
        // ff: 60 to 200 (eight bits); fc: 240, 300, 320, 400, 480, 600 (the top six).
        #expect(limits.standardResolutions == [60, 75, 100, 120, 150, 160, 180, 200, 240, 300, 320, 400, 480, 600])
        // 0x1440 = 5184 and 0x52A1 = 21153 at 600 dpi: 8.64 and 35.255 in.
        #expect(limits.maximumWidth == 5184 && limits.maximumLength == 21153)
        #expect(abs(limits.maximumWidthInches - 8.64) < 0.001 && abs(limits.maximumLengthInches - 35.255) < 0.001)
        // 8f = 1000 1111: colour (bit 7), grey (bit 3), line art (bit 1). 82: a feeder (bit 7), no duplex (bit 4).
        #expect(limits.supportsColor && limits.supportsGray && limits.supportsLineArt)
        #expect(limits.hasFeeder && !limits.hasDuplex)
        #expect(FujitsuUSB.Command.inquiryLimits == [0x12, 0x01, 0xF0, 0x00, 0x90, 0x00])
        // 84 = 1000 0100: colour only (bit 2 is not grey); 90: a feeder and duplex. Tells neighbouring bits apart,
        // which the iX100's 8f and 82 cannot.
        var colourOnly = head
        colourOnly[0x1C] = 0x84
        colourOnly[0x20] = 0x90
        let other = try #require(FujitsuUSB.VitalProductData(data: colourOnly))
        #expect(other.supportsColor && !other.supportsGray && !other.supportsLineArt && other.hasFeeder && other.hasDuplex)
        // Another page, or too short to hold the paper-handling byte.
        var wrongPage = head
        wrongPage[1] = 0xF1
        #expect(FujitsuUSB.VitalProductData(data: wrongPage) == nil)
        #expect(FujitsuUSB.VitalProductData(data: Array(head.prefix(0x20))) == nil)
    }

    @Test func limitsOfTheIX500() throws {
        // The iX500's page F0 (firmware 0U00, read from a Mac on 2026-11-30), up to the paper-handling byte.
        let head: [UInt8] = [0x06, 0xF0, 0x02, 0x00, 0x8B, 0x02, 0x58, 0x02, 0x58, 0x11, 0x02, 0x58, 0x02, 0x58, 0x00,
                             0x32, 0x00, 0x32, 0xFF, 0xFC, 0x00, 0x00, 0x14, 0x68, 0x00, 0x00, 0x50, 0xE8, 0x8F, 0x00,
                             0x00, 0x00, 0x92]
        let limits = try #require(FujitsuUSB.VitalProductData(data: head + [UInt8](repeating: 0, count: 0x90 - head.count)))
        #expect(limits.basicResolution == 600 && limits.resolutions == 50...600)
        #expect(limits.standardResolutions == [60, 75, 100, 120, 150, 160, 180, 200, 240, 300, 320, 400, 480, 600])
        // 0x1468 = 5224 and 0x50E8 = 20712 at 600 dpi: 8.707 and 34.52 in.
        #expect(limits.maximumWidth == 5224 && limits.maximumLength == 20712)
        #expect(abs(limits.maximumWidthInches - 8.7067) < 0.001 && abs(limits.maximumLengthInches - 34.52) < 0.001)
        // 8f: colour, grey and line art, though ScanSnap Home scans the iX500 in colour only. 92 = 1001 0010: a
        // feeder (bit 7) and duplex (bit 4).
        #expect(limits.supportsColor && limits.supportsGray && limits.supportsLineArt)
        #expect(limits.hasFeeder && limits.hasDuplex)
    }

    @Test func cloudWaiting() {
        // The capture's hardware status before END WAITING SCAN (byte 16 = 84) and after (80).
        var status = [UInt8](repeating: 0, count: 32)
        status[3] = 0x80; status[5] = 0x01; status[6] = 0x20; status[17] = 0x80; status[18] = 0x64
        status[16] = 0x84
        #expect(FujitsuUSB.isWaitingToScan(hardwareStatus: status))
        status[16] = 0x80
        #expect(!FujitsuUSB.isWaitingToScan(hardwareStatus: status))
        #expect(!FujitsuUSB.isWaitingToScan(hardwareStatus: Array(status.prefix(16))))
        // "END WAITING SCAN" in ASCII, 16 bytes as SEND DIAGNOSTIC names are.
        #expect(FujitsuUSB.endWaitingScan == [0x45, 0x4E, 0x44, 0x20, 0x57, 0x41, 0x49, 0x54, 0x49, 0x4E, 0x47, 0x20,
                                               0x53, 0x43, 0x41, 0x4E])
        // Four 12-byte MODE SELECT data blocks: a 4-byte header of zeros, page 2C, page length 6, then 5, 0, 1 or 6
        // and five zeros (the capture's bytes).
        #expect(FujitsuUSB.cloudWaitModePages == [
            [0, 0, 0, 0, 0x2C, 0x06, 0x05, 0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0x2C, 0x06, 0x00, 0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0x2C, 0x06, 0x01, 0, 0, 0, 0, 0],
            [0, 0, 0, 0, 0x2C, 0x06, 0x06, 0, 0, 0, 0, 0],
        ])
        // Home's quit: the same page with 7.
        #expect(FujitsuUSB.resumeCloudWaitModePage == [0, 0, 0, 0, 0x2C, 0x06, 0x07, 0, 0, 0, 0, 0])
    }

    @Test func objectPositionActions() {
        // OBJECT POSITION (31) with the action in byte 1, 10-byte CDB: 1 load, 4 halt, 0 discharge.
        #expect(FujitsuUSB.Command.feed == [0x31, 0x01, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(FujitsuUSB.Command.halt == [0x31, 0x04, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(FujitsuUSB.Command.discharge == [0x31, 0x00, 0, 0, 0, 0, 0, 0, 0, 0])
    }
}

@Suite struct CommandBlockParsingTests {
    @Test func readsTheCDBBackByItsGroup() {
        // Group 0 (INQUIRY): 6 bytes; a vendor command (C2): 10 bytes, its trailing zeros included.
        #expect(FujitsuUSB.cdb(inCommandBlock: FujitsuUSB.commandBlock([0x12, 0, 0, 0, 0x60, 0])) == [0x12, 0, 0, 0, 0x60, 0])
        #expect(FujitsuUSB.cdb(inCommandBlock: FujitsuUSB.commandBlock([0xC2, 0, 0, 0, 0, 0, 0, 0, 0x20, 0]))
                == [0xC2, 0, 0, 0, 0, 0, 0, 0, 0x20, 0])
        // A 12-byte group (A0–BF) fills the block.
        #expect(FujitsuUSB.cdb(inCommandBlock: FujitsuUSB.commandBlock([0xA8] + [UInt8](repeating: 1, count: 11)))?.count == 12)
    }

    @Test func otherBytesAreNotABlock() {
        var block = FujitsuUSB.commandBlock([0x00, 0, 0, 0, 0, 0])
        #expect(FujitsuUSB.cdb(inCommandBlock: Array(block.dropLast())) == nil)
        block[0] = 0x53
        #expect(FujitsuUSB.cdb(inCommandBlock: block) == nil)
    }
}
