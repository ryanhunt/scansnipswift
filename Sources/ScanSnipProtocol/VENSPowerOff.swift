extension VENS {
    /// Automatic power-off, ScanSnap Home's "Automatic power off settings": four bytes read with
    /// `Command.getPowerOff` and written with `Command.setPowerOff`.
    ///
    /// From a capture of ScanSnap Home 4.2.0 setting the iX500 over Wi-Fi (firmware 0U00, 2026-12-03): byte 0's low
    /// seven bits are the time in 15-minute steps (1 h `04`, 2 h `08`, 4 h `10`, 8 h `20`) and bit 7 is Never (`a0`,
    /// set from 8 h). Byte 1 read `1e` throughout; its meaning is unknown, so a write keeps bytes 1-3 as read.
    /// Over USB, `GET POWOFF TIME ` answers the first two bytes.
    public struct PowerOff: Sendable, Equatable {
        /// The bytes as read: four over Wi-Fi, two over USB.
        public let bytes: [UInt8]

        /// Nil when fewer than two bytes came back.
        public init?(data: [UInt8]) {
            guard data.count >= 2 else { return nil }
            bytes = Array(data.prefix(4))
        }

        /// True when the scanner never turns itself off.
        public var isNever: Bool { bytes[0] & 0x80 != 0 }

        /// Minutes until the scanner turns itself off when idle, or nil for Never.
        public var minutes: Int? { isNever ? nil : Int(bytes[0] & 0x7F) * 15 }

        /// The setting this is, if it is one ScanSnap Home offers for the iX500.
        public var choice: Choice? { Choice.allCases.first { $0.byte == bytes[0] } }

        /// The four bytes to write for `choice`: its byte, then bytes 1-3 as read (zero where not read).
        public func writing(_ choice: Choice) -> [UInt8] {
            var data = bytes + [UInt8](repeating: 0, count: max(0, 4 - bytes.count))
            data[0] = choice.byte
            return data
        }

        /// The values ScanSnap Home offers for the iX500, with the byte it writes for each. Only these are written.
        public enum Choice: Sendable, CaseIterable, Equatable {
            case oneHour, twoHours, fourHours, eightHours, never

            /// Byte 0 as ScanSnap Home wrote it.
            public var byte: UInt8 {
                switch self {
                case .oneHour: 0x04
                case .twoHours: 0x08
                case .fourHours: 0x10
                case .eightHours: 0x20
                case .never: 0xA0
                }
            }
        }
    }
}
