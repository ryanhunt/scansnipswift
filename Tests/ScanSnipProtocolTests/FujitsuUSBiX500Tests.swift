import Testing
@testable import ScanSnipProtocol

/// The expected bytes are ScanSnap Home's, copied from USB captures of an iX500 (firmware 0U00, 2026-11-29).
@Suite struct FujitsuUSBiX500Tests {
    private func hex(_ text: String) -> [UInt8] {
        text.split(separator: " ").map { UInt8($0, radix: 16)! }
    }

    @Test func windowAt600DPIIsHomes() {
        let window = FujitsuUSB.DuplexJPEGWindow(resolution: 600)
        #expect(window.quality == .standard)
        // 5224 pixels (the limits page's widest) and 8913 lines; in 1/1200 in 0x28D0 and 0x45A2.
        #expect(window.widthPixels == 5224 && window.maximumLines == 8913)
        let front = "00 00 02 58 02 58 00 00 00 00 00 00 00 00 00 00 28 d0 00 00 45 a2 00 00 00 05 08 00 00 00 00 00 "
            + "81 05 00 00 00 00 00 00 c1 80 01 05 00 00 00 00 00 00 00 00 00 c0 00 00 28 d0 00 00 45 a2 00 00"
        let back = "80 00 02 58 02 58 00 00 00 00 00 00 00 00 00 00 28 d0 00 00 45 a2 00 00 00 05 08 00 00 00 00 00 "
            + "81 05 00 00 00 00 00 00 c1 80 01 05 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00"
        #expect(window.windowData == hex("00 00 00 00 00 00 00 40 " + front + " " + back))
        #expect(window.preReadData == Array("SET PRE READMODE".utf8)
            + hex("02 58 02 58 00 00 29 7c 00 00 43 32 05 00 00 00"))
    }

    @Test func windowAt150DPIIsHomes() {
        let window = FujitsuUSB.DuplexJPEGWindow(resolution: 150)
        #expect(window.quality == .fine)
        // 5224 / 4 = 1306, down to 1304 (a multiple of 8), 0x28C0 in 1/1200 in; 2228 lines, 0x45A0.
        #expect(window.widthPixels == 1304 && window.maximumLines == 2228)
        let data = window.windowData
        #expect(data.count == 8 + 64 + 64)
        #expect(Array(data[8..<44]) == hex("00 00 00 96 00 96 00 00 00 00 00 00 00 00 00 00 28 c0 00 00 45 a0 00 00 "
            + "00 05 08 00 00 00 00 00 81 07 00 00"))
        #expect(Array(data[8 + 0x35..<8 + 0x3E]) == hex("c0 00 00 28 c0 00 00 45 a0"))
        #expect(data[72] == 0x80 && data[72 + 0x21] == 7 && data[72 + 0x35] == 0)
        #expect(window.preReadData == Array("SET PRE READMODE".utf8)
            + hex("00 96 00 96 00 00 29 7c 00 00 43 32 05 00 00 00"))
    }

    /// Not from a capture: 863 mm, 0x9F44 in 1/1200 in, as the Wi-Fi long page; the rest as a normal window.
    @Test func longPageWindowIs863Millimetres() {
        let long600 = FujitsuUSB.DuplexJPEGWindow(resolution: 600, longPage: true)
        // 40772 / 2 = 20386 lines, back to 40772 = 0x9F44.
        #expect(long600.maximumLines == 20386)
        #expect(Array(long600.windowData[8 + 0x12..<8 + 0x16]) == hex("00 00 9f 44"))
        #expect(Array(long600.windowData[8 + 0x3A..<8 + 0x3E]) == hex("00 00 9f 44"))
        #expect(Array(long600.windowData[72 + 0x12..<72 + 0x16]) == hex("00 00 9f 44"))
        // 40772 / 8 = 5096.5, down to 5096 lines, so 40768 = 0x9F40.
        let long150 = FujitsuUSB.DuplexJPEGWindow(resolution: 150, longPage: true)
        #expect(long150.maximumLines == 5096)
        #expect(Array(long150.windowData[8 + 0x12..<8 + 0x16]) == hex("00 00 9f 40"))
        // Only the length changes; the pre-read setup stays Home's fixed paper size.
        let normal = FujitsuUSB.DuplexJPEGWindow(resolution: 150)
        #expect(long150.preReadData == normal.preReadData)
        #expect(Array(long150.windowData[8..<8 + 0x12]) == Array(normal.windowData[8..<8 + 0x12]))
    }

    @Test func jpegTablesAreHomes() {
        let header = hex("00 00 00 00 00 40 00 40 00 00")
        let fine = FujitsuUSB.DuplexJPEGWindow(resolution: 150).jpegTablesData
        #expect(fine.count == 138 && Array(fine.prefix(10)) == header)
        #expect(Array(fine[10..<56]) == [UInt8](repeating: 2, count: 36) + hex("03 03 02 02 03 02 02 02 03 04"))
        // The second table starts at 10 + 64 = 74.
        #expect(Array(fine[74..<88]) == hex("02 02 02 02 02 02 02 02 02 02 03 02 02 02") && fine[137] == 3)
        let standard = FujitsuUSB.DuplexJPEGWindow(resolution: 600).jpegTablesData
        #expect(Array(standard[10..<26]) == hex("04 03 03 04 03 03 04 04 03 04 05 05 04 05 07 0c"))
        #expect(Array(standard[74..<88]) == hex("05 05 05 07 06 07 0e 07 07 0e 1d 13 10 13") && standard[137] == 0x1D)
        // The quality can be chosen apart from the resolution.
        #expect(FujitsuUSB.DuplexJPEGWindow(resolution: 600, quality: .fine).windowData[8 + 0x21] == 7)
    }

    @Test func modePagesAreHomes() {
        #expect(FujitsuUSB.DuplexJPEGWindow.modePages == [
            hex("00 00 00 00 3c 06 00 80 00 c0 00 00"),
            hex("00 00 00 00 3a 06 c0 00 00 00 80 00"),
            hex("00 00 00 00 38 06 d0 00 00 00 00 00"),
            hex("00 00 00 00 39 08 88 00 00 00 00 00 00 00"),
            hex("00 00 00 00 34 06 00 00 00 00 00 00"),
            hex("00 00 00 00 35 06 01 81 00 00 00 00"),
        ])
    }

    /// Page `3C` with automatic width, automatic length, deskew and overscan off (SANE's offsets, from the page code);
    /// the other five pages are Home's.
    @Test func croppingModePages() {
        let cropping = FujitsuUSB.DuplexJPEGWindow.croppingModePages
        #expect(cropping[0] == hex("00 00 00 00 3c 06 80 80 80 80 00 00"))
        #expect(Array(cropping.dropFirst()) == Array(FujitsuUSB.DuplexJPEGWindow.modePages.dropFirst()))
        #expect(FujitsuUSB.DuplexJPEGWindow(resolution: 300, cropsToPaper: true).modePagesToSend == cropping)
        #expect(FujitsuUSB.DuplexJPEGWindow(resolution: 300).modePagesToSend == FujitsuUSB.DuplexJPEGWindow.modePages)
        // Automatic width with overscan on hung an iX1500: wherever width is on, overscan (byte 5 bits 7-6, at 9 here)
        // must be off (10).
        for pages in [cropping, FujitsuUSB.DuplexJPEGWindow.modePages] {
            let auto = pages[0]
            #expect(auto[4] == 0x3C)
            if auto[6] & 0x80 != 0 { #expect(auto[9] >> 6 == 0b10) }
        }
    }

    /// Seen on hardware: the iX1500 (2026-12-09) and the iX500 (2026-12-13); the models only driven from public
    /// information (the iX500 EE, the iX1600) and the iX100 are sent Home's pages.
    @Test func onlyTheCheckedModelsCropOverUSB() {
        #expect(ScanSnapModel.iX1500.cropsToPaperOverUSB)
        #expect(ScanSnapModel.iX500.cropsToPaperOverUSB)
        #expect(!ScanSnapModel.iX100.cropsToPaperOverUSB)
        #expect(!ScanSnapModel.iX500EE.cropsToPaperOverUSB)
        #expect(!ScanSnapModel.iX1600.cropsToPaperOverUSB)
    }

    @Test func commands() {
        #expect(FujitsuUSB.Command.readImage(side: .back, length: 0x10000) == hex("28 00 00 00 00 80 01 00 00 00"))
        #expect(FujitsuUSB.Command.readImage(side: .front, length: 0xFFEE) == hex("28 00 00 00 00 00 00 ff ee 00"))
        #expect(FujitsuUSB.Command.readPageSize == hex("28 00 80 00 00 00 00 00 10 00"))
        #expect(FujitsuUSB.Command.sendJPEGTables(length: 138) == hex("2a 00 88 00 00 00 00 00 8a 00"))
        #expect(FujitsuUSB.Command.scanBothSides == hex("1b 00 00 00 02 00"))
    }

    @Test func pageSize() throws {
        let size = try #require(FujitsuUSB.PageSize(data: hex("00 00 14 68 00 00 22 d0 00 00 14 68 00 00 0b 20")))
        // 0x1468 = 5224, 0x22D0 = 8912, 0x0B20 = 2848.
        #expect(size.windowWidth == 5224 && size.windowLines == 8912 && size.width == 5224 && size.lines == 2848)
        #expect(FujitsuUSB.PageSize(data: hex("00 00 14 68 00 00 22 d0")) == nil)
    }

    /// The start of the iX500's front JPEG at 600 dpi: SOI, a DQT segment (shortened to one 64-byte table here, so
    /// its length is 0x43), DRI, then SOF0 with height 0x22D0 and width 0x1468.
    private var jpegHead: [UInt8] {
        hex("ff d8 ff db 00 43 00") + [UInt8](repeating: 5, count: 64) + hex("ff dd 00 04 02 8d")
            + hex("ff c0 00 11 08 22 d0 14 68 03 01 11 00 02 11 01 03 11 01") + hex("ff da 00 0c")
    }

    @Test func jpegHeightIsSetToThePagesLines() throws {
        #expect(FujitsuUSB.jpegSize(jpegHead)! == (width: 5224, height: 8912))
        let fixed = try #require(FujitsuUSB.settingJPEGHeight(jpegHead, to: 2848))
        #expect(FujitsuUSB.jpegSize(fixed)! == (width: 5224, height: 2848))
        // Only the two height bytes change: SOF0 starts at 2 + 4 + 0x43 + 6 = 77, its height at 82 and 83.
        #expect(Array(fixed[82..<84]) == [0x0B, 0x20])
        var others = fixed
        others[82] = 0x22
        others[83] = 0xD0
        #expect(others == jpegHead)
    }

    @Test func aJPEGWithoutAFrameHeaderIsLeftAlone() {
        // Scan data before any frame header, not a JPEG, or a segment cut short.
        #expect(FujitsuUSB.settingJPEGHeight(hex("ff d8 ff da 00 0c 01 02"), to: 10) == nil)
        #expect(FujitsuUSB.jpegSize(hex("00 01 02 03 04")) == nil)
        #expect(FujitsuUSB.jpegSize(Array(jpegHead.prefix(80))) == nil)
        // A Huffman table (C4) is not a frame header, though its marker is in the range.
        #expect(FujitsuUSB.jpegSize(hex("ff d8 ff c4 00 05 00 00 00 ff c0 00 11 08 00 10 00 20 03"))! == (width: 32, height: 16))
        #expect(FujitsuUSB.settingJPEGHeight(jpegHead, to: 0x10000) == nil)
    }

    /// The iX500 over Wi-Fi at 600 dpi (2026-12-12): the information read after a 2768-line slip, and a JPEG with the
    /// whole window's height. 0x2268 = 8808, 0x0AD0 = 2768.
    @Test func cuttingASheetToItsLines() throws {
        let info = try #require(FujitsuUSB.PageSize(data: hex(
            "00 00 14 68 00 00 22 68 00 00 14 68 00 00 0a d0 00 00 02 58 02 58 00 00 14 68 00 00 0a d4 00 00")))
        #expect(info.windowLines == 8808 && info.lines == 2768)
        var window = jpegHead
        window[82] = 0x22
        window[83] = 0x68
        let cut = FujitsuUSB.cutting(window, to: info.lines)
        #expect(FujitsuUSB.jpegSize(cut)! == (width: 5224, height: 2768))
        #expect(Array(cut[82..<84]) == [0x0A, 0xD0])
    }

    /// Never lengthens a JPEG, and leaves one with no lines or no frame header as it came.
    @Test func cuttingNeverLengthensAJPEG() {
        let short = FujitsuUSB.settingJPEGHeight(jpegHead, to: 1424)!
        #expect(FujitsuUSB.cutting(short, to: 1424) == short)
        #expect(FujitsuUSB.cutting(short, to: 2768) == short)
        #expect(FujitsuUSB.cutting(jpegHead, to: 0) == jpegHead)
        #expect(FujitsuUSB.cutting(hex("ff d8 ff d9"), to: 100) == hex("ff d8 ff d9"))
    }
}
