extension FujitsuUSB {
    /// The page counters over USB, as ScanSnap Home reads them: SEND DIAGNOSTIC `READ COUNT      `, then RECEIVE
    /// DIAGNOSTIC of 16 bytes. Seen in USB captures of ScanSnap Home for Windows with the iX500 (firmware 0U00,
    /// 2026-12-03, its "Details") and the iX1500 (AB00, 2026-12-07, mapped against the touch panel's own screens).
    /// Over Wi-Fi the same counts come from `D9` (`VENS.PageCounters`), big-endian there and little-endian here.
    ///
    /// The reply's first 10 bytes are the counts: a little-endian u32 at 0, the total sheet count, then two little-endian
    /// 24-bit counts at 4 and 7, the roller set (pick and brake roller; on the iX1500 resetting the roller set on the
    /// panel zeroed both and left the total). Bytes 10 to 15 are not part of the reply: the scanner leaves there
    /// whatever it sent before.
    ///
    /// Read by `USBScanner.readInfo()` from a Mac (2026-12-12): the iX500 (0U00) gave the same number three times, as
    /// it did to Home; the iX1500 (AB00) a total and two equal, lower roller counts, its roller set having been reset.
    public struct PageCount: Sendable, Equatable {
        /// SEND DIAGNOSTIC data that asks for the counts: `READ COUNT` padded with spaces to 16 bytes.
        public static let request: [UInt8] = Array("READ COUNT      ".utf8)
        /// The RECEIVE DIAGNOSTIC length of the answer.
        public static let replyLength = 16

        /// Sheets fed since the scanner was made.
        public let total: Int
        /// The roller set's two counts, sheets since it was last replaced or reset. Compare with
        /// `ScanSnapModel.rollerSetReplacementSheets`.
        public let rollerSet: [Int]

        /// Reads the counts from the RECEIVE DIAGNOSTIC answer: nil if it is shorter than 10 bytes.
        public init?(data: [UInt8]) {
            guard data.count >= 10 else { return nil }
            func little(_ offset: Int, _ length: Int) -> Int {
                (0..<length).reduce(0) { $0 | Int(data[offset + $1]) << (8 * $1) }
            }
            total = little(0, 4)
            rollerSet = [little(4, 3), little(7, 3)]
        }
    }
}
