/// Wire format of Fujitsu's SCSI-over-USB, as the iX500 and iX100 use it. Pure values and functions, no I/O.
///
/// Each command is a 31-byte block on the bulk OUT endpoint, then any data out on bulk OUT or data in on
/// bulk IN, then a 13-byte status packet on bulk IN. Facts from holgerkrupp/Scan
/// (`FujitsuScanSnapDevice.swift`, 2026), whose USB code partly derives from SANE (GPL): only the layout is
/// taken here, the code is our own. Checked on an iX100 on 2026-11-29 (INQUIRY and hardware status).
public enum FujitsuUSB {
    public static let vendorID: UInt16 = 0x04C5
    /// The command block's length.
    public static let commandBlockLength = 31
    /// Where the SCSI command (CDB) starts in the block.
    public static let cdbOffset = 0x13
    /// The longest CDB that fits.
    public static let maximumCDBLength = commandBlockLength - cdbOffset
    /// The status packet's length.
    public static let statusPacketLength = 13

    /// The block that carries `cdb`: byte 0 `0x43`, the CDB at `cdbOffset`, zeros elsewhere.
    public static func commandBlock(_ cdb: [UInt8]) -> [UInt8] {
        precondition(!cdb.isEmpty && cdb.count <= maximumCDBLength, "A CDB is 1 to \(maximumCDBLength) bytes")
        var block = [UInt8](repeating: 0, count: commandBlockLength)
        block[0] = 0x43
        block.replaceSubrange(cdbOffset..<(cdbOffset + cdb.count), with: cdb)
        return block
    }

    /// The CDB inside a command block, or nil if `block` is not one (31 bytes starting `0x43`). Its length comes
    /// from the opcode's SCSI group: 6 bytes for 0x00–0x1F, 16 for 0x80–0x9F, 12 for 0xA0–0xBF, otherwise 10
    /// (Fujitsu's vendor commands, such as `C2` and `F1`, are 10 bytes).
    public static func cdb(inCommandBlock block: [UInt8]) -> [UInt8]? {
        guard block.count == commandBlockLength, block[0] == 0x43 else { return nil }
        let opcode = block[cdbOffset]
        let length = switch opcode {
        case 0x00...0x1F: 6
        case 0x80...0x9F: 16
        case 0xA0...0xBF: 12
        default: 10
        }
        return Array(block[cdbOffset..<min(commandBlockLength, cdbOffset + length)])
    }

    /// The 13-byte packet after each command. Byte 0 was `0x53` ("S") on the iX100; byte 9 is the SCSI status.
    public struct StatusPacket: Sendable, Equatable {
        public static let good: UInt8 = 0
        public static let checkCondition: UInt8 = 2
        /// Treated as busy by Scan.
        public static let busy: UInt8 = 8

        public let bytes: [UInt8]

        /// Nil unless exactly `statusPacketLength` bytes.
        public init?(_ bytes: [UInt8]) {
            guard bytes.count == statusPacketLength else { return nil }
            self.bytes = bytes
        }

        public var scsiStatus: UInt8 { bytes[9] }
        public var isGood: Bool { scsiStatus == Self.good }
        /// Send REQUEST SENSE to learn why.
        public var isCheckCondition: Bool { scsiStatus == Self.checkCondition }
    }
}

// MARK: Scanning commands

extension FujitsuUSB {
    /// The SCSI commands a USB scan uses, as CDBs. The sequence and bytes are facts from holgerkrupp/Scan's iX500
    /// driver (`FujitsuScanSnapDevice.swift`); checked on an iX100 on 2026-11-29, which accepted all of them
    /// once ScanSnap Cloud mode was off. The Wi-Fi vendor commands (`D9`, `E7`) are refused over USB.
    public enum Command {
        public static let testUnitReady: [UInt8] = [0x00, 0, 0, 0, 0, 0]
        /// Standard INQUIRY, 0x60 bytes back (`VENS.Inquiry` reads it).
        public static let inquiry: [UInt8] = [0x12, 0, 0, 0, 0x60, 0]
        /// REQUEST SENSE, 0x12 bytes back (`SCSISense`).
        public static let requestSense: [UInt8] = [0x03, 0, 0, 0, 0x12, 0]
        /// Hardware status, 0x20 bytes back, as over Wi-Fi: byte 2 bit 7 is set once a sheet is loaded.
        public static let hardwareStatus: [UInt8] = [0xC2, 0, 0, 0, 0, 0, 0, 0, 0x20, 0]
        /// Use the sheet feeder (vendor command `F1`, function 0).
        public static let selectFeeder: [UInt8] = [0xF1, 0x00, 0, 0, 0, 0, 0, 0, 0, 0]
        /// Turn the lamp on (`F1`, function 5).
        public static let lampOn: [UInt8] = [0xF1, 0x05, 0, 0, 0, 0, 0, 0, 0, 0]
        /// Cancel the scan (`F1`, function 4).
        public static let cancel: [UInt8] = [0xF1, 0x04, 0, 0, 0, 0, 0, 0, 0, 0]
        /// OBJECT POSITION, load: feeds the loaded sheet. With no sheet it answers 3/80/03, which ends a job; with
        /// ScanSnap Cloud mode on it answers 3/80/33.
        public static let feed: [UInt8] = [0x31, 0x01, 0, 0, 0, 0, 0, 0, 0, 0]
        /// OBJECT POSITION, halt: stops and ejects.
        public static let halt: [UInt8] = [0x31, 0x04, 0, 0, 0, 0, 0, 0, 0, 0]
        /// OBJECT POSITION, discharge (action 0, named so in SANE's `fujitsu-scsi.h`): ejects a loaded sheet. On the
        /// iX1500 a sheet dragged part-way in came out after load then discharge, not after discharge alone
        /// (2026-12-09).
        public static let discharge: [UInt8] = [0x31, 0x00, 0, 0, 0, 0, 0, 0, 0, 0]
        /// SCAN with a one-byte window list (`[0]`, the front) as its data.
        public static let scan: [UInt8] = [0x1B, 0, 0, 0, 1, 0]
        /// READ of the page's pixel size (data type 0x80), 0x20 bytes back (`PixelSize`).
        public static let readPixelSize: [UInt8] = [0x28, 0, 0x80, 0, 0, 0, 0, 0, 0x20, 0]
        /// INQUIRY for the vendor page `F0` (EVPD set), 0x90 bytes: the scanner's limits
        /// (`VitalProductData`). ScanSnap Home reads it on finding an iX100 (USB capture, 2026-11-29).
        public static let inquiryLimits: [UInt8] = [0x12, 0x01, 0xF0, 0, 0x90, 0]

        /// READ of image data (data type 0), at most `length` bytes (24 bits).
        public static func readImage(length: Int) -> [UInt8] {
            [0x28, 0, 0, 0, 0, 0] + transferLength(length) + [0]
        }

        /// SEND DIAGNOSTIC with `length` bytes of parameters (the pre-read setup sends 32), the length big-endian
        /// in bytes 3-4 (ScanSnap Home sends 4116 bytes as `1d 00 00 10 14 00`).
        public static func sendDiagnostic(length: Int) -> [UInt8] {
            [0x1D, 0, 0] + parameterLength(length) + [0]
        }

        /// RECEIVE DIAGNOSTIC RESULTS with room for `length` bytes, big-endian in bytes 3-4 (ScanSnap Home asks 4100
        /// as `1c 00 00 10 04 00`).
        public static func receiveDiagnostic(length: Int) -> [UInt8] {
            [0x1C, 0, 0] + parameterLength(length) + [0]
        }

        private static func parameterLength(_ length: Int) -> [UInt8] {
            precondition(length >= 0 && length <= 0xFFFF, "A diagnostic length is 16 bits")
            return [UInt8(length >> 8), UInt8(length & 0xFF)]
        }

        /// MODE SELECT(6) with page format, `length` bytes of data.
        public static func modeSelect(length: Int) -> [UInt8] {
            precondition(length <= 0xFF, "At most 255 bytes")
            return [0x15, 0x10, 0, 0, UInt8(length), 0]
        }

        /// SET WINDOW, `length` bytes of data.
        public static func setWindow(length: Int) -> [UInt8] {
            [0x24, 0, 0, 0, 0, 0] + transferLength(length) + [0]
        }

        /// SEND of a gamma table (data type 0x83), `length` bytes of data.
        public static func sendGamma(length: Int) -> [UInt8] {
            [0x2A, 0, 0x83, 0, 0, 0] + transferLength(length) + [0]
        }

        private static func transferLength(_ length: Int) -> [UInt8] {
            precondition(length >= 0 && length <= 0xFF_FFFF, "A transfer length is 24 bits")
            return [UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)]
        }
    }

    /// The data of SEND DIAGNOSTIC `END WAITING SCAN`, which ScanSnap Home for Windows sends on finding an iX100
    /// whose hardware status has `isWaitingToScan` set, followed by `cloudWaitModePages` (USB capture,
    /// 2026-11-29). On its own it did not end the wait.
    public static let endWaitingScan: [UInt8] = Array("END WAITING SCAN".utf8)

    /// The data of the four MODE SELECT commands (page `2C`, 6 bytes, the first byte 5, 0, 1 then 6) ScanSnap Home
    /// sends after `END WAITING SCAN`. These end an iX100's wait to scan for ScanSnap Cloud: the hardware status
    /// flag clears, the Scan button turns from purple to blue, and paper commands work over USB until the scanner
    /// is turned off (checked 2026-11-29, also without `END WAITING SCAN`). What the page's bytes mean is not known.
    public static let cloudWaitModePages: [[UInt8]] = [5, 0, 1, 6].map { [0, 0, 0, 0, 0x2C, 6, $0, 0, 0, 0, 0, 0] }

    /// The data of the MODE SELECT (page `2C`, first byte 7) ScanSnap Home for Windows sends when it quits, which
    /// puts the iX100 back to waiting to scan for ScanSnap Cloud: about 2 s later the hardware status flag sets
    /// again and the Scan button turns purple (USB capture, and checked from a Mac, 2026-11-29). Home then sends
    /// MODE SELECT page `3A` with `c0 11`, which was not needed for this.
    public static let resumeCloudWaitModePage: [UInt8] = [0, 0, 0, 0, 0x2C, 6, 7, 0, 0, 0, 0, 0]

    /// The first byte of MODE SELECT page `2C` as ScanSnap Home for Windows brackets each step with the iX1500's touch
    /// panel over USB (captures of 2026-12-07). On the iX100 the same page ends (`06`) and restarts (`07`) the wait for
    /// ScanSnap Cloud. What the values do on the scanner is not known; these are when Home sent them.
    public enum PanelMode: UInt8, Sendable, CaseIterable {
        /// After connecting and after each profile write. Once answered 3/80/31, sent just as the panel switched to
        /// Home's user, before Home had taken it.
        case ready = 0x06
        /// Before a scan: after `SSNR.JSONCall.panelProfile` or `selectProfile`.
        case scanning = 0x04
        /// Once the job is over.
        case jobEnded = 0x05
        /// Before a profile write, on quitting, and before the setup reads.
        case leaving = 0x07
        /// Just before a profile write (`SSNR.JSONCall.writeProfiles`); hardware status byte 16 reads `81` meanwhile.
        case writing = 0x16
        /// Just after a profile write.
        case written = 0x17
    }

    /// MODE SELECT page `2C` with `mode`: the 4-byte header, the page code, its length (6), the value, five zeros.
    public static func panelModePage(_ mode: PanelMode) -> [UInt8] {
        [0, 0, 0, 0, 0x2C, 6, mode.rawValue, 0, 0, 0, 0, 0]
    }

    /// Restart the displayed sheet number for one USB batch. Home sends MODE SELECT 2F before
    /// pre-read on the iX1500. AB00 advanced the lifetime and roller counters normally (2026-12-21).
    package static let iX1500BatchDisplayPage: [UInt8] = [0, 0, 0, 0, 0x2F, 6, 1, 0, 0, 0, 0, 0]

    /// Whether the 32-byte hardware status (`Command.hardwareStatus`) says the scanner is waiting to scan for
    /// ScanSnap Cloud: byte 16 bit 2 (`84` before `END WAITING SCAN`, `80` after, on an iX100).
    public static func isWaitingToScan(hardwareStatus status: [UInt8]) -> Bool {
        status.count > 16 && status[16] & 0x04 != 0
    }

    /// What the scanner sends for each pixel: SCSI's image composition code, as SET WINDOW and the pre-read
    /// setup carry it.
    public enum Composition: UInt8, Sendable {
        /// 8-bit grey, one byte a pixel.
        case gray = 2
        /// 8-bit RGB, three bytes a pixel.
        case color = 5

        public var bytesPerPixel: Int { self == .color ? 3 : 1 }
    }

    /// A scan's area, resolution and composition, and the data the setup commands send for it. The width is 8.5
    /// in and the length up to 14 in; the scanner finds the page's real length (MODE SELECT page `3C`) and ends
    /// the image there.
    public struct Window: Sendable, Equatable {
        /// Dots per inch, the same across and along the page.
        public let resolution: Int
        public let composition: Composition

        public init(resolution: Int, composition: Composition = .color) {
            precondition(resolution > 0 && resolution <= 1200, "A resolution is 1 to 1200 dpi")
            self.resolution = resolution
            self.composition = composition
        }

        /// Pixels across: 8.5 in, rounded down to an even number.
        public var widthPixels: Int { (85 * resolution / 10) & ~1 }
        /// The longest page, in lines: 14 in.
        public var maximumLines: Int { 14 * resolution }
        /// Bytes in one line.
        public var bytesPerLine: Int { widthPixels * composition.bytesPerPixel }
        /// The width and length in 1/1200 in, the unit of the window and pre-read data.
        var width1200: Int { widthPixels * 1200 / resolution }
        var length1200: Int { maximumLines * 1200 / resolution }

        /// The 32 bytes of SEND DIAGNOSTIC "SET PRE READMODE": the name, resolution twice (u16), the paper's
        /// width + 1 and length + 2 (u32, 1/1200 in), the composition (5 colour, 2 grey), zeros.
        public var preReadData: [UInt8] {
            var data = Array("SET PRE READMODE".utf8) + VENS.bigEndian(UInt16(resolution)) + VENS.bigEndian(UInt16(resolution))
            data += VENS.bigEndian(UInt32(width1200 + 1)) + VENS.bigEndian(UInt32(length1200 + 2)) + [composition.rawValue]
            return data + [UInt8](repeating: 0, count: 32 - data.count)
        }

        /// The MODE SELECT data sent before a scan, in order: automatic page length on (`3C`), multifeed
        /// detection off (`38`), dropout colour default (`39`), buffering off (`3A`).
        public static let modePages: [[UInt8]] = [
            modePage(0x3C, [0, 0x80, 0, 0, 0, 0]),
            modePage(0x38, [0x80, 0, 0, 0, 0, 0]),
            modePage(0x39, [0, 0, 0, 0, 0, 0, 0, 0]),
            modePage(0x3A, [0x80, 0xC0, 0, 0, 0, 0]),
        ]

        /// The MODE SELECT data sent after a job: buffering off and cleared (`3A`).
        public static let endPage: [UInt8] = modePage(0x3A, [0x80, 0xC0, 0, 0, 0, 0])

        static func modePage(_ code: UInt8, _ body: [UInt8]) -> [UInt8] {
            [0, 0, 0, 0, code, UInt8(body.count)] + body
        }

        /// SET WINDOW's data: an 8-byte header (descriptor length 64 at byte 7), then one 64-byte window
        /// descriptor for the front: resolution at 2 and 4, width at 0x0E and length at 0x12 (1/1200 in),
        /// the composition at 0x19 (5 colour, 2 grey), 8 bits at 0x1A, downloaded gamma (0x80) at 0x29, a custom
        /// paper size (0xC0) at 0x35 with its width + 1 and length + 2 at 0x36 and 0x3A. Colour also has a vendor
        /// colour code (0xC1) at 0x28 and RGB pixels (1) at 0x2A; grey leaves both 0, as Scan's iX1600 grey
        /// window does (`ix1600-front-gray-150.transcript`, Scan commit 413a7e5).
        public var windowData: [UInt8] {
            var descriptor = [UInt8](repeating: 0, count: 64)
            func put(_ bytes: [UInt8], at offset: Int) {
                descriptor.replaceSubrange(offset..<offset + bytes.count, with: bytes)
            }
            put(VENS.bigEndian(UInt16(resolution)), at: 0x02)
            put(VENS.bigEndian(UInt16(resolution)), at: 0x04)
            put(VENS.bigEndian(UInt32(width1200)), at: 0x0E)
            put(VENS.bigEndian(UInt32(length1200)), at: 0x12)
            descriptor[0x19] = composition.rawValue
            descriptor[0x1A] = 8
            if composition == .color {
                descriptor[0x28] = 0xC1
                descriptor[0x2A] = 0x01
            }
            descriptor[0x29] = 0x80
            descriptor[0x35] = 0xC0
            put(VENS.bigEndian(UInt32(width1200 + 1)), at: 0x36)
            put(VENS.bigEndian(UInt32(length1200 + 2)), at: 0x3A)
            return [0, 0, 0, 0, 0, 0, 0, 64] + descriptor
        }

        /// SEND gamma's data: a 10-byte header (`00 00 10 00 01 00 01 00 00 00`), then a straight 256-entry
        /// table (entry n is n).
        public static let linearGamma: [UInt8] = [0, 0, 0x10, 0, 0x01, 0x00, 0x01, 0x00, 0, 0] + (0...255).map { UInt8($0) }

        /// The most bytes of whole lines that fit in one image read of at most `limit` bytes.
        public func readLength(limit: Int = 0x40000) -> Int {
            max(1, limit / bytesPerLine) * bytesPerLine
        }
    }

    /// The scanner's limits, from the vendor INQUIRY page `F0` (`Command.inquiryLimits`). The byte offsets are
    /// facts from SANE's `fujitsu-scsi.h`, as Scan's `FujitsuVitalProductData.swift` (commit 413a7e5) lists
    /// them; the code is this package's own. On an iX100 (firmware 0V00, 2026-11-29) the page gave 600 dpi
    /// basic and maximum, 50 dpi minimum, 60 to 600 dpi as standard resolutions, 8.64 × 35.26 in at most,
    /// colour, grey and line art, a feeder, no duplex.
    public struct VitalProductData: Sendable, Equatable {
        /// The resolution the window limits are counted in (u16 at 5).
        public let basicResolution: Int
        /// The lowest and highest resolutions across the page (u16 at 0x0E and 0x0A).
        public let resolutions: ClosedRange<Int>
        /// Resolutions the scanner names as standard (bits of 0x12 and 0x13, the highest bit first).
        public let standardResolutions: [Int]
        /// The widest and longest window in `basicResolution` pixels (u32 at 0x14 and 0x18).
        public let maximumWidth: Int
        public let maximumLength: Int
        /// Image compositions (0x1C: bit 7 colour, bit 3 grey, bit 1 line art).
        public let supportsColor: Bool
        public let supportsGray: Bool
        public let supportsLineArt: Bool
        /// Paper handling (0x20: bit 7 a document feeder, bit 4 duplex).
        public let hasFeeder: Bool
        public let hasDuplex: Bool

        /// Bit 7 of 0x12 down to bit 0 of 0x13.
        static let standardResolutionBits = [60, 75, 100, 120, 150, 160, 180, 200, 240, 300, 320, 400, 480, 600, 800, 1200]

        /// Reads the page from the INQUIRY answer: nil if it is short or not page `F0`.
        public init?(data: [UInt8]) {
            guard data.count > 0x20, data[1] == 0xF0 else { return nil }
            func u16(_ offset: Int) -> Int { Int(data[offset]) << 8 | Int(data[offset + 1]) }
            basicResolution = u16(0x05)
            let minimum = u16(0x0E), maximum = u16(0x0A)
            guard minimum <= maximum else { return nil }
            resolutions = minimum...maximum
            let bits = u16(0x12)
            standardResolutions = Self.standardResolutionBits.enumerated().compactMap { index, dpi in
                bits & (0x8000 >> index) != 0 ? dpi : nil
            }
            maximumWidth = Int(VENS.readUInt32(data, at: 0x14))
            maximumLength = Int(VENS.readUInt32(data, at: 0x18))
            supportsColor = data[0x1C] & 0x80 != 0
            supportsGray = data[0x1C] & 0x08 != 0
            supportsLineArt = data[0x1C] & 0x02 != 0
            hasFeeder = data[0x20] & 0x80 != 0
            hasDuplex = data[0x20] & 0x10 != 0
        }

        /// The widest page in inches.
        public var maximumWidthInches: Double { basicResolution > 0 ? Double(maximumWidth) / Double(basicResolution) : 0 }
        /// The longest page in inches.
        public var maximumLengthInches: Double { basicResolution > 0 ? Double(maximumLength) / Double(basicResolution) : 0 }
    }

    /// The answer to `Command.readPixelSize`: the page's width and length in pixels, big-endian u32 at 0 and 4
    /// (the window's size, not the page's: the image's real length shows when its reads end).
    public struct PixelSize: Sendable, Equatable {
        public let width: Int
        public let lines: Int

        public init?(data: [UInt8]) {
            guard data.count >= 8 else { return nil }
            width = Int(VENS.readUInt32(data, at: 0))
            lines = Int(VENS.readUInt32(data, at: 4))
        }
    }

    /// Turns the scanner's samples, colour or grey, into ordinary pixels: they come inverted (255 is black).
    /// Lines come in the order the sheet is fed, so a sheet fed top edge first comes out upright (checked on an
    /// iX100 on 2026-11-29 with a sheet marked "top").
    public static func pixelsFromSamples(_ data: [UInt8]) -> [UInt8] {
        data.map { ~$0 }
    }
}
