extension FujitsuUSB {
    /// The Wi-Fi setup session over USB, read-only parts: SEND DIAGNOSTIC `SETUP NET START `, then
    /// `SETUP NET CMD   ` commands each followed by RECEIVE DIAGNOSTIC (polled while the scanner is busy), then
    /// `SETUP NET END   `. Layouts from USB captures of ScanSnap Home for Windows setting up an iX500 (firmware
    /// 0U00, 2026-11-29); docs/PROTOCOL-iX500-WiFi.md, "Over USB: Wi-Fi setup and pairing". `USBScanner`'s
    /// `readNetworkSetup(listNetworks:)` sends them. Only reads are here: the join (`0x1006`) and other writes can
    /// cut the scanner off its network.
    public enum NetworkSetup {
        /// SEND DIAGNOSTIC data that opens the session (answered by 1 byte, `00`).
        public static let start: [UInt8] = Array("SETUP NET START ".utf8)
        /// SEND DIAGNOSTIC data that closes it (answered by 1 byte, `00`). Always send it.
        public static let end: [UInt8] = Array("SETUP NET END   ".utf8)
        /// The name every setup command starts with.
        public static let commandName: [UInt8] = Array("SETUP NET CMD   ".utf8)
        /// The header after `commandName`, and the header of each reply.
        public static let headerLength = 20

        /// Read opcodes seen in ScanSnap Home's captures.
        public enum Opcode: UInt32, Sendable {
            /// The setup version as text (`02.02` on the iX500); ask 16 bytes.
            case version = 0x0A
            /// A u32: the length of the settings file; ask 0 bytes.
            case settingsLength = 0x01
            /// The settings file (INI text); ask the length `settingsLength` gave.
            case settings = 0x02
            /// The scanner's network state, 560 bytes.
            case networkState = 0x07
            /// The networks the scanner sees: up to 32 entries, 1928 bytes.
            case networks = 0x06

            /// The RECEIVE DIAGNOSTIC length ScanSnap Home asks for this opcode's reply, header included (4100 for
            /// the settings file whatever its length).
            public var replyLength: Int {
                switch self {
                case .version: 36
                case .settingsLength: 24
                case .settings: 4100
                case .networkState: 580
                case .networks: 1948
                }
            }
        }

        /// SEND DIAGNOSTIC data asking the length of the host table (answered by 4 bytes, big-endian: 24).
        public static let getHostIDLength: [UInt8] = Array("GET HOSTID LEN  ".utf8)
        /// SEND DIAGNOSTIC data asking the host table itself (24 bytes with one host).
        public static let getHostIDData: [UInt8] = Array("GET HOSTID DATA ".utf8)

        /// The host table's length from the `getHostIDLength` answer: big-endian u16, then two zero bytes (`00 18
        /// 00 00` is 24). Nil if the answer is not 4 bytes.
        public static func hostTableLength(_ answer: [UInt8]) -> Int? {
            answer.count == 4 ? Int(answer[0]) << 8 | Int(answer[1]) : nil
        }

        /// The key the iX500 encodes secrets with: the Wi-Fi key in the join, and `SecKey`, `SecKeyHex` and
        /// `PwdCode` in the settings file. From thomergil/open-scansnap's notes (MIT); checked against a real
        /// passphrase (2026-11-30).
        static let secretKey: [UInt8] = Array("aQweSrTywuIoppAsFdfGuhjkslZxCcvBAnmqNweRstyuNiopaAsdPfghajKlPzxc".utf8)

        /// Decodes a secret: three decimal digits per character, each `key[i] + character + 11`, the `i`th
        /// character using `secretKey[i]` (the registration password's scheme with a longer key). Nil unless every
        /// group is three digits and gives printable ASCII. The result is a password: never log it.
        public static func decodeSecret(_ digits: String) -> String? {
            let bytes = Array(digits.utf8)
            guard bytes.count % 3 == 0, bytes.count / 3 <= secretKey.count,
                  bytes.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else { return nil }
            var characters: [UInt8] = []
            for (index, start) in stride(from: 0, to: bytes.count, by: 3).enumerated() {
                let value = bytes[start..<start + 3].reduce(0) { $0 * 10 + Int($1 - UInt8(ascii: "0")) }
                let character = value - Int(secretKey[index]) - 11
                guard (0x20...0x7E).contains(character) else { return nil }
                characters.append(UInt8(character))
            }
            return String(decoding: characters, as: UTF8.self)
        }

        /// The SEND DIAGNOSTIC data of a read: `commandName`, then the header with no payload: big-endian 16 at 0
        /// (16 plus the payload's length), the opcode at 4 and the length of data wanted at 16, little-endian.
        public static func request(_ opcode: Opcode, dataLength: Int) -> [UInt8] {
            precondition(dataLength >= 0 && dataLength <= Int(UInt32.max), "A data length is a u32")
            var header = [UInt8](repeating: 0, count: headerLength)
            header[1] = 0x10
            header.replaceSubrange(4..<8, with: littleEndian(opcode.rawValue))
            header.replaceSubrange(16..<20, with: littleEndian(UInt32(dataLength)))
            return commandName + header
        }

        /// The RECEIVE DIAGNOSTIC length for a reply carrying `dataLength` bytes of data.
        public static func receiveLength(dataLength: Int) -> Int { headerLength + dataLength }

        /// A RECEIVE DIAGNOSTIC answer to a setup command.
        public struct Reply: Sendable, Equatable {
            /// Byte 0 was `01`: the scanner is still working, so ask again with the same length.
            public let isBusy: Bool
            /// The opcode, echoed at 4 (0 while busy).
            public let opcode: UInt32
            /// The data: the length at 16 says how many bytes after the 20-byte header count.
            public let data: [UInt8]

            /// Nil if the answer is shorter than the header or than the length it claims.
            public init?(_ bytes: [UInt8]) {
                guard bytes.count >= headerLength else { return nil }
                let length = Int(readLittleEndian(bytes, at: 16))
                guard length <= bytes.count - headerLength else { return nil }
                isBusy = bytes[0] == 1
                opcode = readLittleEndian(bytes, at: 4)
                data = Array(bytes[headerLength..<headerLength + length])
            }

            /// The settings file's length, from a `settingsLength` reply.
            public var settingsLength: Int? {
                data.count >= 4 ? Int(readLittleEndian(data, at: 0)) : nil
            }

            /// The text up to the first NUL, from a `version` reply.
            public var text: String {
                String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
            }
        }

        /// One entry of the `networks` reply (60 bytes).
        public struct Network: Sendable, Equatable {
            /// The network's name (36 bytes at 0, NUL-padded).
            public let ssid: String
            /// Authentication as the scanner names it, such as `WPA2` or `OPEN` (8 bytes at 36).
            public let authentication: String
            /// Cipher as the scanner names it, such as `AES` or `NONE` (8 bytes at 44).
            public let cipher: String
            /// Signal in dBm (signed u32 at 52).
            public let signalDBm: Int
            /// 3 or 2 in the capture, falling with the signal: probably bars (u32 at 56).
            public let quality: Int

            public init(ssid: String, authentication: String, cipher: String, signalDBm: Int, quality: Int) {
                self.ssid = ssid
                self.authentication = authentication
                self.cipher = cipher
                self.signalDBm = signalDBm
                self.quality = quality
            }

            static let length = 60

            /// Reads the `networks` reply's data: a u32 count at 0 (repeated at 4), then entries from 8. Nil if
            /// the data is shorter than the count says.
            public static func list(from data: [UInt8]) -> [Network]? {
                guard data.count >= 8 else { return nil }
                let count = Int(readLittleEndian(data, at: 0))
                guard count <= (data.count - 8) / length else { return nil }
                return (0..<count).map { index in
                    let entry = Array(data[8 + index * length..<8 + (index + 1) * length])
                    return Network(
                        ssid: field(entry, 0..<36),
                        authentication: field(entry, 36..<44),
                        cipher: field(entry, 44..<52),
                        signalDBm: Int(Int32(bitPattern: readLittleEndian(entry, at: 52))),
                        quality: Int(readLittleEndian(entry, at: 56)))
                }
            }
        }

        /// The settings file (the `settings` reply): INI text in sections such as `[system]`, `[conn]`, `[wlan]`
        /// and `[ap]`, `key=value` lines ending in LF (CRLF is read too). The same key appears in several sections (`Essid` in
        /// `[wlan]` and `[ap]`). It holds the encoded Wi-Fi keys and the scanner's password: never log it.
        public struct Settings: Sendable, Equatable {
            public struct Section: Sendable, Equatable {
                public let name: String
                public let entries: [(key: String, value: String)]

                public static func == (lhs: Section, rhs: Section) -> Bool {
                    lhs.name == rhs.name && lhs.entries.elementsEqual(rhs.entries) { $0 == $1 }
                }
            }

            /// Sections in file order; lines before the first section header are dropped.
            public let sections: [Section]

            public init(text: String) {
                var sections: [Section] = []
                var name: String?
                var entries: [(key: String, value: String)] = []
                func close() {
                    if let name { sections.append(Section(name: name, entries: entries)) }
                }
                for line in text.split(whereSeparator: \.isNewline) {
                    if line.hasPrefix("["), line.hasSuffix("]") {
                        close()
                        name = String(line.dropFirst().dropLast())
                        entries = []
                    } else if let equals = line.firstIndex(of: "=") {
                        entries.append((String(line[..<equals]), String(line[line.index(after: equals)...])))
                    }
                }
                close()
                self.sections = sections
            }

            /// Reads the reply's data, up to the first NUL.
            public init(data: [UInt8]) {
                self.init(text: String(decoding: data.prefix { $0 != 0 }, as: UTF8.self))
            }

            /// The value of `key` in the first section named `section`, if both exist.
            public func value(_ key: String, in section: String) -> String? {
                sections.first { $0.name == section }?.entries.first { $0.key == key }?.value
            }

            /// An encoded value decoded (`decodeSecret`): `PwdCode` in `conn` is the scanner's password (the one Wi-Fi
            /// registration asks for), `SecKey` in `ap` the key of its own access point and in `wlan` the key of the
            /// network it joins. Nil if the key is missing, empty or not encoded. Never log the result.
            public func secret(_ key: String, in section: String) -> String? {
                guard let digits = value(key, in: section), !digits.isEmpty else { return nil }
                return NetworkSetup.decodeSecret(digits)
            }
        }

        static func littleEndian(_ value: UInt32) -> [UInt8] {
            (0..<4).map { UInt8(value >> (8 * $0) & 0xFF) }
        }

        static func readLittleEndian(_ bytes: [UInt8], at offset: Int) -> UInt32 {
            (0..<4).reduce(0) { $0 | UInt32(bytes[offset + $1]) << (8 * $1) }
        }

        static func field(_ bytes: [UInt8], _ range: Range<Int>) -> String {
            String(decoding: bytes[range].prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
