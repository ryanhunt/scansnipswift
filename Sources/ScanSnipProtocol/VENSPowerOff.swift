extension VENS {
    /// Automatic power-off, ScanSnap Home's "Automatic power off settings": four bytes read with
    /// `Command.getPowerOff` and written with `Command.setPowerOff`.
    ///
    /// From a capture of ScanSnap Home 4.2.0 setting the iX500 over Wi-Fi (firmware 0U00, 2026-12-03): byte 0's low
    /// seven bits are the time in 15-minute steps (1 h `04`, 2 h `08`, 4 h `10`, 8 h `20`) and bit 7 is Never (`a0`,
    /// set from 8 h). Byte 1 read `1e` throughout; its meaning is unknown, so a write keeps bytes 1-3 as read.
    /// Over USB, `GET POWOFF TIME ` answers the first two bytes and `SET POWOFF TIME ` writes them
    /// (`FujitsuUSB.PowerOff`); ScanSnap Home for Windows wrote `80` there for Never (2026-12-03).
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
        /// Any value with bit 7 set is Never (`a0` and `80` have both been written).
        public var choice: Choice? { isNever ? .never : Choice.allCases.first { $0.byte == bytes[0] } }

        /// The four bytes to write for `choice`: its byte, then bytes 1-3 as read (zero where not read).
        public func writing(_ choice: Choice) -> [UInt8] {
            var data = bytes + [UInt8](repeating: 0, count: max(0, 4 - bytes.count))
            data[0] = choice.byte
            return data
        }

        /// The two bytes to write over USB for `choice`, as ScanSnap Home for Windows wrote them (USB capture,
        /// iX500 firmware 0U00, 2026-12-03): byte 0 as `Choice.byte`, except `80` for Never (set from 8 h, where
        /// Home for macOS wrote `a0` over Wi-Fi), then `1e`. Home does not keep byte 1 as read: its macOS helper
        /// (`SshResident`, 4.2.0) writes `1e` whenever byte 0 is not `7f`, whatever it read (`usbByte1`).
        public func writingOverUSB(_ choice: Choice) -> [UInt8] {
            [choice == .never ? 0x80 : choice.byte, Self.usbByte1]
        }

        /// Byte 1 as ScanSnap Home writes it for every value it offers. Its meaning is not known; this Mac read `00`
        /// from an iX500 that Home had set to `10 1e` hours before (2026-12-03).
        public static let usbByte1: UInt8 = 0x1E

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

extension FujitsuUSB {
    /// Automatic power-off over USB, as ScanSnap Home for Windows reads and sets it on the iX500 (USB capture, firmware
    /// 0U00, 2026-12-03): SEND DIAGNOSTIC `GET POWOFF TIME `, then RECEIVE DIAGNOSTIC of 2 bytes (`VENS.PowerOff`);
    /// SEND DIAGNOSTIC `SET POWOFF TIME ` with the two bytes, with no RECEIVE after it. No setup session is needed.
    public enum PowerOff {
        /// SEND DIAGNOSTIC data that asks the setting.
        public static let get: [UInt8] = Array("GET POWOFF TIME ".utf8)
        /// The RECEIVE DIAGNOSTIC length of its answer.
        public static let replyLength = 2

        /// SEND DIAGNOSTIC data that writes `value` (`VENS.PowerOff.writingOverUSB(_:)`): 18 bytes.
        public static func set(_ value: [UInt8]) -> [UInt8] {
            precondition(value.count == 2, "The USB power-off setting is 2 bytes")
            return Array("SET POWOFF TIME ".utf8) + value
        }
    }
}
