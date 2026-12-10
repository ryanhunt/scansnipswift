/// The USB scan of the ScanSnap S1500, S510 and S500: Fujitsu's SCSI set as SANE's `fujitsu` backend sends it,
/// uncompressed colour or grey, the front and back read in turns. Not yet checked on hardware by this package's
/// maintainers.
///
/// The bytes follow the command transcripts in holgerkrupp/Scan (MIT), recorded from its S1500 driver, which its author
/// ran on an S1500 (`ScanTests/Fixtures/s1500-*.transcript`, Scan commit f3ea75a), and that driver's model profiles
/// (`FujitsuScanSnapModelProfile.swift`, same commit): the S510's colour layout found by trial, its refusal of the
/// buffering page (run on an S510M), 32 KiB reads, the 1024-entry gamma table, the 12-byte hardware status. Field
/// meanings are facts from SANE's `fujitsu.c` and `fujitsu-scsi.h` (GPL; facts only, the code here is this
/// package's own): the window's scanning order at 0x2A and 0x2B, the read-image control before each side, the
/// hardware status bits.
extension FujitsuUSB {
    public enum S1500 {
        /// Hardware status asking for the 12 bytes these models send (allocation length at CDB bytes 7 and 8): byte 3
        /// bit 7 set while the feeder is empty, as on the iX500 (`VENS.hopperHasPaper`); byte 4 the Scan button (bit
        /// 0 a press, bit 5 a hold; Scan's profiles name the S1500 and the S510M as run).
        public static let hardwareStatus: [UInt8] = [0xC2, 0, 0, 0, 0, 0, 0, 0, 0x0C, 0]
        public static let hardwareStatusLength = 12

        /// The longest image read: the S1500's USB endpoint ends a data phase after 32 KiB.
        public static let maximumRead = 32 * 1024

        /// One image read's length, as Scan's driver asks: the bytes still to come (`remaining`, from the side's pixel
        /// size) up to 32 KiB, cut down to whole lines when more than one line; at least one byte.
        public static func readLength(bytesPerLine: Int, remaining: Int) -> Int {
            var length = min(remaining, maximumRead)
            if bytesPerLine > 0, length > bytesPerLine { length -= length % bytesPerLine }
            return max(1, length)
        }

        /// SCAN for the given sides: the window IDs as data (`00` front, `80` back), their count at CDB byte 4.
        public static func scan(_ sides: [Side]) -> (cdb: [UInt8], data: [UInt8]) {
            ([0x1B, 0, 0, 0, UInt8(sides.count), 0], sides.map(\.rawValue))
        }

        /// READ of one side's pixel size (data type 0x80, the side at byte 5), 0x20 bytes back (`PixelSize`).
        public static func readPixelSize(side: Side) -> [UInt8] {
            var cdb = Command.readPixelSize
            cdb[5] = side.rawValue
            return cdb
        }

        /// SCANNER CONTROL "read image control" (function 0x10), the side at byte 2 and the read's length at bytes 6
        /// to 8: sent before the first image read of each side of each sheet.
        public static func readImageControl(side: Side, length: Int) -> [UInt8] {
            precondition(length >= 0 && length <= 0xFF_FFFF, "A transfer length is 24 bits")
            return [0xF1, 0x10, side.rawValue, 0, 0, 0,
                    UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF), 0]
        }

        /// The MODE SELECT data sent once before a scan, in order: automatic page length on (`3C`), multifeed
        /// detection off (`38`), dropout colour default (`39`), buffering off (`3A`). The S510M refused `3A`, so a
        /// refusal of `39` or `3A` (`optionalModePages`) is not an error.
        public static let modePages: [[UInt8]] = [
            Window.modePage(0x3C, [0, 0x80, 0, 0, 0, 0]),
            Window.modePage(0x38, [0, 0, 0, 0, 0, 0]),
            Window.modePage(0x39, [0, 0, 0, 0, 0, 0, 0, 0]),
            Window.modePage(0x3A, [0x80, 0xC0, 0, 0, 0, 0]),
        ]

        /// The pages of `modePages` a scanner may refuse: dropout colour and buffering.
        public static let optionalModePages: Set<UInt8> = [0x39, 0x3A]

        /// SEND gamma's data for a 10-bit scanner: a 10-byte header (1024 entries at bytes 4 and 5), then the table
        /// the S1500 took, entry i being (i − 2) / 4 (none below 0).
        public static let gamma: [UInt8] = [0, 0, 0x10, 0, 0x04, 0x00, 0x01, 0x00, 0, 0]
            + (0..<1024).map { UInt8(max(0, ($0 - 2) / 4)) }

        /// How the scanner lays out a colour line. The S1500 takes RGB pixels; the S510's firmware does not always,
        /// so the layouts are tried in this order until SET WINDOW is accepted, as SANE does.
        public enum ColorLayout: Sendable, CaseIterable {
            /// R, G, B for each pixel (scanning order "dot", argument RGB).
            case rgbPixels
            /// B, G, R for each pixel (scanning order "dot", argument BGR).
            case bgrPixels
            /// The line's reds, then its greens, then its blues (scanning order "line").
            case planes

            /// Window descriptor bytes 0x2A (scanning order: 1 dot, 0 line) and 0x2B (its argument: 5 BGR).
            var scanningOrder: (UInt8, UInt8) {
                switch self {
                case .rgbPixels: (1, 0)
                case .bgrPixels: (1, 5)
                case .planes: (0, 0)
                }
            }

            /// `data`, whole lines of `width` pixels in this layout, as R, G, B per pixel.
            public func rgbPixels(_ data: [UInt8], width: Int) -> [UInt8] {
                switch self {
                case .rgbPixels:
                    return data
                case .bgrPixels:
                    var out = data
                    var i = 0
                    while i + 2 < out.count {
                        out.swapAt(i, i + 2)
                        i += 3
                    }
                    return out
                case .planes:
                    let line = width * 3
                    guard width > 0 else { return data }
                    var out = [UInt8](repeating: 0, count: data.count / line * line)
                    for start in stride(from: 0, to: out.count, by: line) {
                        for x in 0..<width {
                            out[start + 3 * x] = data[start + x]
                            out[start + 3 * x + 1] = data[start + width + x]
                            out[start + 3 * x + 2] = data[start + 2 * width + x]
                        }
                    }
                    return out
                }
            }
        }

        /// SET WINDOW's data for `sides` (one or both): the 8-byte header (descriptor length 64), then one 64-byte
        /// descriptor per side, each `window`'s own with its window ID at byte 0. Only the first holds the paper size
        /// (0x35 to 0x3D); a back after a front has it cleared, as SANE sends it. Colour gets `layout` at 0x2A and 0x2B.
        public static func windowData(_ window: Window, sides: [Side], layout: ColorLayout = .rgbPixels) -> [UInt8] {
            precondition(!sides.isEmpty, "A window for at least one side")
            var front = Array(window.windowData.dropFirst(8))
            if window.composition == .color {
                (front[0x2A], front[0x2B]) = layout.scanningOrder
            }
            var data: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 64]
            for (index, side) in sides.enumerated() {
                var descriptor = front
                descriptor[0] = side.rawValue
                if index > 0 {
                    descriptor.replaceSubrange(0x35..<0x3E, with: [UInt8](repeating: 0, count: 9))
                }
                data += descriptor
            }
            return data
        }
    }
}
