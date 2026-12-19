/// The iX500's USB scan: both sides at once, each as a JPEG the scanner compresses itself. Pure values and
/// functions, no I/O.
///
/// Every byte here is what ScanSnap Home for Windows sent an iX500 (firmware 0U00) in USB captures of a duplex
/// colour scan at 600 dpi and a grey front-only scan at 150 dpi (2026-11-29): Home scans colour and both sides
/// either way and makes grey and single sides on the computer. The read sequence agrees with holgerkrupp/Scan's
/// iX500 transcripts (`ix500-duplex-color-300-buffer.transcript`, commit 413a7e5), taken as facts only.
extension FujitsuUSB {
    /// A side of the sheet, as SET WINDOW's window identifier and the READ command's byte 5 carry it.
    public enum Side: UInt8, Sendable, Hashable, CaseIterable {
        case front = 0x00
        case back = 0x80
    }

    /// The scan set up for both sides in JPEG: the data of each setup command, in the order Home sends them.
    public struct DuplexJPEGWindow: Sendable, Equatable {
        /// The JPEG quantisation tables, with SET WINDOW's compression argument that goes with them. Home sent
        /// `fine` at 150 dpi and `standard` at 600 dpi; what it sends at 200 and 300 dpi was not captured.
        public enum Quality: Sendable, Equatable {
            /// Quantisers mostly 2 and 3; compression argument 7.
            case fine
            /// Quantisers 3 to 0x24 (luma) and 5 to 0x1D (chroma); compression argument 5.
            case standard
        }

        /// The widest window, in pixels at 600 dpi: the limits page's maximum width (`VitalProductData`).
        static let maximumWidth600 = 5224
        /// The longest window Home asks for, in 1/1200 in (about 14.86 in).
        static let maximumLength1200 = 17826
        /// The long-page window, 863 mm (33.98 in) in 1/1200 in: PFU's documented limit, the length the Wi-Fi scan
        /// asks for (`VENS.PageSize.longPage`). Home's own bytes for a long page over USB have not been captured.
        static let longPageLength1200 = 0x9F44
        /// The paper size in the pre-read setup, in 1/1200 in, the same at every resolution (8.85 × 14.34 in).
        static let preReadWidth1200: UInt32 = 0x297C
        static let preReadLength1200: UInt32 = 0x4332

        /// Dots per inch, the same across and along the page.
        public let resolution: Int
        public let quality: Quality
        /// A window up to 863 mm long instead of 14.86 in, for a long page (the Scan button held). The scanner
        /// still ends each side at the sheet's real length.
        public let longPage: Bool
        /// Whether the scanner crops each side to the paper (`croppingModePages`) instead of sending the whole
        /// window's width (`modePages`, Home's). Off by default here, as Home sends it; `USBScanner` turns it on for
        /// models with `ScanSnapModel.cropsToPaperOverUSB`.
        public let cropsToPaper: Bool

        /// `quality` defaults to `fine` up to 300 dpi and `standard` at 600 dpi.
        public init(resolution: Int, quality: Quality? = nil, longPage: Bool = false, cropsToPaper: Bool = false) {
            precondition([150, 200, 300, 600].contains(resolution), "Resolution is 150, 200, 300 or 600")
            self.resolution = resolution
            self.quality = quality ?? (resolution >= 600 ? .standard : .fine)
            self.longPage = longPage
            self.cropsToPaper = cropsToPaper
        }

        /// Pixels across: the widest window at this resolution, rounded down to a multiple of 8 (5224 at 600 dpi,
        /// 1304 at 150).
        public var widthPixels: Int { (Self.maximumWidth600 * resolution / 600) & ~7 }
        /// The most lines a side can have: 8913 at 600 dpi, 2228 at 150; for a long page 20386 at 600 dpi, 5096 at 150.
        public var maximumLines: Int { (longPage ? Self.longPageLength1200 : Self.maximumLength1200) * resolution / 1200 }
        var width1200: Int { widthPixels * 1200 / resolution }
        var length1200: Int { maximumLines * 1200 / resolution }

        /// The 32 bytes of SEND DIAGNOSTIC "SET PRE READMODE": the name, the resolution twice (u16), a fixed
        /// paper size (u32 width and length, 1/1200 in), colour (5), zeros.
        public var preReadData: [UInt8] {
            var data = Array("SET PRE READMODE".utf8) + VENS.bigEndian(UInt16(resolution)) + VENS.bigEndian(UInt16(resolution))
            data += VENS.bigEndian(Self.preReadWidth1200) + VENS.bigEndian(Self.preReadLength1200) + [Composition.color.rawValue]
            return data + [UInt8](repeating: 0, count: 32 - data.count)
        }

        /// The MODE SELECT data sent before SET WINDOW, in Home's order: pages `3C`, `3A`, `38`, `39`, `34`, `35`.
        /// What each byte means is not known; page `3C` byte 1 `80` turns automatic page length on, as on the
        /// iX100.
        public static let modePages: [[UInt8]] = [
            Window.modePage(0x3C, [0, 0x80, 0, 0xC0, 0, 0]),
            Window.modePage(0x3A, [0xC0, 0, 0, 0, 0x80, 0]),
            Window.modePage(0x38, [0xD0, 0, 0, 0, 0, 0]),
            Window.modePage(0x39, [0x88, 0, 0, 0, 0, 0, 0, 0]),
            Window.modePage(0x34, [0, 0, 0, 0, 0, 0]),
            Window.modePage(0x35, [0x01, 0x81, 0, 0, 0, 0]),
        ]

        /// Home's pages with page `3C` asking the scanner to crop each side to the paper: automatic width (byte 2
        /// bit 7), automatic length (byte 3 bit 7), deskew (byte 4 bit 7) and overscan off (byte 5 bits 7-6 `10`;
        /// Home's `11` is on). Offsets count from the page code, as SANE's `fujitsu-scsi.h` names these fields (facts
        /// only; its automatic-length bit is the one Home sets). On an iX1500 (firmware AB00, 2026-12-09) the
        /// page size read then gave the sheet's width (1736 and 1696 of a 2608-pixel window at 300 dpi) and each JPEG
        /// came back that wide, with no backing beside the paper, twice. **Automatic width with overscan left on
        /// hung the scanner**: the first READ timed out after 33 s and every command after it failed until the
        /// scanner was turned off and on. Never send one without the other. At 600 dpi the iX1500 cut only the length:
        /// the page size read gave the window's width (5224 pixels) twice, where 300 dpi on the same sheet cropped it
        /// (2026-12-12). The iX500 (firmware 0U00, 2026-12-13) took the same pages at 150, 300 and 600 dpi and cropped
        /// the width at all three (2434 of 5224 pixels at 600 dpi).
        public static let croppingModePages: [[UInt8]] =
            [Window.modePage(0x3C, [0x80, 0x80, 0x80, 0x80, 0, 0])] + modePages.dropFirst()

        /// The MODE SELECT data this window sends: `croppingModePages` or `modePages`.
        public var modePagesToSend: [[UInt8]] { cropsToPaper ? Self.croppingModePages : Self.modePages }

        /// SET WINDOW's data: an 8-byte header (descriptor length 64 at byte 7), then a 64-byte descriptor for each
        /// side, identifier 0 and then 0x80. Each has the resolution at 2 and 4, the width at 0x0E and the length
        /// at 0x12 (1/1200 in), colour (5) at 0x19, 8 bits at 0x1A, JPEG (0x81) at 0x20 with the quality's
        /// argument at 0x21, then `C1 80 01 05` at 0x28. The front's alone has a custom paper size: 0xC0 at 0x35,
        /// the width and length again at 0x36 and 0x3A.
        public var windowData: [UInt8] {
            func descriptor(_ side: Side) -> [UInt8] {
                var bytes = [UInt8](repeating: 0, count: 64)
                func put(_ value: [UInt8], at offset: Int) {
                    bytes.replaceSubrange(offset..<offset + value.count, with: value)
                }
                bytes[0] = side.rawValue
                put(VENS.bigEndian(UInt16(resolution)), at: 0x02)
                put(VENS.bigEndian(UInt16(resolution)), at: 0x04)
                put(VENS.bigEndian(UInt32(width1200)), at: 0x0E)
                put(VENS.bigEndian(UInt32(length1200)), at: 0x12)
                bytes[0x19] = Composition.color.rawValue
                bytes[0x1A] = 8
                bytes[0x20] = 0x81
                bytes[0x21] = quality == .fine ? 7 : 5
                put([0xC1, 0x80, 0x01, 0x05], at: 0x28)
                if side == .front {
                    bytes[0x35] = 0xC0
                    put(VENS.bigEndian(UInt32(width1200)), at: 0x36)
                    put(VENS.bigEndian(UInt32(length1200)), at: 0x3A)
                }
                return bytes
            }
            return [0, 0, 0, 0, 0, 0, 0, 64] + descriptor(.front) + descriptor(.back)
        }

        /// SEND's data for the JPEG tables (data type 0x88): a 10-byte header, `00 00 00 00 00 40 00 40 00 00`
        /// (two tables of 0x40 bytes), then two 64-byte quantisation tables in zigzag order. The scanner puts them
        /// in each JPEG it sends, the second as table 0.
        public var jpegTablesData: [UInt8] {
            [0, 0, 0, 0, 0, 0x40, 0, 0x40, 0, 0] + (quality == .fine ? Self.fineTables : Self.standardTables)
        }

        static let fineTables: [UInt8] = [UInt8](repeating: 2, count: 36) + [
            3, 3, 2, 2, 3, 2, 2, 2, 3, 4, 3, 3, 3, 3, 4, 4, 4, 2, 3, 4, 4, 4, 4, 4, 3, 4, 4, 3,
        ] + [UInt8](repeating: 2, count: 10) + [3, 2, 2, 2] + [UInt8](repeating: 3, count: 50)

        static let standardTables: [UInt8] = [
            0x04, 0x03, 0x03, 0x04, 0x03, 0x03, 0x04, 0x04, 0x03, 0x04, 0x05, 0x05, 0x04, 0x05, 0x07, 0x0C,
            0x07, 0x07, 0x06, 0x06, 0x07, 0x0E, 0x0A, 0x0B, 0x08, 0x0C, 0x11, 0x0F, 0x12, 0x12, 0x11, 0x0F,
            0x10, 0x10, 0x13, 0x15, 0x1B, 0x17, 0x13, 0x14, 0x1A, 0x14, 0x10, 0x10, 0x18, 0x20, 0x18, 0x1A,
            0x1C, 0x1D, 0x1E, 0x1F, 0x1E, 0x12, 0x17, 0x21, 0x24, 0x21, 0x1E, 0x24, 0x1B, 0x1E, 0x1E, 0x1D,
            0x05, 0x05, 0x05, 0x07, 0x06, 0x07, 0x0E, 0x07, 0x07, 0x0E, 0x1D, 0x13, 0x10, 0x13,
        ] + [UInt8](repeating: 0x1D, count: 50)
    }

    /// The answer to `Command.readPageSize`: the window's width and length in pixels, then the width and the
    /// length the sheet really had (big-endian u32s). At 600 dpi a 4.75 in sheet gave 5224 × 8912, then
    /// 5224 × 2848.
    public struct PageSize: Sendable, Equatable {
        public let windowWidth: Int
        public let windowLines: Int
        public let width: Int
        public let lines: Int

        public init?(data: [UInt8]) {
            guard data.count >= 16 else { return nil }
            windowWidth = Int(VENS.readUInt32(data, at: 0))
            windowLines = Int(VENS.readUInt32(data, at: 4))
            width = Int(VENS.readUInt32(data, at: 8))
            lines = Int(VENS.readUInt32(data, at: 12))
        }
    }

    /// The width and height in a JPEG's start-of-frame segment, or nil if there is none before the scan data.
    public static func jpegSize(_ jpeg: [UInt8]) -> (width: Int, height: Int)? {
        guard let offset = startOfFrame(jpeg) else { return nil }
        return (Int(jpeg[offset + 7]) << 8 | Int(jpeg[offset + 8]), Int(jpeg[offset + 5]) << 8 | Int(jpeg[offset + 6]))
    }

    /// `jpeg` with the height in its start-of-frame segment set to `lines`. The iX500's JPEGs give the window's
    /// length there (`PageSize.windowLines`), longer than the sheet, so a decoder would add grey lines below it.
    /// Nil if there is no start-of-frame segment or `lines` does not fit in 16 bits.
    public static func settingJPEGHeight(_ jpeg: [UInt8], to lines: Int) -> [UInt8]? {
        guard let offset = startOfFrame(jpeg), lines > 0, lines <= 0xFFFF else { return nil }
        var result = jpeg
        result[offset + 5] = UInt8(lines >> 8)
        result[offset + 6] = UInt8(lines & 0xFF)
        return result
    }

    /// `jpeg` cut to the sheet's `lines` when its frame header says it is longer: the iX500's 600 dpi JPEG over Wi-Fi
    /// has the whole window's height, grey below the sheet (5224 × 8808 for a 2768-line slip, 2026-12-12), and the iX1500's
    /// long page the same. A JPEG already as short as the sheet (the iX500 at 300 dpi) is returned as it came, and
    /// so is one with no frame header or with `lines` of 0: this never lengthens a JPEG.
    public static func cutting(_ jpeg: [UInt8], to lines: Int) -> [UInt8] {
        guard lines > 0, let height = jpegSize(jpeg)?.height, height > lines,
              let cut = settingJPEGHeight(jpeg, to: lines) else { return jpeg }
        return cut
    }

    /// Where the start-of-frame marker (`FF C0` to `FF CF`, except `C4`, `C8` and `CC`) is, walking the segments
    /// from the start-of-image marker; nil if the scan data starts first or a segment runs past the end.
    static func startOfFrame(_ jpeg: [UInt8]) -> Int? {
        guard jpeg.count >= 4, jpeg[0] == 0xFF, jpeg[1] == 0xD8 else { return nil }
        var offset = 2
        while offset + 4 <= jpeg.count, jpeg[offset] == 0xFF {
            let marker = jpeg[offset + 1]
            if marker == 0xDA || marker == 0xD9 { return nil }
            let length = Int(jpeg[offset + 2]) << 8 | Int(jpeg[offset + 3])
            if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker) {
                return offset + 9 <= jpeg.count ? offset : nil
            }
            offset += 2 + length
        }
        return nil
    }
}

extension FujitsuUSB.Command {
    /// SCAN with the two-byte window list `[0, 0x80]` (front and back) as its data.
    public static let scanBothSides: [UInt8] = [0x1B, 0, 0, 0, 2, 0]

    /// READ of one side's image data (data type 0, the side at byte 5), at most `length` bytes.
    public static func readImage(side: FujitsuUSB.Side, length: Int) -> [UInt8] {
        var cdb = readImage(length: length)
        cdb[5] = side.rawValue
        return cdb
    }

    /// READ of the page's size (data type 0x80), 16 bytes back on the iX500 (`PageSize`).
    public static let readPageSize: [UInt8] = [0x28, 0, 0x80, 0, 0, 0, 0, 0, 0x10, 0]

    /// SEND of the JPEG quantisation tables (data type 0x88), `length` bytes of data.
    public static func sendJPEGTables(length: Int) -> [UInt8] {
        var cdb = sendGamma(length: length)
        cdb[2] = 0x88
        return cdb
    }
}
