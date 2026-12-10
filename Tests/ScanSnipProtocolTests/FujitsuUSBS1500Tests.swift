import Testing
@testable import ScanSnipProtocol

/// The expected bytes are copied from the S1500 command transcripts in holgerkrupp/Scan (MIT, commit f3ea75a,
/// `ScanTests/Fixtures/s1500-*.transcript`), recorded from its S1500 driver; not from a scanner of ours.
@Suite struct FujitsuUSBS1500Tests {
    private func hex(_ text: String) -> [UInt8] {
        text.split(separator: " ").map { UInt8($0, radix: 16)! }
    }

    /// `s1500-duplex-color-300-autocrop`: both sides, colour, 300 dpi.
    @Test func duplexColorWindowIsTheTranscripts() {
        let window = FujitsuUSB.Window(resolution: 300)
        let expected = hex("00 00 00 00 00 00 00 40 00 00 01 2c 01 2c 00 00 00 00 00 00 00 00 00 00 27 d8 00 00 41 a0 00 00 "
            + "00 05 08 00 00 00 00 00 00 00 00 00 00 00 00 00 c1 80 01 00 00 00 00 00 00 00 00 00 00 c0 00 00 "
            + "27 d9 00 00 41 a2 00 00 80 00 01 2c 01 2c 00 00 00 00 00 00 00 00 00 00 27 d8 00 00 41 a0 00 00 "
            + "00 05 08 00 00 00 00 00 00 00 00 00 00 00 00 00 c1 80 01 00 00 00 00 00 00 00 00 00 00 00 00 00 "
            + "00 00 00 00 00 00 00 00")
        #expect(FujitsuUSB.S1500.windowData(window, sides: [.front, .back]) == expected)
    }

    /// `s1500-front-gray-300`: the front, grey from the scanner, 300 dpi; no colour order at 0x28 to 0x2B.
    @Test func frontGrayWindowIsTheTranscripts() {
        let window = FujitsuUSB.Window(resolution: 300, composition: .gray)
        let expected = hex("00 00 00 00 00 00 00 40 00 00 01 2c 01 2c 00 00 00 00 00 00 00 00 00 00 27 d8 00 00 41 a0 00 00 "
            + "00 02 08 00 00 00 00 00 00 00 00 00 00 00 00 00 00 80 00 00 00 00 00 00 00 00 00 00 00 c0 00 00 "
            + "27 d9 00 00 41 a2 00 00")
        #expect(FujitsuUSB.S1500.windowData(window, sides: [.front]) == expected)
        // The layout is for colour only.
        #expect(FujitsuUSB.S1500.windowData(window, sides: [.front], layout: .planes) == expected)
    }

    /// `s1500-back-color-200-two-sheets`: the back alone keeps the paper size.
    @Test func backAloneWindowIsTheTranscripts() {
        let window = FujitsuUSB.Window(resolution: 200)
        let expected = hex("00 00 00 00 00 00 00 40 80 00 00 c8 00 c8 00 00 00 00 00 00 00 00 00 00 27 d8 00 00 41 a0 00 00 "
            + "00 05 08 00 00 00 00 00 00 00 00 00 00 00 00 00 c1 80 01 00 00 00 00 00 00 00 00 00 00 c0 00 00 "
            + "27 d9 00 00 41 a2 00 00")
        #expect(FujitsuUSB.S1500.windowData(window, sides: [.back]) == expected)
    }

    /// SANE's scanning orders: "dot" (1) with RGB (0) or BGR (5) at 0x2B, "line" (0).
    @Test func colorLayoutsSetTheScanningOrder() {
        let window = FujitsuUSB.Window(resolution: 300)
        let bgr = FujitsuUSB.S1500.windowData(window, sides: [.front, .back], layout: .bgrPixels)
        #expect(bgr[8 + 0x2A] == 1 && bgr[8 + 0x2B] == 5 && bgr[72 + 0x2A] == 1 && bgr[72 + 0x2B] == 5)
        let planes = FujitsuUSB.S1500.windowData(window, sides: [.front], layout: .planes)
        #expect(planes[8 + 0x2A] == 0 && planes[8 + 0x2B] == 0)
        #expect(FujitsuUSB.S1500.ColorLayout.allCases == [.rgbPixels, .bgrPixels, .planes])
    }

    @Test func colorLayoutsGiveRGBPixels() {
        // Two pixels, (1, 2, 3) and (4, 5, 6), in each layout.
        #expect(FujitsuUSB.S1500.ColorLayout.rgbPixels.rgbPixels([1, 2, 3, 4, 5, 6], width: 2) == [1, 2, 3, 4, 5, 6])
        #expect(FujitsuUSB.S1500.ColorLayout.bgrPixels.rgbPixels([3, 2, 1, 6, 5, 4], width: 2) == [1, 2, 3, 4, 5, 6])
        // Two lines of planes: R R G G B B.
        #expect(FujitsuUSB.S1500.ColorLayout.planes.rgbPixels([1, 4, 2, 5, 3, 6, 7, 10, 8, 11, 9, 12], width: 2)
            == [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])
    }

    @Test func gammaIsTheTranscripts() {
        let gamma = FujitsuUSB.S1500.gamma
        #expect(gamma.count == 0x040A)
        #expect(Array(gamma.prefix(10)) == hex("00 00 10 00 04 00 01 00 00 00"))
        // The first 32 entries and the last 8, as sent.
        #expect(Array(gamma[10..<42]) == hex("00 00 00 00 00 00 01 01 01 01 02 02 02 02 03 03 03 03 04 04 04 04 05 05 "
            + "05 05 06 06 06 06 07 07"))
        #expect(Array(gamma.suffix(8)) == hex("fd fd fe fe fe fe ff ff"))
        #expect(FujitsuUSB.Command.sendGamma(length: gamma.count) == hex("2a 00 83 00 00 00 00 04 0a 00"))
    }

    @Test func modePagesAreTheTranscripts() {
        #expect(FujitsuUSB.S1500.modePages == [
            hex("00 00 00 00 3c 06 00 80 00 00 00 00"),
            hex("00 00 00 00 38 06 00 00 00 00 00 00"),
            hex("00 00 00 00 39 08 00 00 00 00 00 00 00 00"),
            hex("00 00 00 00 3a 06 80 c0 00 00 00 00"),
        ])
        #expect(FujitsuUSB.Command.modeSelect(length: 12) == hex("15 10 00 00 0c 00"))
        #expect(FujitsuUSB.S1500.optionalModePages == [0x39, 0x3A])
    }

    @Test func scanAndReadCommandsAreTheTranscripts() {
        let both = FujitsuUSB.S1500.scan([.front, .back])
        #expect(both.cdb == hex("1b 00 00 00 02 00") && both.data == hex("00 80"))
        let back = FujitsuUSB.S1500.scan([.back])
        #expect(back.cdb == hex("1b 00 00 00 01 00") && back.data == hex("80"))
        #expect(FujitsuUSB.S1500.readPixelSize(side: .front) == hex("28 00 80 00 00 00 00 00 20 00"))
        #expect(FujitsuUSB.S1500.readPixelSize(side: .back) == hex("28 00 80 00 00 80 00 00 20 00"))
        #expect(FujitsuUSB.S1500.readImageControl(side: .front, length: 30600) == hex("f1 10 00 00 00 00 00 77 88 00"))
        #expect(FujitsuUSB.S1500.readImageControl(side: .back, length: 30600) == hex("f1 10 80 00 00 00 00 77 88 00"))
        #expect(FujitsuUSB.Command.readImage(side: .back, length: 30600) == hex("28 00 00 00 00 80 00 77 88 00"))
        #expect(FujitsuUSB.S1500.hardwareStatus == hex("c2 00 00 00 00 00 00 00 0c 00"))
    }

    /// Whole lines in 32 KiB, up to what is left: 300 dpi colour 2550 × 3 = 7650 bytes, 4 lines (30600, 0x7788);
    /// 200 dpi colour 1700 × 3 = 5100, 6 lines (30600) then the 10200 left of 8 lines (0x27D8); 300 dpi grey's 8 lines
    /// in one read (20400, 0x4FB0). All as the transcripts read.
    @Test func readsAreWholeLinesUnder32KiB() {
        #expect(FujitsuUSB.Window(resolution: 300).bytesPerLine == 7650)
        #expect(FujitsuUSB.S1500.readLength(bytesPerLine: 7650, remaining: 8 * 7650) == 30600)
        #expect(FujitsuUSB.S1500.readLength(bytesPerLine: 5100, remaining: 8 * 5100) == 30600)
        #expect(FujitsuUSB.S1500.readLength(bytesPerLine: 5100, remaining: 2 * 5100) == 10200)
        #expect(FujitsuUSB.S1500.readLength(bytesPerLine: 2550, remaining: 8 * 2550) == 20400)
        #expect(FujitsuUSB.S1500.readLength(bytesPerLine: 2550, remaining: 100 * 2550) == 30600)
        // A line longer than a read: the 32 KiB; nothing left: one byte.
        #expect(FujitsuUSB.S1500.readLength(bytesPerLine: 40000, remaining: 80000) == 32768)
        #expect(FujitsuUSB.S1500.readLength(bytesPerLine: 7650, remaining: 0) == 1)
    }

    @Test func modelsMatchTheirInquiryNames() {
        #expect(ScanSnapModel.matching(inquiryProduct: "ScanSnap S1500") == .s1500)
        #expect(ScanSnapModel.matching(inquiryProduct: "ScanSnap S1500M") == .s1500)
        #expect(ScanSnapModel.matching(inquiryProduct: "ScanSnap S510M") == .s510)
        #expect(ScanSnapModel.matching(inquiryProduct: "ScanSnap S500") == .s500)
        #expect(ScanSnapModel.matching(inquiryProduct: "ScanSnap iX500") == .iX500)
        #expect(ScanSnapModel.matching(inquiryProduct: "ScanSnap iX500 EE?") == .iX500EE)
        #expect(ScanSnapModel.matching(inquiryProduct: "fi-7160") == nil)
        for model in [ScanSnapModel.s1500, .s510, .s500] {
            #expect(model.usbSequence == .s1500 && !model.isCheckedOnHardware && model.untestedWarning != nil)
            #expect(model.duplex && model.wiFi == nil && model.supportsUSB)
        }
        #expect(ScanSnapModel.matching(usbVendorID: 0x04C5, productID: 0x11A2) == .s1500)
        #expect(ScanSnapModel.matching(usbVendorID: 0x04C5, productID: 0x116F) == .s510)
        #expect(ScanSnapModel.matching(usbVendorID: 0x04C5, productID: 0x1135) == .s500)
    }
}
