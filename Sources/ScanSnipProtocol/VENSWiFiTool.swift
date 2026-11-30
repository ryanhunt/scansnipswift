extension VENS {
    /// Control command 0x40, which ScanSnap Manager calls EXEC WIFI TOOL CMD: the Wi-Fi setup commands that go over
    /// USB as `SETUP NET CMD` (`FujitsuUSB.NetworkSetup`), carried on the control channel instead. Only reads are
    /// here; docs/PROTOCOL-iX100-WiFi.md, "Wi-Fi setup over Wi-Fi (control 0x40)".
    ///
    /// The body is a big-endian u32 0x1000, then a 4096-byte block whose first 16 bytes are the USB command's
    /// header after its first four bytes: the opcode and, at 12, the length of data wanted, both little-endian.
    /// The ScanSnap iOS app sends opcode 0x0A this way (iX100 captures, 2026-11-27). The reply body has the same
    /// shape as the USB reply, with `00 00 10 00` in its first four bytes, so `FujitsuUSB.NetworkSetup.Reply`
    /// reads it. No Wi-Fi counterpart of `SETUP NET START` or `SETUP NET END` is known; the iOS app sends neither.
    public enum WiFiTool {
        /// The block after the length: a 16-byte header and 4080 bytes of data.
        public static let blockLength = 0x1000
        /// The body of a request or a reply: the length, then the block.
        public static let bodyLength = 4 + blockLength

        /// The first four bytes of a request and of a reply: `blockLength`, big-endian.
        static let lengthField: [UInt8] = [0, 0, 0x10, 0]

        /// The body of control command 0x40 for a read: the same header bytes as
        /// `FujitsuUSB.NetworkSetup.request(_:dataLength:)` sends over USB, with `lengthField` in place of the
        /// USB header's first four bytes, zero-padded to `bodyLength`.
        public static func request(_ opcode: FujitsuUSB.NetworkSetup.Opcode, dataLength: Int) -> [UInt8] {
            let usb = FujitsuUSB.NetworkSetup.request(opcode, dataLength: dataLength)
                .dropFirst(FujitsuUSB.NetworkSetup.commandName.count)
            let header = lengthField + usb.dropFirst(4)
            return header + [UInt8](repeating: 0, count: bodyLength - header.count)
        }

        /// Reads the scanner's answer to `request`, the whole frame with its 16-byte server header. Nil unless the
        /// body starts with `lengthField` and holds the data length it claims. A busy answer over Wi-Fi has not been
        /// seen, so one that is not `lengthField` (the USB busy reply starts with `01`) also gives nil.
        public static func reply(_ frame: [UInt8]) -> FujitsuUSB.NetworkSetup.Reply? {
            guard frame.count >= serverHeaderLength + FujitsuUSB.NetworkSetup.headerLength,
                  Array(frame[4..<8]) == magic else { return nil }
            let body = Array(frame[serverHeaderLength...])
            guard Array(body.prefix(4)) == lengthField else { return nil }
            return FujitsuUSB.NetworkSetup.Reply(body)
        }
    }
}
