extension VENS {
    /// SCSI command blocks the iX500 accepts on the Wi-Fi scan channel. This is a vendor set of its own,
    /// not the one used over USB: the Wi-Fi firmware rejects SET WINDOW, OBJECT POSITION, SCAN and the other
    /// standard scan commands (sense 5/20/00). Names follow ScanSnap Home's `SsSvcPCWIFITel*` classes, as
    /// recorded by thomergil/open-scansnap.
    ///
    /// A scan session runs: `hardwareStatus`, `startJob` (8 bytes out, 8 in), `cancelRead`,
    /// `setPreReadMode` (`windowBlock`), `setParameters` (`parameterBlock`), `hardwareStatus`,
    /// `requestSense`; then per sheet `startPaper`, `readImage` front, `readImage` back, `imageInfo`,
    /// `hardwareStatus`; finally `endJob` on a new connection once the scan connection is closed.
    /// `endJob` ends the job, not the reservation: see `ControlCommand.release`.
    public enum Command {
        /// Hardware status, 0x20 bytes back. See `hopperHasPaper(_:)`.
        public static let hardwareStatus: [UInt8] = [0xC2, 0, 0, 0, 0, 0, 0, 0, 0x20, 0]
        /// Start a job: 8 bytes out, 8 back.
        public static let startJob: [UInt8] = [0xD5, 0, 0, 0, 8, 8]
        /// Sent once before the scan settings.
        public static let cancelRead: [UInt8] = [0xD8, 0, 0, 0, 0, 0]
        /// Resolution and scan area: 32 bytes out (`windowBlock`).
        public static let setPreReadMode: [UInt8] = [0xE9, 0, 0, 0, 0, 0, 0, 0x20, 0, 0]
        /// Scan parameters: 80 bytes out (`parameterBlock`).
        public static let setParameters: [UInt8] = [0xD4, 0, 0, 0, 0x50, 0]
        /// Feed a sheet. CHECK CONDITION with sense 3/80/03 means the feeder is empty (or the job ended).
        public static let startPaper: [UInt8] = [0xE0, 0, 0, 0, 0, 0]
        /// End the job; send it on a new connection after closing the scan connection.
        public static let endJob: [UInt8] = [0xD6, 0, 0, 0, 0, 0]
        /// REQUEST SENSE, 18 bytes back. See `SCSISense`.
        public static let requestSense: [UInt8] = [0x03, 0, 0, 0, 0x12, 0]
        /// INQUIRY, 96 bytes back. The firmware revision follows the product name.
        public static let inquiry: [UInt8] = [0x12, 0, 0, 0, 0x60, 0]
        /// Page counters, 0x20 bytes back: three u32 and 20 reserved bytes. ScanSnap Manager calls it GET
        /// CONSUMABLES INFO; see `VENS.PageCounters`.
        public static let counters: [UInt8] = [0xD9, 0, 0, 0, 0x20, 0]
        /// Read the automatic power-off setting, 4 bytes back (`VENS.PowerOff`). As ScanSnap Home sends it.
        public static let getPowerOff: [UInt8] = [0xE6, 0, 1, 0, 0, 0, 0, 4]
        /// Write the automatic power-off setting: 4 bytes out (`VENS.PowerOff.writing(_:)`). As ScanSnap Home sends it.
        public static let setPowerOff: [UInt8] = [0xE6, 0, 0, 0, 0, 4, 0, 0]
    }

    /// Bytes asked for per image read. A whole 300 dpi colour side has fitted in one read so far.
    public static let readLength = 0x30_0000
    /// The image index is one byte and counts sides: start a new job well before it wraps.
    public static let maximumSheetsPerJob = 120

    /// Read a side's image. `imageIndex` counts sides from 0 in a job: on the iX500 front `2n`, back
    /// `2n + 1`; on the single-sided iX100 one per page. The reply ends with CHECK CONDITION and an
    /// end-of-medium sense once the image is complete; each reply's data starts with an `ImageChunk` header.
    /// The iX100 app asks for `iX100ReadLength`.
    public static func readImageCommand(back: Bool, imageIndex: Int, length: Int = readLength) -> [UInt8] {
        [0x28, 0, 0, 2, 0, back ? 0x80 : 0, UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF),
         UInt8(length & 0xFF), 0, UInt8(imageIndex & 0xFF), 0]
    }

    /// Image information after both sides of a sheet, 0x20 bytes back. Send the back's index.
    /// On the iX1500 (2026-12-06, 300 dpi): the window's width and lines, then the sheet's width and lines (u32s, as
    /// `FujitsuUSB.PageSize` reads them, bytes 0-15); x and y resolution as u16s at 18 and 20; u16s at 24 and 28 a
    /// few pixels over the sheet's size (2612 and 8898 for 2608 × 8896, not explained).
    public static func imageInfoCommand(imageIndex: Int) -> [UInt8] {
        [0x28, 0, 0x80, 0, 0, 0x80, 0, 0, 0x20, 0, UInt8(imageIndex & 0xFF), 0]
    }

    /// The two-byte header in front of each piece of a side's JPEG: the image index, then the chunk number.
    public struct ImageChunk: Sendable, Equatable {
        public let imageIndex: UInt8
        public let chunk: UInt8
        public let bytes: ArraySlice<UInt8>

        /// Splits a read's data and checks it belongs to the image and chunk asked for.
        public init(data: [UInt8], imageIndex: Int, chunk: Int) throws(VENSError) {
            guard data.count >= 2 else { throw .truncated(expected: 2, actual: data.count) }
            let expectedIndex = UInt8(imageIndex & 0xFF)
            let expectedChunk = UInt8(chunk & 0xFF)
            guard data[0] == expectedIndex, data[1] == expectedChunk else {
                throw .unexpectedImageChunk(
                    expectedIndex: expectedIndex, expectedChunk: expectedChunk, actualIndex: data[0], actualChunk: data[1])
            }
            self.imageIndex = data[0]
            self.chunk = data[1]
            bytes = data[2...]
        }
    }

    /// Whether the feeder holds paper, from a `Command.hardwareStatus` reply (byte 3, bit 7 clear).
    /// After `startPaper` reports an empty feeder, this tells the end of a job from a really empty feeder.
    public static func hopperHasPaper(_ status: [UInt8]) -> Bool? {
        status.count > 3 ? status[3] & 0x80 == 0 : nil
    }

    /// The Scan button as the hardware status reports it after a press (byte 4).
    public enum ScanButton: Sendable, Equatable {
        case notPressed
        /// Byte 4 bit 0.
        case pressed
        /// Held for 3 s or more until the button flashed, for a long page (bit 5 as well): `01` for a press and
        /// `21` for a hold, read straight after the Scan-button notice on an iX500 (firmware 0U00, 2026-11-30).
        case held
    }

    /// The Scan button in a `Command.hardwareStatus` reply. The notice itself is the same for a press and a hold.
    public static func scanButton(_ status: [UInt8]) -> ScanButton? {
        guard status.count > 4 else { return nil }
        if status[4] & 0x20 != 0 { return .held }
        return status[4] & 0x01 != 0 ? .pressed : .notPressed
    }

    // MARK: Scan settings

    /// Page sizes in 1/1200 inch, as ScanSnap Home sends them.
    public enum PageSize: Sendable, Hashable, CaseIterable {
        /// Detect the page's length. Whether the width is cropped to the paper too: `ScanParameters.cropsToPaper`.
        case automatic
        case a4, letter, legal, b5, a5, b6
        /// Detect the page size on a page up to 863 mm long (34 in), the iX500's long-page mode, which ScanSnap
        /// Home uses after the Scan button is held. The height is PFU's documented limit; Home's own bytes for it
        /// have not been captured (the limits page allows 34.52 in).
        case longPage

        /// Width and height in 1/1200 inch.
        public var size: (width: UInt32, height: UInt32) {
            switch self {
            case .automatic: (0x28D0, 0x44DC)
            case .longPage: (0x28D0, 0x9F44)  // 863 mm
            case .a4: (0x26C1, 0x36D0)
            case .letter: (0x27D8, 0x3390)
            case .legal: (0x27D8, 0x41A0)
            case .b5: (0x2196, 0x2F6E)
            case .a5: (0x1B50, 0x26C1)
            case .b6: (0x179F, 0x2196)
            }
        }
    }

    /// What a scan asks for. The iX500 always scans in colour and always reads both sides; grey,
    /// black and white, single-sided output, blank-page removal and deskew happen on the host. The iX1500 can make
    /// black and white itself (`colorMode`).
    /// Pages arrive as colour JPEGs: upright for a sheet loaded top edge first (checked 2026-11-30), though
    /// ScanSnack's notes say rotated by 180°.
    public struct ScanParameters: Sendable, Hashable {
        /// Colour resolutions, sent as the window's.
        public static let resolutions = [150, 200, 300, 600]
        /// Black-and-white resolutions: what the iX1500 returns from a window of half of it (`windowResolution`).
        /// The ScanSnap touch panel's Normal, Better and Best (PFU's help).
        public static let blackAndWhiteResolutions = [300, 400, 600]

        /// What the scanner makes.
        public enum ColorMode: Sendable, Hashable, CaseIterable {
            /// Colour JPEGs. The only mode of the iX500, and of the iX1500 with ScanSnap Home.
            case color
            /// One-bit CCITT Group 4 TIFFs made, and cropped to the paper, on the scanner, as the ScanSnap iOS app
            /// gets them from the iX1500 over Wi-Fi (`SSNR.blackAndWhiteParameterBlock`). The iX1500 only: the iX500
            /// sends colour, and `WiFiScanner` refuses it.
            case blackAndWhite
        }

        /// The resolution of the pages, in dpi. In colour it is the window's; in black and white the iX1500 is sent a
        /// window of half of it and returns twice the window's (`windowResolution`).
        public var resolution: Int
        public var colorMode: ColorMode
        public var pageSize: PageSize
        /// Ultrasonic double-feed detection.
        public var detectsDoubleFeed: Bool
        /// Whether the scanner drops blank sides itself: a side it judges blank comes back as a read with no
        /// image, which `WiFiScanner` counts in `blankPagesSkipped` (for a receipt, its blank back). Parameter
        /// byte 8: 0xE0 on, 0x80 off. Off by default, as ScanSnap Home sends it; Home drops blank pages on the
        /// computer. The byte is the iX100's (captured from its app); on the iX500 over Wi-Fi (firmware 0U00,
        /// 2026-11-30) 0xE0 dropped both sides of a blank slip that 0x80 returned. Wi-Fi only: USB has no such
        /// setting that Home uses.
        public var removesBlankPages: Bool
        /// Whether the scanner crops each side to the paper at `.automatic` and `.longPage` size, leaving out the grey
        /// backing beside it. On by default. Off, a side has the whole window's width, as ScanSnap Home asks for it.
        /// The iX1500 does it (`SSNR.parameterBlock`), except in colour at 600 dpi; the iX500 over Wi-Fi does it at every
        /// resolution at the automatic size, and as a long page below 600 dpi (`iX500CropsToPaper`, `iX500ParameterBlock`).
        /// A fixed page size is never cropped. Black and white is always cropped: it has only the iOS app's block.
        public var cropsToPaper: Bool

        public init(resolution: Int = 300, pageSize: PageSize = .automatic, detectsDoubleFeed: Bool = true,
                    removesBlankPages: Bool = false, cropsToPaper: Bool = true, colorMode: ColorMode = .color) {
            self.resolution = resolution
            self.pageSize = pageSize
            self.detectsDoubleFeed = detectsDoubleFeed
            self.removesBlankPages = removesBlankPages
            self.cropsToPaper = cropsToPaper
            self.colorMode = colorMode
        }

        /// The window's resolution: `resolution` in colour, half of it in black and white. The iX1500 returns black and
        /// white at twice its window's resolution (the iOS app's 600 dpi is a 300 dpi window, 2026-12-12); a 600 dpi
        /// window gave broken G4 data marked 1200 dpi, so black and white never sends one.
        public var windowResolution: Int { colorMode == .blackAndWhite ? resolution / 2 : resolution }

        /// A resolution the iX500 takes, and not blank-page removal at 600 dpi: with byte 8 `E0` at 600 dpi the
        /// first read waited 45 s, came back empty, and the scanner dropped off Wi-Fi until it was power-cycled
        /// (firmware 0U00, 2026-12-04, from a Mac and an iPhone, three times); the same scan with `80` worked.
        public var isValid: Bool { invalidReason == nil }

        /// Why these parameters cannot be sent, or nil if they can.
        public var invalidReason: String? {
            if colorMode == .blackAndWhite {
                if !Self.blackAndWhiteResolutions.contains(resolution) {
                    return "black and white at \(resolution) dpi (the iX1500 makes 300, 400 or 600)"
                }
                if ![.automatic, .longPage].contains(pageSize) {
                    return "black and white at a fixed page size (only the automatic size and a long page crop to the paper)"
                }
                return nil
            }
            if !Self.resolutions.contains(resolution) {
                return "a resolution of \(resolution) dpi (the iX500 takes 150, 200, 300 or 600)"
            }
            if removesBlankPages && resolution == 600 {
                return "blank-page removal at 600 dpi (it stops the iX500's Wi-Fi until it is turned off and on)"
            }
            return nil
        }
    }

    /// `setPreReadMode` data:`u16 dpi x | u16 dpi y | u32 width | u32 height | 05`, padded to 32 bytes.
    public static func windowBlock(_ parameters: ScanParameters) -> [UInt8] {
        precondition(parameters.isValid, "Unsupported: \(parameters.invalidReason ?? "")")
        precondition(parameters.colorMode == .color, "Black and white sends no E9 (SSNR.blackAndWhiteParameterBlock)")
        let dpi = UInt16(parameters.resolution)
        let size = parameters.pageSize.size
        let block = bigEndian(dpi) + bigEndian(dpi) + bigEndian(size.width) + bigEndian(size.height) + [0x05]
        return block + [UInt8](repeating: 0, count: 32 - block.count)
    }

    /// `setParameters` data: 32 bytes of scan parameters, then a 48-byte window descriptor.
    /// The colour / 300 dpi / automatic block matches ScanSnap Home's byte for byte (per ScanSnack's captures).
    public static func parameterBlock(_ parameters: ScanParameters) -> [UInt8] {
        precondition(parameters.isValid, "Unsupported: \(parameters.invalidReason ?? "")")
        precondition(parameters.colorMode == .color, "Black and white: SSNR.blackAndWhiteParameterBlock")
        let dpi = parameters.resolution
        let automatic: UInt8 = [.automatic, .longPage].contains(parameters.pageSize) ? 1 : 0
        var block = [UInt8](repeating: 0, count: 32)
        block[1] = 3
        block[2] = automatic
        block[3] = automatic
        block[4] = parameters.detectsDoubleFeed ? 0xD0 : 0x00
        block[6] = 0xC1
        block.replaceSubrange(7...9, with: [0x80, parameters.removesBlankPages ? 0xE0 : 0x80, 0x80])
        block[10] = dpi == 300 ? 0x90 : 0x80
        block.replaceSubrange(11...12, with: [0x80, 0x80])
        block[13] = dpi == 600 ? 0x80 : 0x00
        block[31] = 0x30

        let quality: UInt8 = switch dpi {
        case 300: 0
        case 600: 0x0A
        default: 5
        }
        let size = parameters.pageSize.size
        var descriptor: [UInt8] = [0x00, 0x10] + bigEndian(UInt16(dpi)) + bigEndian(UInt16(dpi)) + [5, 0x81, quality, 0]
        descriptor += bigEndian(size.width) + bigEndian(size.height) + [0x04]
        descriptor += [UInt8](repeating: 0, count: 48 - descriptor.count)
        return block + descriptor
    }

    /// Whether an iX500 over Wi-Fi is sent the iOS app's cropping block (`SSNR.croppingParameterBlock`) for
    /// `parameters`: colour, `cropsToPaper` on, and the automatic size, or a long page below 600 dpi.
    /// Checked on hardware (iX500, firmware 0U00): 300 dpi at the automatic size on 2026-12-12; on 2026-12-13 150 and
    /// 200 dpi, a long page, a Scan-button hold, three sheets in a job, blank-page removal at 300 dpi, and **600 dpi at
    /// the automatic size**, one sheet and three, each side cropped to the sheet (docs/PROTOCOL-iX500-WiFi.md).
    /// A fixed size gets Home's block. A long page at 600 dpi jammed the iX500 with Home's block (sense 3/80/01,
    /// 2026-12-13); `WiFiScanner` refuses it. The iX1500 itself hung on the block at 600 dpi; this is the iX500 only.
    public static func iX500CropsToPaper(_ parameters: ScanParameters) -> Bool {
        guard parameters.colorMode == .color, parameters.cropsToPaper else { return false }
        switch parameters.pageSize {
        case .automatic: return true
        case .longPage: return parameters.resolution != 600
        default: return false
        }
    }

    /// `setParameters` data for the iX500 over Wi-Fi: the cropping block when `iX500CropsToPaper`, else ScanSnap Home's
    /// (`parameterBlock`), which brings the whole window.
    public static func iX500ParameterBlock(_ parameters: ScanParameters) -> [UInt8] {
        iX500CropsToPaper(parameters) ? SSNR.croppingParameterBlock(parameters) : parameterBlock(parameters)
    }
}
