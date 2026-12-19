extension FujitsuUSB {
    /// The Wi-Fi setup session over USB, read-only parts: SEND DIAGNOSTIC `SETUP NET START `, then
    /// `SETUP NET CMD   ` commands each followed by RECEIVE DIAGNOSTIC (polled while the scanner is busy), then
    /// `SETUP NET END   `. Layouts from USB captures of ScanSnap Home for Windows setting up an iX500 (firmware
    /// 0U00, 2026-11-29); docs/PROTOCOL-iX500-WiFi.md, "Over USB: Wi-Fi setup and pairing". `USBScanner`'s
    /// `readNetworkSetup(listNetworks:)` and `reapplyNetwork()` send them. The reads, and two writes, either of which
    /// can cut the scanner off its network: the join (`0x1006`), given the wrong network or key, and the address
    /// (`0x1003`), given one the network does not route. Also the name (`0x1002`, `0x100A`), and the iX100's
    /// ScanSnap Cloud sign-out (`eraseCloudTokenRequest`). No other writes.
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

        /// Encodes a secret as the settings file and the join hold it, the inverse of `decodeSecret`: each character
        /// as three decimal digits, `key[i] + character + 11`. Nil unless every character is printable ASCII and
        /// there are no more than the key's 64. The input is a password: never log it or the result.
        public static func encodeSecret(_ text: String) -> String? {
            let bytes = Array(text.utf8)
            guard bytes.count <= secretKey.count, bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
            // Key letters (65...122) plus printable ASCII plus 11 lie in 108...259: always three digits.
            return bytes.enumerated().map { index, character in
                String(Int(secretKey[index]) + Int(character) + 11)
            }.joined()
        }

        /// A WPA2 passphrase the join can carry: 8 to 63 printable ASCII characters (the 802.11 rule; the join's
        /// key field holds 63 encoded characters and a NUL). A shorter one cannot be right, so it is refused before
        /// anything is written.
        public static func isValidPassphrase(_ passphrase: String) -> Bool {
            (8...63).contains(passphrase.utf8.count) && passphrase.utf8.allSatisfy { (0x20...0x7E).contains($0) }
        }

        /// The SEND DIAGNOSTIC data of a read: `commandName`, then the header with no payload: big-endian 16 at 0
        /// (16 plus the payload's length), the opcode at 4 and the length of data wanted at 16, little-endian.
        public static func request(_ opcode: Opcode, dataLength: Int) -> [UInt8] {
            command(opcode.rawValue, dataLength: dataLength, payload: [])
        }

        /// `commandName`, the header (big-endian 16 + the payload's length at 0, the opcode at 4, `dataLength` at 16)
        /// and the payload.
        static func command(_ opcode: UInt32, dataLength: Int, payload: [UInt8]) -> [UInt8] {
            precondition(dataLength >= 0 && dataLength <= Int(UInt32.max), "A data length is a u32")
            precondition(payload.count <= 0xFFFF - 16, "A payload's length fits 16 bits with the 16")
            var header = [UInt8](repeating: 0, count: headerLength)
            header[0] = UInt8((16 + payload.count) >> 8)
            header[1] = UInt8((16 + payload.count) & 0xFF)
            header.replaceSubrange(4..<8, with: littleEndian(opcode))
            header.replaceSubrange(16..<20, with: littleEndian(UInt32(dataLength)))
            return commandName + header + payload
        }

        // MARK: The host table (computers paired for Wi-Fi)

        /// SEND DIAGNOSTIC data that empties the host table: every paired computer is removed (answered `00 00`).
        public static let clearHostIDs: [UInt8] = Array("CLR HOSTID ADATA".utf8)
        /// The RECEIVE DIAGNOSTIC length of the answer to `clearHostIDs` and `registerHostID(_:)`: `00 00`.
        public static let hostCommandReplyLength = 2

        /// Whether the answer to a host-table write means it was done: byte 0 with bit 7 masked off is zero
        /// (open-scansnap's rule). Seen on the iX500 (0U00): `00 00` done; `80 00` for `CLR` of an already empty
        /// table, which stayed empty (2026-12-01); `ff 00` for a `REG` refused, the table unchanged (2026-11-30).
        public static func hostCommandSucceeded(_ answer: [UInt8]) -> Bool {
            answer.count == hostCommandReplyLength && answer[0] & 0x7F == 0
        }

        /// SEND DIAGNOSTIC data that writes a host ID to the host table: `REG HOSTID DATA `, the 8-byte host ID
        /// (`VENS.hostID(mac:)`), 8 zero bytes; 32 bytes, as ScanSnap Home sends it after `clearHostIDs`.
        public static func registerHostID(_ hostID: [UInt8]) -> [UInt8] {
            precondition(hostID.count == 8, "A host ID is 8 bytes")
            return Array("REG HOSTID DATA ".utf8) + hostID + [UInt8](repeating: 0, count: 8)
        }

        /// The host table as `GET HOSTID DATA ` answers it: byte 0 the number of hosts, 8 bytes in all before the
        /// first host, then 16 bytes a host (the 8-byte host ID, then 8 zero bytes), as the iX500 answered with one
        /// host (2026-11-29). The iX500 refuses a second host (2026-11-30), so the layout of two is a guess. Host
        /// IDs come from a computer's hardware address: never log them.
        public struct HostTable: Sendable, Equatable {
            /// The table as read.
            public let data: [UInt8]

            public init(data: [UInt8]) { self.data = data }

            /// Byte 0, the number of hosts.
            public var count: Int? { data.first.map(Int.init) }

            /// The host IDs, when the table has the layout seen with one host (8 bytes, then `count` 16-byte
            /// records, each 8 zero bytes after its host ID, nothing else); nil otherwise.
            public var hostIDs: [[UInt8]]? {
                guard let count, data.count == 8 + 16 * count, data[1..<8].allSatisfy({ $0 == 0 }) else { return nil }
                var ids: [[UInt8]] = []
                for index in 0..<count {
                    let record = data[(8 + 16 * index)..<(8 + 16 * (index + 1))]
                    guard record.suffix(8).allSatisfy({ $0 == 0 }) else { return nil }
                    ids.append(Array(record.prefix(8)))
                }
                return ids
            }

            /// Whether `hostID` appears anywhere in the table, at any 8-byte boundary, whatever the layout.
            public func contains(_ hostID: [UInt8]) -> Bool {
                guard hostID.count == 8 else { return false }
                return stride(from: 0, through: data.count - 8, by: 8).contains { Array(data[$0..<($0 + 8)]) == hostID }
            }
        }

        // MARK: Joining a network

        /// The opcode that joins a network (a write: the scanner leaves its network for the one given and rewrites
        /// its settings file). Answered busy while it joins (3.5 s in ScanSnap Home's captures), then done with no data.
        public static let joinOpcode: UInt32 = 0x1006
        /// The RECEIVE DIAGNOSTIC length ScanSnap Home asks for the join's reply: the header alone.
        public static let joinReplyLength = 20
        /// The authentication and cipher pairs a scanner has saved after a join: `WPA2`/`AES` on the iX500, `MIX`/`AUTO`
        /// on the iX100. Only these are re-sent.
        public static let joinedSecurities: [(String, String)] = [("WPA2", "AES"), ("MIX", "AUTO")]
        /// The join's payload length.
        public static let joinPayloadLength = 248
        /// The join's result (`Reply.result`) when the scanner could not join: seen with a wrong passphrase, after
        /// about 13 s busy (ScanSnap Home capture, iX500, 2026-11-30). The scanner has saved the key it was given
        /// even so, replacing the one that worked.
        public static let joinFailedResult: UInt32 = 0x1000

        /// The join's payload: SSID (36 bytes at 0), authentication (8 at 36) and cipher (8 at 44) as text, the
        /// key already encoded (192 at 52: three digits a character, as `SecKey` holds it), each NUL-padded, then a
        /// u32 0. Nil if a field does not fit with a NUL after it, or the key is not whole three-digit groups.
        public static func joinPayload(ssid: String, authentication: String, cipher: String, encodedKey: String)
            -> [UInt8]? {
            let fields: [(String, Int)] = [(ssid, 36), (authentication, 8), (cipher, 8), (encodedKey, 192)]
            guard fields.allSatisfy({ $0.0.utf8.count < $0.1 }), !ssid.isEmpty,
                  encodedKey.utf8.count % 3 == 0, encodedKey.utf8.allSatisfy({ (48...57).contains($0) }) else {
                return nil
            }
            var payload: [UInt8] = []
            for (text, length) in fields {
                payload += Array(text.utf8) + [UInt8](repeating: 0, count: length - text.utf8.count)
            }
            payload += [0, 0, 0, 0]
            assert(payload.count == joinPayloadLength)
            return payload
        }

        /// The SEND DIAGNOSTIC data of a join: the header (big-endian 264 at 0, `06 10 00 00`, 248 at 16) and
        /// `payload`.
        public static func joinRequest(_ payload: [UInt8]) -> [UInt8] {
            precondition(payload.count == joinPayloadLength, "A join payload is 248 bytes")
            return command(joinOpcode, dataLength: payload.count, payload: payload)
        }

        /// The RECEIVE DIAGNOSTIC length for a reply carrying `dataLength` bytes of data.
        public static func receiveLength(dataLength: Int) -> Int { headerLength + dataLength }

        /// A RECEIVE DIAGNOSTIC answer to a setup command.
        public struct Reply: Sendable, Equatable {
            /// Byte 0 was `01`: the scanner is still working, so ask again with the same length.
            public let isBusy: Bool
            /// The opcode, echoed at 4 (0 while busy).
            public let opcode: UInt32
            /// The result at 8: 0 in every reply seen but one, a join with a wrong passphrase (`joinFailedResult`).
            public let result: UInt32
            /// The data: the length at 16 says how many bytes after the 20-byte header count.
            public let data: [UInt8]

            /// Nil if the answer is shorter than the header or than the length it claims.
            public init?(_ bytes: [UInt8]) {
                guard bytes.count >= headerLength else { return nil }
                let length = Int(readLittleEndian(bytes, at: 16))
                guard length <= bytes.count - headerLength else { return nil }
                isBusy = bytes[0] == 1
                opcode = readLittleEndian(bytes, at: 4)
                result = readLittleEndian(bytes, at: 8)
                data = Array(bytes[headerLength..<headerLength + length])
            }

            /// The settings file's length, from a `settingsLength` reply.
            public var settingsLength: Int? {
                data.count >= 4 ? Int(readLittleEndian(data, at: 0)) : nil
            }

            /// The u32 at the start of the data, little-endian, from a `runOpcode` reply: the program's exit status
            /// (probably). Nil if the data is shorter.
            public var exitStatus: UInt32? {
                data.count >= 4 ? readLittleEndian(data, at: 0) : nil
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

            /// The network in `networks` that `name` names: one with exactly that name, else the only name that
            /// differs from it just in the style of its apostrophes and quotes. An iPhone's hotspot is named after the
            /// device, whose name has a curly apostrophe (`’`), but the iX500 listed one such hotspot with a
            /// straight one (`27`, 2026-11-30), so a name copied from the phone would not match exactly. Join with
            /// the returned network's `ssid`, the scanner's own bytes. Nil if none matches, or if several different
            /// names match loosely. (Swift's `==` already treats composed and decomposed accents as equal.)
            public static func named(_ name: String, in networks: [Network]) -> Network? {
                if let exact = networks.first(where: { $0.ssid == name }) { return exact }
                let wanted = plainQuotes(name)
                let loose = networks.filter { plainQuotes($0.ssid) == wanted }
                guard let first = loose.first, loose.allSatisfy({ $0.ssid == first.ssid }) else { return nil }
                return first
            }

            /// `text` with typographic apostrophes and quotes made ASCII: `‘ ’ ‚ ‛ ′ ʼ` become `'`, `“ ” „ ‟ ″` become `"`.
            static func plainQuotes(_ text: String) -> String {
                String(text.map { character -> Character in
                    switch character {
                    case "\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}", "\u{2032}", "\u{02BC}": "'"
                    case "\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}", "\u{2033}": "\""
                    default: character
                    }
                })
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

            /// The join that re-applies the network these settings are for: `[wlan]`'s `Essid`, `ApAuth`, `ApCiphers`
            /// and `SecKey`, exactly as ScanSnap Home sent them when applying the same network again (the payloads were
            /// equal, 2026-11-30). Nil if there is no network or a field does not fit.
            public var rejoinPayload: [UInt8]? {
                guard let ssid = value("Essid", in: "wlan"), let authentication = value("ApAuth", in: "wlan"),
                      let cipher = value("ApCiphers", in: "wlan"), let key = value("SecKey", in: "wlan") else {
                    return nil
                }
                return NetworkSetup.joinPayload(ssid: ssid, authentication: authentication, cipher: cipher,
                                                encodedKey: key)
            }

            /// Whether `[system] WifiMode` lets a join through: 0 (join a network: the iX500 in every capture) or 2
            /// (automatic: join the saved network, else start the scanner's own access point; the iX100). Any other
            /// value, or none, is refused.
            public var joinsNetworks: Bool {
                ["0", "2"].contains(value("WifiMode", in: "system") ?? "")
            }

            /// `[wlan]`'s authentication and cipher when they are a pair a join is known to carry: `WPA2`/`AES` (the
            /// iX500, saved exactly as its join sent them) or `MIX`/`AUTO` (what the iX100 saved, 2026-11-30). Nil
            /// when the section is empty, as after Initialize, or holds anything else.
            public var savedSecurity: (authentication: String, cipher: String)? {
                guard let authentication = value("ApAuth", in: "wlan"), let cipher = value("ApCiphers", in: "wlan"),
                      NetworkSetup.joinedSecurities.contains(where: { $0 == (authentication, cipher) }) else {
                    return nil
                }
                return (authentication, cipher)
            }

            /// `[system] ScannerName`: the name discovery announces. The factory one holds the serial number: never log it.
            public var scannerName: String? { value("ScannerName", in: "system") }

            /// The factory name, `[ap] Essid` (`iX500-<serial>`, the scanner's own access point, which a rename leaves
            /// alone; Initialize set `ScannerName` back to it, 2026-11-30). It holds the serial number: never log it.
            public var factoryName: String? { value("Essid", in: "ap").flatMap { $0.isEmpty ? nil : $0 } }

            /// `[conn] ReadyNotificationPort`, the startup-notice port; nil if missing or not a port number.
            public var readyNotificationPort: UInt16? { value("ReadyNotificationPort", in: "conn").flatMap { UInt16($0) } }

            /// The name write that renames the scanner to `name` and changes nothing else: the password as the file
            /// holds it (`PwdCode`), exactly as ScanSnap Home sent it when renaming (2026-12-03). Nil if the name is
            /// not valid, the file has no password, or `PwdMode` or `PwdDisp` is not 1, the only value seen (the u32s
            /// at 76 and 132 are thought to be those two, so another value could not be carried with confidence).
            public func renamePayload(to name: String) -> [UInt8]? {
                guard value("PwdMode", in: "conn") == "1", value("PwdDisp", in: "conn") == "1",
                      let password = value("PwdCode", in: "conn") else { return nil }
                return NetworkSetup.namePayload(name: name, encodedPassword: password)
            }

            /// An encoded value decoded (`decodeSecret`): `PwdCode` in `conn` is the scanner's password (the one Wi-Fi
            /// registration asks for), `SecKey` in `ap` the key of its own access point and in `wlan` the key of the
            /// network it joins. Nil if the key is missing, empty or not encoded. Never log the result.
            public func secret(_ key: String, in section: String) -> String? {
                guard let digits = value(key, in: section), !digits.isEmpty else { return nil }
                return NetworkSetup.decodeSecret(digits)
            }
        }

        // MARK: The scanner's address on its network

        /// The opcode that sets how the scanner gets its IPv4 address (a write: it rewrites `[wlan]`'s `DhcpMode`,
        /// `IpAddress`, `IpNetmask` and `IpGateway` and takes the address at once). Answered busy about 1 s, then
        /// done with no data (ScanSnap Home for Windows, iX500 firmware 0U00, 2026-12-03).
        public static let addressOpcode: UInt32 = 0x1003
        /// The RECEIVE DIAGNOSTIC length ScanSnap Home asks for its reply: the header alone.
        public static let addressReplyLength = 20
        /// The payload's length.
        public static let addressPayloadLength = 140

        /// How the scanner gets its IPv4 address on its network.
        public enum Addressing: Sendable, Equatable {
            /// From the network's DHCP server (the file's `DhcpMode` 1, the default).
            case dhcp
            /// A fixed address, netmask and gateway, dotted-quad text (`DhcpMode` 0).
            case fixed(address: String, netmask: String, gateway: String)

            /// Nil for `.dhcp`; else why the fixed address cannot work on its own terms: each field a dotted quad, a
            /// contiguous netmask, the address neither the subnet's network nor its broadcast address, and the
            /// gateway another address in the same subnet.
            public var problem: String? {
                guard case let .fixed(address, netmask, gateway) = self else { return nil }
                guard let a = NetworkSetup.ipv4(address) else { return "the address is not a dotted quad" }
                guard let m = NetworkSetup.ipv4(netmask) else { return "the netmask is not a dotted quad" }
                guard let g = NetworkSetup.ipv4(gateway) else { return "the gateway is not a dotted quad" }
                guard m != 0, m != .max, ~m & (~m &+ 1) == 0 else { return "the netmask is not a contiguous mask" }
                guard a & ~m != 0, a & ~m != ~m else { return "the address is the subnet's network or broadcast address" }
                guard g & m == a & m, g != a, g & ~m != ~m else { return "the gateway is not another address in the subnet" }
                return nil
            }
        }

        /// The address payload, as ScanSnap Home sent it: a u32 at 0, 1 for DHCP and 0 for a fixed address, then the
        /// address, netmask and gateway as dotted-quad text in 16 bytes each (at 4, 20 and 36), NUL-padded, then 88
        /// zero bytes. For DHCP Home sent the fixed address it had set before, and the scanner wrote `0.0.0.0` into
        /// all three; `previous` carries those (the settings file's values), and empty or missing ones go as zeros.
        /// Nil if a text does not fit 15 bytes, or a fixed address has a `problem`.
        public static func addressPayload(_ addressing: Addressing,
                                          previous: (address: String, netmask: String, gateway: String) = ("", "", ""))
            -> [UInt8]? {
            let dhcp: Bool
            let texts: [String]
            switch addressing {
            case .dhcp:
                dhcp = true
                texts = [previous.address, previous.netmask, previous.gateway]
            case let .fixed(address, netmask, gateway):
                guard addressing.problem == nil else { return nil }
                dhcp = false
                texts = [address, netmask, gateway]
            }
            guard texts.allSatisfy({ $0.utf8.count < 16 }) else { return nil }
            var payload: [UInt8] = littleEndian(dhcp ? 1 : 0)
            for text in texts { payload += Array(text.utf8) + [UInt8](repeating: 0, count: 16 - text.utf8.count) }
            payload += [UInt8](repeating: 0, count: addressPayloadLength - payload.count)
            return payload
        }

        /// The SEND DIAGNOSTIC data that sets the address: the header (big-endian 156 at 0, `03 10 00 00`, 140 at 16)
        /// and `payload`.
        public static func addressRequest(_ payload: [UInt8]) -> [UInt8] {
            precondition(payload.count == addressPayloadLength, "An address payload is 140 bytes")
            return command(addressOpcode, dataLength: payload.count, payload: payload)
        }

        /// A dotted-quad IPv4 address as a big-endian u32: four decimal numbers 0 to 255, no leading zeros, nothing
        /// else. Nil otherwise.
        public static func ipv4(_ text: String) -> UInt32? {
            let parts = text.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 4 else { return nil }
            var value: UInt32 = 0
            for part in parts {
                guard (1...3).contains(part.count), part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber),
                      part.count == 1 || part.first != "0", let byte = UInt8(part) else { return nil }
                value = value << 8 | UInt32(byte)
            }
            return value
        }

        /// The network state's IPv4 address, netmask and gateway (text at 424, 440 and 456 of the `0x07` reply's
        /// data; `0.0.0.0` before joining). Nil if the state is too short.
        public static func stateAddresses(_ state: [UInt8]) -> (address: String, netmask: String, gateway: String)? {
            guard state.count >= 472 else { return nil }
            return (field(state, 424..<440), field(state, 440..<456), field(state, 456..<472))
        }

        // MARK: The scanner's name (and password)

        /// The opcode that writes the scanner's name and password (a write: it rewrites `[system] ScannerName` and
        /// `[conn]`'s `PwdMode`, `PwdCode` and `PwdDisp`). ScanSnap Home sends it, then `portOpcode`, both to rename the
        /// scanner and to change its password or startup-notice port (USB captures of Home for Windows and an iX500,
        /// firmware 0U00, 2026-11-30 and 2026-12-03). Answered done with no data.
        public static let nameOpcode: UInt32 = 0x1002
        /// The RECEIVE DIAGNOSTIC length Home asks for its reply: the header alone.
        public static let nameReplyLength = 20
        /// The payload's length.
        public static let namePayloadLength = 136
        /// The name field: text at 0, NUL-padded, up to the u32 at 76.
        static let nameFieldLength = 76
        /// The password field: the encoded password at 80 (three digits a character), NUL-padded, up to the u32 at 132.
        static let passwordFieldLength = 52

        /// Whether the scanner can take `name`: 1 to 64 characters, ASCII letters, digits and `-`, as the Wireless
        /// Setup Tool's help allows ("within 64 characters"; alphanumerics and `-`). The name is what discovery
        /// announces (64 bytes at 40) and the start of the network state. Home has been seen writing names of 14
        /// and 16 characters, letters, digits and `-`.
        public static func isValidScannerName(_ name: String) -> Bool {
            (1...64).contains(name.utf8.count) && name.utf8.allSatisfy { byte in
                (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || byte == 0x2D
            }
        }

        /// The name payload, as ScanSnap Home sent it: the name as text at 0, NUL-padded to 76; a u32 at 76 (1 in every
        /// capture, probably `PwdMode`); the password encoded as the settings file's `PwdCode` holds it, at 80,
        /// NUL-padded to 132; a u32 at 132 (1 in every capture, probably `PwdDisp`). Nil if the name is not
        /// `isValidScannerName`, or the encoded password is empty, not whole three-digit groups or does not fit with a
        /// NUL after it.
        public static func namePayload(name: String, encodedPassword: String, passwordMode: UInt32 = 1,
                                       passwordDisplay: UInt32 = 1) -> [UInt8]? {
            let password = Array(encodedPassword.utf8)
            guard isValidScannerName(name), !password.isEmpty, password.count % 3 == 0,
                  password.count < passwordFieldLength, password.allSatisfy({ (0x30...0x39).contains($0) }) else {
                return nil
            }
            let text = Array(name.utf8)
            var payload = text + [UInt8](repeating: 0, count: nameFieldLength - text.count)
            payload += littleEndian(passwordMode)
            payload += password + [UInt8](repeating: 0, count: passwordFieldLength - password.count)
            payload += littleEndian(passwordDisplay)
            assert(payload.count == namePayloadLength)
            return payload
        }

        /// The SEND DIAGNOSTIC data that writes the name: the header (big-endian 152 at 0, `02 10 00 00`, 136 at 16)
        /// and `payload`.
        public static func nameRequest(_ payload: [UInt8]) -> [UInt8] {
            precondition(payload.count == namePayloadLength, "A name payload is 136 bytes")
            return command(nameOpcode, dataLength: payload.count, payload: payload)
        }

        /// The opcode that writes the startup-notice port (`[conn] ReadyNotificationPort`), which Home sends after
        /// `nameOpcode` even when the port is unchanged (2026-12-03). Answered done with no data.
        public static let portOpcode: UInt32 = 0x100A
        /// The RECEIVE DIAGNOSTIC length Home asks for its reply: the header alone.
        public static let portReplyLength = 20
        /// The payload's length.
        public static let portPayloadLength = 516

        /// The port payload: the port at 0, u16 little-endian, then zeros (the other fields are not known, and were
        /// zero in every capture).
        public static func portPayload(port: UInt16) -> [UInt8] {
            [UInt8(port & 0xFF), UInt8(port >> 8)] + [UInt8](repeating: 0, count: portPayloadLength - 2)
        }

        /// The SEND DIAGNOSTIC data that writes the port: the header (big-endian 532 at 0, `0a 10 00 00`, 516 at 16)
        /// and `payload`.
        public static func portRequest(_ payload: [UInt8]) -> [UInt8] {
            precondition(payload.count == portPayloadLength, "A port payload is 516 bytes")
            return command(portOpcode, dataLength: payload.count, payload: payload)
        }

        // MARK: Turning ScanSnap Cloud off (iX100)

        /// The opcode ScanSnap Home sent with u32 1 just before `runOpcode` and with 0 just after (its Wi-Fi tool's
        /// Initialize on an iX500, USB capture of 2026-11-30); perhaps a maintenance mode. Answered done with no data.
        public static let maintenanceOpcode: UInt32 = 0xF001
        /// The RECEIVE DIAGNOSTIC length Home asked for its reply: the header alone.
        public static let maintenanceReplyLength = 20

        /// The SEND DIAGNOSTIC data of `maintenanceOpcode`: the header (big-endian 20 at 0, `01 f0 00 00`, 4 at 16) and
        /// u32 1 (`on`) or 0, little-endian, as in Home's capture.
        public static func maintenanceRequest(on: Bool) -> [UInt8] {
            command(maintenanceOpcode, dataLength: 4, payload: littleEndian(on ? 1 : 0))
        }

        /// The opcode that runs a program on the scanner, given its path. **This package sends it only with
        /// `eraseCloudTokenPath`**: it runs whatever it is given, so never another path.
        public static let runOpcode: UInt32 = 0xF003
        /// The RECEIVE DIAGNOSTIC length Home asked for its reply; the data is 4 bytes, the program's exit status
        /// (probably; `00 00 00 00` each time).
        public static let runReplyLength = 4100
        /// The path buffer's size: the path, a NUL, then zeros.
        public static let runPathBufferLength = 4080

        /// The program ScanSnap Home runs on the scanner (with `runOpcode`) when its Wi-Fi tool initializes an iX500.
        /// On the iX100 (firmware 0V00, 2026-12-12) it turned ScanSnap Cloud mode off: after a power cycle the Scan
        /// button stayed blue and the hardware status never set its Cloud-wait flag (`isWaitingToScan`).
        public static let eraseCloudTokenPath = "/usr/local/scanner/bin/cldcmu/erase_token"

        /// The SEND DIAGNOSTIC data that runs `eraseCloudTokenPath`, byte for byte as Home sent it: the header with
        /// big-endian 16 + the path's length at 0 (`00 39`, not the buffer's length as other writes have),
        /// `03 f0 00 00`, the path's length (41) at 16, then the path NUL-padded to `runPathBufferLength`.
        public static var eraseCloudTokenRequest: [UInt8] {
            let path = Array(eraseCloudTokenPath.utf8)
            var request = command(runOpcode, dataLength: path.count,
                                  payload: path + [UInt8](repeating: 0, count: runPathBufferLength - path.count))
            request[16] = UInt8((16 + path.count) >> 8)
            request[17] = UInt8((16 + path.count) & 0xFF)
            return request
        }

        /// Where the network state holds the scanner's own Wi-Fi MAC address, as text (`xx:xx:xx:xx:xx:xx`).
        public static let stateMACAddressRange = 304..<321

        /// The scanner's own Wi-Fi MAC address from the network state (text at 304 of the `0x07` reply's data): the
        /// one its discovery reply carries (`VENS.Announcement.macAddress`), so a scanner found on USB can be matched
        /// to the same scanner found on Wi-Fi. Nil if the state is too short or the field is not a MAC, or is all
        /// zeros.
        public static func stateMACAddress(_ state: [UInt8]) -> [UInt8]? {
            guard state.count >= stateMACAddressRange.upperBound,
                  let mac = VENS.macAddress(field(state, stateMACAddressRange)),
                  mac.contains(where: { $0 != 0 }) else { return nil }
            return mac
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
