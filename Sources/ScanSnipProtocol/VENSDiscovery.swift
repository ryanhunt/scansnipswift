extension VENS {
    /// Flag in a probe asking for a discovery reply.
    public static let discoveryFlag: UInt16 = 0x0010
    /// Flag in a probe that is a heartbeat (sent from `heartbeatSourcePort`, sequence 1). Without
    /// heartbeats the scanner ends a reservation about 40 s after registration, whatever commands it gets;
    /// open-scansnap sends one at least every 10 s (ScanSnap Home sends three every ~30 s).
    public static let heartbeatFlag: UInt16 = 0x1000

    /// A 32-byte UDP probe for `discoveryPort`:
    /// `VENS | u32 sequence | host IPv4 | host MAC | u32 0 | u16 reply port | u16 flag | 6 B zero`.
    /// The scanner ignores a probe without the host's IPv4 address but answers one whose MAC is all zeros,
    /// so a broadcast discovery probe need not carry an identifier (per open-scansnap).
    public static func probe(
        hostIP: [UInt8], hostMAC: [UInt8], replyPort: UInt16, flag: UInt16 = discoveryFlag, sequence: UInt32 = 0
    ) -> [UInt8] {
        precondition(hostIP.count == 4 && hostMAC.count == 6, "An IPv4 address is 4 bytes, a MAC 6")
        return magic + bigEndian(sequence) + hostIP + hostMAC + bigEndian(UInt32(0)) + bigEndian(replyPort)
            + bigEndian(flag) + [UInt8](repeating: 0, count: 6)
    }

    /// A MAC address from text: six two-digit hexadecimal groups separated by `:` or `-`, either case. Nil for
    /// anything else.
    public static func macAddress(_ text: String) -> [UInt8]? {
        let groups = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == ":" || $0 == "-" })
        guard groups.count == 6, groups.allSatisfy({ $0.count == 2 }) else { return nil }
        let bytes = groups.compactMap { UInt8($0, radix: 16) }
        return bytes.count == 6 ? bytes : nil
    }

    /// A MAC address as text, `xx:xx:xx:xx:xx:xx` in lower case.
    public static func macAddressText(_ mac: [UInt8]) -> String {
        mac.map { ($0 < 0x10 ? "0" : "") + String($0, radix: 16) }.joined(separator: ":")
    }

    private static let v2Magic = Array("V2ss".utf8)

    /// The three probes from ScanSnap Home (docs/PROTOCOL-iX1500-WiFi.md, Search).
    public static func discoveryProbes(hostIP: [UInt8], replyPort: UInt16) -> [[UInt8]] {
        let noMAC = [UInt8](repeating: 0, count: 6)
        let v2 = probe(hostIP: hostIP, hostMAC: noMAC, replyPort: replyPort, flag: 0x1000)
        return [probe(hostIP: hostIP, hostMAC: noMAC, replyPort: replyPort),
                SSNR.probe(hostIP: hostIP, hostMAC: noMAC, replyPort: replyPort),
                v2Magic + v2.dropFirst(4)]
    }

    /// A scanner's answer to a discovery probe: 132 bytes from the iX500 and iX100 (`VENS`), 144 from the iX1500
    /// (`ssNR`), with the same fields at the same offsets up to 132 (iX1500 firmware AB00, 2026-12-06). What the
    /// iX1500's last 12 bytes hold is not known; they are not read.
    public struct Announcement: Sendable, Equatable {
        public static let length = 132

        /// The client protocol. The iX2500 can share the ssNR discovery tag with the iX1500.
        /// Its web API is separate from the iX1500 scan channel.
        public let wiFiProtocol: ScanSnapModel.WiFiProtocol

        /// The scanner's IPv4 address. Ignore a reply whose address differs from its sender.
        public let ipAddress: [UInt8]
        /// 6 on iX500 firmware 0U00, 4 on 0M00. Sent back in the registration.
        public let interfaceVersion: UInt16
        /// 0x30 on both the iX500 and the iX100, so not a model code.
        public let deviceType: UInt16
        /// The scanner's own Wi-Fi MAC address. Over USB the network state gives the same address
        /// (`USBScanner.readWiFiMACAddress()`), which links a scanner on USB to the same one on Wi-Fi (`hasMACAddress`).
        public let macAddress: [UInt8]
        /// 4 while a host is registered, 1 after power-on or unplugging USB, 2 while connected over USB
        /// (observed by ScanSnack; not fully understood; `holdStatus` has what we have seen). ScanSnap Manager's log names suggest these four bytes
        /// are set mode, Wi-Fi mode, cloud status and device status (unverified).
        public let state: UInt32
        /// For example `iX500-A0XX012345`: the model and serial number, unless renamed (ScanSnap Home can rename it;
        /// an iX500 renamed `ix500-scansnip` announced that, 2026-12-04).
        public let name: String
        /// For example `ScanSnap iX500` (trailing spaces trimmed).
        public let model: String
        /// IPv4 address of the client holding the scanner over Wi-Fi, 0.0.0.0 if none. Set from registration until
        /// the release, and back to 0.0.0.0 straight after it (iX500 0U00 and iX100 0V00, 2026-12-01); what it shows
        /// after a reservation lapses without a release is not yet known. `holder` reads it with `holdStatus`.
        public let registeredHostIP: [UInt8]
        /// 8-byte ID of the registered host. Hosts are added to the scanner's table only over USB; an
        /// ID missing from it is refused with -7. On a Mac paired by ScanSnap Home, compute the ID with
        /// `VENS.hostID(mac:)` rather than trusting this field: it has been seen naming the connected
        /// host, and what it shows when none is connected is not yet known.
        public let registeredHostID: [UInt8]

        /// Non-identifying fields of the iX2500 extension, from Home 4.2.0 and firmware 0V00.
        /// Skip the serial and selected host ID. Neither is needed for discovery.
        public struct IX2500Status: Sendable, Equatable {
            /// Home calls this RED mode and supplies the provisioned device code at session creation.
            public let requiresDeviceCode: Bool
            public let reserveMode: UInt16
            public let profileFlags: UInt8
            public let singleMode: Bool
            public let cloudMode: Bool
        }
        public let ix2500Status: IX2500Status?

        public init?(_ data: [UInt8]) {
            self.init(data, sender: nil)
        }

        /// Firmware 0V00 leaves the IPv4 field empty. Use the UDP peer in that case only.
        public init?(_ data: [UInt8], sender: [UInt8]?) {
            guard data.count >= Self.length else { return nil }
            model = asciiField(data[104..<120])
            let tag = Array(data[0..<4])
            let address = Array(data[16..<20])
            if ScanSnapModel.matching(announcedModel: model) == .iX2500 {
                guard data.count >= 164, tag == SSNR.magic || tag == v2Magic else { return nil }
                wiFiProtocol = .iX2500
                ix2500Status = IX2500Status(requiresDeviceCode: data[36] & 0x08 != 0,
                                            reserveMode: readUInt16(data, at: 144), profileFlags: data[146],
                                            singleMode: data[37] & 0x40 != 0, cloudMode: data[37] & 0x80 != 0)
                if let sender {
                    guard sender.count == 4, address == sender || address.allSatisfy({ $0 == 0 }) else { return nil }
                    ipAddress = sender
                } else {
                    ipAddress = address
                }
            } else {
                switch tag {
                case magic: wiFiProtocol = .vens
                case SSNR.magic: wiFiProtocol = .ssnr
                default: return nil
                }
                ix2500Status = nil
                ipAddress = address
            }
            interfaceVersion = readUInt16(data, at: 8)
            deviceType = readUInt16(data, at: 10)
            macAddress = Array(data[28..<34])
            state = readUInt32(data, at: 36)
            name = asciiField(data[40..<104])
            registeredHostIP = Array(data[120..<124])
            registeredHostID = Array(data[124..<132])
        }

        /// The serial number, if the scanner still has its factory name: the model's short name exactly as the
        /// announced model gives it (`iX500` for `ScanSnap iX500`), a `-`, then at least four capital letters and
        /// digits, at least one a digit. The iX500's is ten (`A0XX012345`, checked 2026-12-04). Nil for a renamed
        /// scanner: `ix500-scansnip` once gave "scansnip", and `snip` as the password, which the scanner refused.
        public var serialNumber: String? {
            guard let dash = name.firstIndex(of: "-"),
                  let shortModel = model.split(separator: " ").last, name[..<dash] == shortModel else { return nil }
            let serial = name[name.index(after: dash)...]
            guard serial.count >= 4, serial.contains(where: \.isNumber),
                  serial.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else { return nil }
            return String(serial)
        }

        /// The factory Wi-Fi password: the last four characters of the serial number. Nil when the name is not the
        /// factory one (`serialNumber`), so a renamed scanner needs `WiFiScanner.Configuration.password`.
        public var factoryPassword: String? {
            guard let serial = serialNumber, serial.count >= 4 else { return nil }
            return String(serial.suffix(4))
        }

        /// Whether this is the scanner whose Wi-Fi MAC address is `mac`, as read over USB
        /// (`USBScanner.readWiFiMACAddress()`). False for an all-zero address, which names no scanner.
        public func hasMACAddress(_ mac: [UInt8]) -> Bool {
            mac.count == 6 && mac.contains(where: { $0 != 0 }) && mac == macAddress
        }

        /// Whether a host ID is on record. All zeros and all `FF` (what an idle iX100 sends) both mean none.
        public var hasRegisteredHost: Bool {
            registeredHostID.contains { $0 != 0 } && registeredHostID.contains { $0 != 0xFF }
        }

        /// The model, if it is one this package knows.
        public var knownModel: ScanSnapModel? { ScanSnapModel.matching(announcedModel: model) }

        /// The last byte of `state`, which says how the scanner is held. Seen on 2026-12-01: `3` while a mobile
        /// registration (`Registrant.mobile`) holds it, on the iX500 (0U00) and the iX100 (0V00); when nobody does,
        /// `1` on the iX500, and `7` or `1` on an iX100 in ScanSnap Cloud mode; `5` on the iX500 during a Wi-Fi setup
        /// session over USB (a plain USB session left it at `1`), and briefly after a mobile client released it while
        /// ScanSnap Home was waiting to take it back. `4` while ScanSnap Home, a paired host, held an
        /// iX500 over Wi-Fi (ScanSnack, and Home for Windows here on 2026-12-01), and `2` while a computer held one over USB. We saw `2` on the iX100 and
        /// the iX500 while ScanSnap Home's `SshResident` held their USB interface (2026-12-01), and a Wi-Fi registration
        /// was still accepted then.
        public var holdStatus: UInt8 { UInt8(truncatingIfNeeded: state) }

        /// Who holds a scanner over Wi-Fi, as its discovery reply tells.
        public struct Holder: Sendable, Equatable {
            public enum Kind: Sendable, Equatable {
                /// A mobile registration: the ScanSnap iOS app, or a client of this package such as
                /// `WiFiScanner.standby`. Hold status `3`.
                case mobile
                /// A computer paired over USB, which only ScanSnap Home sets up: so ScanSnap Home, running on
                /// that computer. Hold status `4` (iX500 with Home for Windows, 2026-12-01).
                case pairedHost
                /// A hold status not yet understood.
                case other(UInt8)
            }

            /// The holder's IPv4 address.
            public let ipAddress: [UInt8]
            public let kind: Kind

            public init(ipAddress: [UInt8], kind: Kind) {
                self.ipAddress = ipAddress
                self.kind = kind
            }
        }

        /// Whether a computer holds the scanner over USB (hold status `2`): seen on the iX100 and the iX500 while
        /// ScanSnap Home's `SshResident` held their USB interface (2026-12-01), as ScanSnack saw on the iX500. That computer gets the
        /// Scan button until a client registers over Wi-Fi, which the scanner still accepts. Not every USB session
        /// sets it: the iX500 read `1` during a plain one and `5` during a Wi-Fi setup session.
        public var isHeldOverUSB: Bool { holdStatus == 2 }

        /// The client holding the scanner over Wi-Fi, or nil if the reply names none. Nil does not prove the
        /// scanner is free: a computer holding it over USB is not named (see `isHeldOverUSB`). Only a registration settles it
        /// (`WiFiScanner.owner()`); a Scan-button press goes to the holder.
        public var holder: Holder? {
            guard registeredHostIP.contains(where: { $0 != 0 }) else { return nil }
            let kind: Holder.Kind = switch holdStatus {
            case 3: .mobile
            case 4: .pairedHost
            case let status: .other(status)
            }
            return Holder(ipAddress: registeredHostIP, kind: kind)
        }
    }

    /// A 48-byte UDP notice from the scanner: `u32 0x30 | VENS | u32 event | 4 condition bytes | u8 counter |
    /// u8 reason`. ScanSnap Home names bytes 12-15 two sensor and two operation-panel conditions (zero in every
    /// notice seen) and reads byte 17 only for `0x11`. Each is sent three times about 0.5 s apart; the counter
    /// tells repeats apart.
    ///
    /// ScanSnap Home 4.2.0 for macOS also handles `0x10000001` (a Scan-switch variant), `0x20` (before a timeout),
    /// `0x22` (before battery saving), `0x23` (host ID registered) and `0x30` (profiles updated); none was seen
    /// from the iX500 or iX100, so they arrive as `.other`.
    public struct Notice: Sendable, Equatable {
        public enum Event: Sendable, Equatable {
            /// The Scan button (to `notificationPort` on the registered host).
            case scanButton
            /// The lid was closed, which turns the scanner off (to `notificationPort`).
            case lidClosed
            /// The lid was opened, about 10 s earlier (to `startupNoticePort`, broadcast and registered host).
            case lidOpened
            /// Event `0x11`, to the holder's `notificationPort` the moment another client takes the scanner: the
            /// holder's reservation is gone, and its heartbeats no longer keep it. ScanSnap Home drops its session.
            case taken(by: Taker)
            case other(UInt32)

            /// Who took the scanner, from byte 17 of event `0x11` (iX500, firmware 0U00, 2026-12-03).
            public enum Taker: Sendable, Equatable {
                /// `00`: a session over USB.
                case usb
                /// `01`: a mobile registration over Wi-Fi.
                case mobileRegistration
                /// `02` and `03` exist in ScanSnap Home but were not seen; meaning unknown.
                case other(UInt8)

                init(_ reason: UInt8) {
                    switch reason {
                    case 0: self = .usb
                    case 1: self = .mobileRegistration
                    default: self = .other(reason)
                    }
                }
            }

            init(_ code: UInt32, reason: UInt8) {
                switch code {
                case 0x01: self = .scanButton
                case 0x10: self = .lidClosed
                case 0x11: self = .taken(by: Taker(reason))
                case 0x21: self = .lidOpened
                default: self = .other(code)
                }
            }
        }

        public static let length = 48

        public let event: Event
        /// Restarts at 1 after power-on.
        public let counter: UInt8

        public init(event: Event, counter: UInt8) {
            self.event = event
            self.counter = counter
        }

        public init?(_ data: [UInt8]) {
            guard data.count >= Self.length, readUInt32(data, at: 0) == UInt32(Self.length),
                Array(data[4..<8]) == magic
            else { return nil }
            event = Event(readUInt32(data, at: 8), reason: data[17])
            counter = data[16]
        }
    }

    static func asciiField(_ bytes: ArraySlice<UInt8>) -> String {
        let text = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        return String(text.drop { $0 == " " }.reversed().drop { $0 == " " }.reversed())
    }
}
