import Foundation

/// Wire format of the ScanSnap iX1500's Wi-Fi protocol ("ssNR"). Pure values and functions, no I/O.
///
/// Layouts from elte0/scansnack (`docs/protocol-ix1500.md`, commit cf3464f, MIT) and from our captures of
/// ScanSnap Home for macOS (docs/PROTOCOL-iX1500-WiFi.md). It is the iX500's `VENS` protocol with its own magic,
/// the host's IP in the scan channel's frames, pairing with a host ID, and JSON calls for the touch panel's
/// profiles. The scan channel takes the iX500's commands (`VENS.Command`, `VENS.readImageCommand`).
///
/// Channels (the same ports as `VENS`):
/// - UDP 52217 on the scanner: discovery and heartbeat (`probe`).
/// - TCP 53219: control, one connection per command (`ControlCommand`, `JSONCall`).
/// - TCP 53218: the SCSI tunnel (`scsiFrame`, `scsiReply(frame:)`).
/// - UDP on the host: the Scan button at the port the host announces (`Notice`); profile-list changes at 53220.
public enum SSNR {
    public static let magic: [UInt8] = Array("ssNR".utf8)

    /// The port ScanSnap Home announces for the Scan button. Use another for a second client on the same computer.
    public static let homeHostPort: UInt16 = 55265
    /// The heartbeat's flag (ScanSnap Home sends it about every 0.5 s with sequence 1).
    public static let heartbeatFlag: UInt16 = 0x1000
    /// The flag of the discovery probe the iX1500 answers by unicast.
    public static let discoveryFlag: UInt16 = 0x0100

    /// Control-channel commands. Each gets its own connection to `VENS.controlPort`; send it when the 16-byte
    /// greeting arrives.
    public enum ControlCommand: UInt32, Sendable {
        /// A SCSI command on the scan channel.
        case scsi = 0x01
        /// Register this host (`registrationBody`): to pair (write profiles) or to connect (scan).
        case register = 0x11
        /// Sent by ScanSnap Home before each registration and on quitting, with 1 in the frame's extra field.
        /// It does not always answer. Meaning unknown.
        case cancel = 0x12
        /// The scanner's name: 64 bytes after the 16-byte header.
        case name = 0x13
        /// A status word after the header (3 seen; meaning unknown).
        case status = 0x30
        /// A JSON call (`JSONCall`, `jsonBody`).
        case json = 0x41
    }

    /// Sub-commands of `ControlCommand.json`.
    public enum JSONCall: UInt16, Sendable {
        /// Read the users (`conn_user`) and profiles; no body.
        case readProfiles = 0x0100
        /// Write the chosen user's profiles (with `conn_user`, as `profileWriteJSON` lays it out). ScanSnap Home
        /// sends it while connected, after each profile edit; it is also how a new user is added, while pairing.
        case writeProfiles = 0x0110
        /// Read the profile shown on the touch panel, as `{"profiles": [one], "version": 3}`; no body. ScanSnap
        /// Home asks it after the Scan-button notice to learn which tile was used.
        case panelProfile = 0x0200
        /// Announce this host (`announceJSON`); ScanSnap Home repeats it about every 10 s.
        case announce = 0x0210
        /// The announce's JSON, sent by ScanSnap Home on quitting and to cancel a pairing.
        case leave = 0x0410
        /// Select a profile before a scan started on the computer: `{"version": 1, "prof_id": ...}`.
        case selectProfile = 0x0610
        /// Show a profile on the touch panel: `{"version": 1, "prof_id": ..., "req_mode": 1}`.
        case showProfile = 0x0810
        /// Over USB only: ScanSnap Home's first call on connecting, with no JSON. Its reply carried the 4 bytes
        /// `01 00 00 00` each time seen (2026-12-07). Meaning unknown.
        case usbConnect = 0x0700
        /// Over USB only: sent with no JSON when Home connected again after the panel had switched to its user; the
        /// reply carried `00 00 00 00` (2026-12-07). Meaning unknown.
        case usbReconnect = 0x0a00
    }

    /// A frame from this host: `u32 length | ssNR | u32 command | u32 0 | 6 B MAC | u16 0 | 4 B extra | u32 0 | body`.
    /// `extra` is the host's IPv4 address on the scan channel, 1 for `cancel`, otherwise zero.
    public static func clientFrame(command: UInt32, mac: [UInt8], extra: [UInt8] = [0, 0, 0, 0],
                                   body: [UInt8] = []) -> [UInt8] {
        precondition(mac.count == 6 && extra.count == 4, "A MAC is 6 bytes, the extra field 4")
        return VENS.bigEndian(UInt32(VENS.clientHeaderLength + body.count)) + magic + VENS.bigEndian(command)
            + VENS.bigEndian(UInt32(0)) + mac + [0, 0] + extra + VENS.bigEndian(UInt32(0)) + body
    }

    /// The total length of a frame from the scanner, read from its first 8 bytes (`u32 length | ssNR`).
    public static func frameLength(header: some Collection<UInt8>) throws(VENSError) -> Int {
        let head = Array(header.prefix(8))
        guard head.count == 8 else { throw .truncated(expected: 8, actual: head.count) }
        guard Array(head[4..<8]) == magic else { throw .badMagic }
        let length = Int(VENS.readUInt32(head, at: 0))
        guard (VENS.serverHeaderLength...VENS.maximumFrameLength).contains(length) else { throw .badLength(length) }
        return length
    }

    /// A SCSI command for the scan channel, as `VENS.scsiFrame` lays it out, with the host's IPv4 address in the
    /// extra field.
    public static func scsiFrame(mac: [UInt8], hostIP: [UInt8], cdb: [UInt8], output: [UInt8] = [],
                                 inputLength: Int = 0) -> [UInt8] {
        precondition(cdb.count <= 16, "A CDB is at most 16 bytes")
        let header = VENS.bigEndian(UInt32(cdb.count)) + VENS.bigEndian(UInt32(inputLength))
            + VENS.bigEndian(UInt32(output.count)) + VENS.bigEndian(UInt32(0))
        return clientFrame(command: ControlCommand.scsi.rawValue, mac: mac, extra: hostIP,
                           body: header + cdb + [UInt8](repeating: 0, count: 16 - cdb.count) + output)
    }

    /// The scanner's answer on the scan channel: SCSI status at 12, data from 40.
    public static func scsiReply(frame: [UInt8]) throws(VENSError) -> VENS.SCSIReply {
        guard frame.count >= VENS.scsiReplyHeaderLength else {
            throw .truncated(expected: VENS.scsiReplyHeaderLength, actual: frame.count)
        }
        guard Array(frame[4..<8]) == magic else { throw .badMagic }
        return VENS.SCSIReply(status: VENS.readUInt32(frame, at: 12), data: Array(frame[VENS.scsiReplyHeaderLength...]))
    }

    /// Hardware status as ScanSnap Home asks the iX1500 for it: 0x30 bytes back. Bytes 3 and 4 are the iX500's
    /// (`VENS.hopperHasPaper`, `VENS.scanButton`); byte 16 is `PanelState`; bytes 32-39 the chosen user's host ID
    /// (`chosenHostID`).
    public static let hardwareStatus: [UInt8] = [0xC2, 0, 0, 0, 0, 0, 0, 0, 0x30, 0]

    /// StartJob as the ScanSnap iOS app sends it to the iX1500: the iX500's `D5` (`VENS.Command.startJob`) with byte 3
    /// set. With it the touch panel's sheet count starts again at each scan; with byte 3 clear it runs on from scan to
    /// scan (checked 2026-12-06, firmware AB00: 2 sheets, then 3, counted 2 and 3, where the clear byte had counted on
    /// from 29 to the 70s). 8 bytes out, 8 in, as the iX500's.
    public static let startJob: [UInt8] = [0xD5, 0, 0, 1, 8, 8]

    /// The host ID of the user chosen on the touch panel: hardware status bytes 32-39 (checked 2026-12-06: they
    /// changed to the new user's within a second of choosing it, while byte 16 read `d0`). Nil for a short reply.
    public static func chosenHostID(status: [UInt8]) -> [UInt8]? {
        status.count >= 40 ? Array(status[32..<40]) : nil
    }

    /// The marks of a Scan press on the iX1600's panel in a hardware status, for a client to compare with the status
    /// before: a mark that was clear and is set now is a press. That scanner was seen to send no Scan notice. Facts
    /// from Ariazonaa/lectoscan (`docs/protocol/ix1600-notes.md`, commit a91ca32), not yet checked on hardware by
    /// this package.
    public struct ScanRequest: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        /// Byte 4 bit 0: a short pulse at the press, which a poll can miss.
        public static let pulse = ScanRequest(rawValue: 1)
        /// Byte 14 bit 5: set from the press until the host has run a job (`D5` to `D6`).
        public static let pending = ScanRequest(rawValue: 2)

        public init(status: [UInt8]) {
            var marks: ScanRequest = []
            if status.count > 4, status[4] & 0x01 != 0 { marks.insert(.pulse) }
            if status.count > 14, status[14] & 0x20 != 0 { marks.insert(.pending) }
            self = marks
        }
    }

    /// Hardware status byte 16.
    public enum PanelState: Sendable, Equatable {
        /// `80`: no host connected.
        case idle
        /// `e0`: a host connected.
        case connected
        /// `e1`: a host is pairing (writing profiles).
        case pairing
        /// `c0`: a mode-1 client (`RegistrationMode.scanButton`, as the ScanSnap iOS app) holds the panel, which shows
        /// its one Scan button; the chosen user (bytes 32-39) is unchanged and gets the panel back when it leaves.
        /// Seen from the iOS app and from `IX1500Scanner` on a Mac (2026-12-06).
        case scanButtonClient
        /// Anything else; `d0` was seen while the panel's settings screen or its user list was open.
        case other(UInt8)

        public init(status: [UInt8]) {
            switch status.count > 16 ? status[16] : 0 {
            case 0x80: self = .idle
            case 0xE0: self = .connected
            case 0xE1: self = .pairing
            case 0xC0: self = .scanButtonClient
            case let byte: self = .other(byte)
            }
        }
    }

    /// The host ID a registration carries: the MAC shifted left 16 bits, as ScanSnap Home makes its own.
    public static func hostID(mac: [UInt8]) -> [UInt8] {
        precondition(mac.count == 6, "A MAC address is 6 bytes")
        return mac + [0, 0]
    }

    // MARK: Registration

    public enum RegistrationMode: UInt32, Sendable {
        /// Connect to scan. Refused unless this host's user is the one chosen on the touch panel.
        case connect = 0
        /// Pair, to write the profile list. End it with `connect` (ScanSnap Home's way), or with `JSONCall.leave`.
        case pair = 5
        /// The ScanSnap iOS app's registration: no panel user, no host ID, the client's name at 96. Accepted whichever
        /// user is chosen; the panel then shows "Scan to the mobile device", the name and one Scan button until the
        /// client releases (`0x12`), and goes back to the user chosen before (captured 2026-12-06).
        case scanButton = 1
    }

    /// The most bytes of name `registrationBody` writes at 96. The scanner's own limit is not known; the iOS app
    /// sent 6. This keeps a terminating zero inside the field and well short of the body's end.
    public static let registrationNameLength = 63

    /// The local date and time a registration carries.
    public struct Timestamp: Sendable, Equatable {
        public var year, month, day, hour, minute, second: Int
        /// Seconds east of UTC.
        public var utcOffset: Int

        public init(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int, utcOffset: Int) {
            (self.year, self.month, self.day, self.hour, self.minute, self.second) = (year, month, day, hour, minute, second)
            self.utcOffset = utcOffset
        }
    }

    /// The 352-byte body of `ControlCommand.register`: `01 00 1e 00`, mode at 4, the host's IPv4 address at 12, its
    /// port at 18, the local time at 68 (`u16 year`, then month, day, hour, minute and second, one byte each), the
    /// host ID at 76 and the time zone bias (`-utcOffset`, `i32`) at 84. Byte for byte as ScanSnap Home sends it.
    /// `name`, for `.scanButton` (the iOS app sends a zero host ID and its name), goes at 96 as ASCII: other
    /// characters become `?`, and it is cut at `registrationNameLength` bytes.
    public static func registrationBody(_ mode: RegistrationMode, hostIP: [UInt8], hostPort: UInt16,
                                        hostID: [UInt8], time: Timestamp, name: String = "") -> [UInt8] {
        precondition(hostIP.count == 4 && hostID.count == 8, "An IPv4 address is 4 bytes, a host ID 8")
        var body = [UInt8](repeating: 0, count: 352)
        body.replaceSubrange(0..<4, with: [0x01, 0x00, 0x1E, 0x00])
        body.replaceSubrange(4..<8, with: VENS.bigEndian(mode.rawValue))
        body.replaceSubrange(12..<16, with: hostIP)
        body.replaceSubrange(18..<20, with: VENS.bigEndian(hostPort))
        body.replaceSubrange(68..<70, with: VENS.bigEndian(UInt16(time.year)))
        body.replaceSubrange(70..<75, with: [time.month, time.day, time.hour, time.minute, time.second].map { UInt8($0) })
        body.replaceSubrange(76..<84, with: hostID)
        body.replaceSubrange(84..<88, with: VENS.bigEndian(Int32(-time.utcOffset)))
        let ascii = name.unicodeScalars.prefix(registrationNameLength).map { (0x20..<0x7F).contains($0.value) ? UInt8($0.value) : 0x3F }
        body.replaceSubrange(96..<96 + ascii.count, with: ascii)
        return body
    }

    /// The answer to a registration (u32 at 12). ScanSnap Home's were `01000000`.
    public enum RegistrationResult: Sendable, Equatable {
        case accepted
        /// `fffffff9`: this host's user is not the one chosen on the touch panel (ScanSnack's notes).
        case notChosenOnPanel
        /// `fffffffc`: the scanner is still pairing (ScanSnack's notes).
        case pairing
        case refused(UInt32)

        public init(frame: [UInt8]) {
            let status = frame.count >= 16 ? VENS.readUInt32(frame, at: 12) : 0xFFFF_FFFF
            switch status {
            case 0xFFFF_FFF9: self = .notChosenOnPanel
            case 0xFFFF_FFFC: self = .pairing
            case let value where value & 0x8000_0000 != 0: self = .refused(value)
            default: self = .accepted
            }
        }
    }

    // MARK: JSON calls

    /// The body of `ControlCommand.json`: `u32 length of the rest | u16 call | 10 B zero | u32 LE JSON length | JSON`.
    public static func jsonBody(_ call: JSONCall, json: [UInt8] = []) -> [UInt8] {
        let count = UInt32(json.count)
        let rest = VENS.bigEndian(call.rawValue) + [UInt8](repeating: 0, count: 10)
            + [UInt8(count & 0xFF), UInt8(count >> 8 & 0xFF), UInt8(count >> 16 & 0xFF), UInt8(count >> 24)] + json
        return VENS.bigEndian(UInt32(rest.count)) + rest
    }

    /// The answer to a JSON call: the 16-byte header, then the body's layout. With no JSON it is an
    /// acknowledgement, whose status (0 for done) is the u32 at 24.
    public struct JSONReply: Sendable, Equatable {
        public let call: UInt16
        /// The JSON, or nil for an acknowledgement.
        public let json: [UInt8]?
        public let status: UInt32

        public init(frame: [UInt8]) throws(VENSError) {
            guard frame.count >= 36 else { throw .truncated(expected: 36, actual: frame.count) }
            guard Array(frame[4..<8]) == magic else { throw .badMagic }
            call = VENS.readUInt16(frame, at: 20)
            status = VENS.readUInt32(frame, at: 24)
            let count = Int(frame[32]) | Int(frame[33]) << 8 | Int(frame[34]) << 16 | Int(frame[35]) << 24
            guard count > 0 else {
                json = nil
                return
            }
            guard frame.count >= 36 + count else { throw .truncated(expected: 36 + count, actual: frame.count) }
            json = Array(frame[36..<36 + count])
        }
    }

    /// `JSONCall.announce`'s (and `leave`'s) JSON, laid out as ScanSnap Home writes it.
    public static func announceJSON(hostAddress: String, userID: String, hostPort: UInt16) -> [UInt8] {
        Array("""
        {
          "host_address" : "\(hostAddress)",
          "function_level" : 2,
          "current_user_id" : "\(userID)",
          "host_port" : \(hostPort),
          "version" : 1
        }
        """.utf8)
    }

    /// A profile from `JSONCall.readProfiles` or `panelProfile`: the fields this package uses. The scanner keeps
    /// more (scan settings, description, cloud settings); write the list back from the scanner's own JSON.
    public struct Profile: Sendable, Equatable, Decodable {
        public let id: String
        public let name: String
        /// The owner: the `current_user_id` its host announces.
        public let userID: String
        public let userName: String?
        public let iconID: Int?
        public let colorID: Int?
        public let displayOrder: Int?
        /// `prof_desc`: the panel shows the chosen tile's on the Scan button.
        public var description: String? = nil
        /// `scan_info`: the tile's scan settings, one entry per document type. The panel's own changes to a tile
        /// (colour mode, sides, quality) come back here in `JSONCall.panelProfile`'s reply (iX1500, 2026-12-13).
        public var scanInfo: [ScanSettings]? = nil

        /// The settings the tile scans documents with: the `document` entry of `scan_info`, else its first.
        public var scanSettings: ScanSettings? {
            scanInfo?.first { $0.documentType == "document" } ?? scanInfo?.first
        }

        enum CodingKeys: String, CodingKey {
            case id = "prof_id", name = "prof_name", userID = "user_id", userName = "user_name", iconID = "icon_id"
            case colorID = "color_id", displayOrder = "disp_order", description = "prof_desc", scanInfo = "scan_info"
        }
    }

    /// The profile list's outline, as `readProfiles` and `panelProfile` return it.
    public struct ProfileList: Sendable, Equatable, Decodable {
        public let profiles: [Profile]
        public let version: Int?
        /// The users on the panel and which one is chosen (`readProfiles` only).
        public let users: Users?

        enum CodingKeys: String, CodingKey {
            case profiles, version, users = "conn_user"
        }

        public struct Users: Sendable, Equatable, Decodable {
            public let select: Selection?
            public let users: [User]
        }

        /// The chosen user: `id` is its host ID as 16 lowercase hexadecimal digits.
        public struct Selection: Sendable, Equatable, Decodable {
            public let id: String
            public let kind: Int?
        }

        public struct User: Sendable, Equatable, Decodable {
            public let name: String
            public let hostID: String
            public let colorID: Int?

            public init(name: String, hostID: String, colorID: Int? = nil) {
                self.name = name
                self.hostID = hostID
                self.colorID = colorID
            }

            enum CodingKeys: String, CodingKey {
                case name, hostID = "host_id", colorID = "color_id"
            }
        }
    }

    /// The users' colours the scanner takes (`color_id`), as the panel drew them (2026-12-06): 1 blue (ScanSnap
    /// Home's), 2 red, 3 yellow-orange, 4 green, 5 teal, 6 royal blue, 7 purple, 8 pink. 9 to 12 were refused with
    /// status `ffffffff`, and the panel showed `#color_id(Number:1,8):<value>#profiles[0]`.
    public static let userColorIDs: ClosedRange<Int> = 1...8

    /// A host ID as the profile list writes it: 16 lowercase hexadecimal digits.
    public static func hostIDText(mac: [UInt8]) -> String {
        hostID(mac: mac).map { String(format: "%02x", $0) }.joined()
    }

    private static let panelNameByteLimit = 29

    /// A display name for a panel user or tile. Keep it below 30 UTF-8 bytes without splitting a character.
    /// Strip apostrophes in direct input and in names a caller has already transliterated to ASCII.
    public static func panelName(_ name: String) -> String {
        let scalars = name.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0x27, 0x02BC, 0x2018, 0x2019, 0x201B, 0xFF07: false
            case 0..<0x20, 0x7F...0x9F: CharacterSet.whitespacesAndNewlines.contains(scalar)
            default: true
            }
        }
        let clean = String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return fittingPanelName(clean.precomposedStringWithCanonicalMapping)
    }

    /// Keep a trailing numbered suffix or bracketed tag visible when shortening the label in front of it.
    private static func fittingPanelName(_ name: String, adding suffix: String = "") -> String {
        let limit = panelNameByteLimit - suffix.utf8.count
        if !name.isEmpty, name.utf8.count <= limit { return name + suffix }
        var stem = name[...]
        var tag = ""
        if let space = name.lastIndex(of: " ") {
            let candidate = name[name.index(after: space)...]
            let contents = candidate.dropFirst().dropLast()
            let numbered = candidate.first == "(" && candidate.last == ")"
                && contents.utf8.allSatisfy { (48...57).contains($0) }
            let bracketed = candidate.first == "[" && candidate.last == "]"
            if !contents.isEmpty, candidate.utf8.count + 1 < limit, numbered || bracketed {
                tag = String(name[space...])
                stem = name[..<space]
            }
        }
        var prefix = ""
        var remaining = limit - tag.utf8.count
        for character in stem {
            remaining -= character.utf8.count
            if remaining < 0 { break }
            prefix.append(character)
        }
        prefix = prefix.trimmingCharacters(in: .whitespaces)
        if prefix.isEmpty { return (tag.isEmpty ? "ScanSnip" : String(tag.dropFirst())) + suffix }
        return prefix + tag + suffix
    }

    private static func availablePanelName(_ name: String, reserved: Set<String>) -> String {
        guard reserved.contains(name) else { return name }
        var number = 2
        while true {
            let candidate = fittingPanelName(name, adding: " (\(number))")
            if !reserved.contains(candidate) { return candidate }
            number += 1
        }
    }

    private static func panelTileNames(_ profiles: [PanelProfile]) -> [String] {
        var names = profiles.map { panelName($0.name) }
        // Reserve explicit labels before assigning new tags. Order by ID so moving a tile keeps its label.
        var reserved = Set(names)
        var seen = Set<String>()
        for index in profiles.indices.sorted(by: { profiles[$0].id < profiles[$1].id }) {
            let name = names[index]
            if !seen.insert(name).inserted {
                names[index] = availablePanelName(name, reserved: reserved)
                reserved.insert(names[index])
            }
        }
        return names
    }

    /// A profile this host puts on the touch panel.
    public struct PanelProfile: Sendable, Equatable {
        /// 32 uppercase hexadecimal digits; keep it the same across writes.
        public var id: String
        /// The label that appears on the tile, normalised to fit the panel.
        public var name: String {
            didSet { name = SSNR.panelName(name) }
        }
        /// The tile's picture: 1 ScanSnap Home, 2 business cards, 3 email, 7 folder, 24 receipts, 66 to 91 the
        /// letters A to Z (68 is C).
        public var iconID: Int
        private static let descriptionLimit = 48

        /// The Scan button shows the first 48 characters. Store exactly what both transports compare and write.
        public var description: String {
            didSet { description = String(description.prefix(Self.descriptionLimit)) }
        }
        /// The tile's own colour (one of `userColorIDs`), or nil for its user's. The panel draws each tile in its
        /// own colour and the user's icon in the user's (checked 2026-12-06: a pink user with a green tile).
        public var colorID: Int?
        /// The settings the panel shows on the tile (and a person can change there before a scan), or nil for
        /// ScanSnap Home's template: automatic colour and quality, both sides. A nil field keeps the template's value.
        public var scanSettings: ScanSettings?

        /// The icon for a name's first letter (A = 66 to Z = 91, either case), or nil if it starts with no letter A to Z.
        public static func letterIconID(for name: String) -> Int? {
            guard let first = name.unicodeScalars.first?.properties.uppercaseMapping.unicodeScalars.first,
                  ("A"..."Z").contains(first) else { return nil }
            return 66 + Int(first.value - UnicodeScalar("A").value)
        }

        public init(id: String, name: String, iconID: Int, description: String = "", colorID: Int? = nil,
                    scanSettings: ScanSettings? = nil) {
            self.id = id
            self.name = SSNR.panelName(name)
            self.iconID = iconID
            self.description = String(description.prefix(Self.descriptionLimit))
            self.colorID = colorID
            self.scanSettings = scanSettings
        }
    }

    /// `JSONCall.writeProfiles`' JSON for one user: the user (as `conn_user`, with the current selection) and its
    /// profiles, laid out as ScanSnap Home writes it. Each tile's settings are its `scanSettings`, else the Healthcare
    /// template's that ScanSnap Home wrote for a new profile (automatic colour and resolution, both sides).
    public static func profileWriteJSON(userName: String, userID: String, hostID: String, colorID: Int,
                                        hostAddress: String, selection: ProfileList.Selection,
                                        profiles: [PanelProfile]) -> [UInt8] {
        let userName = panelName(userName)
        let names = panelTileNames(profiles)
        func quoted(_ text: String) -> String {
            var out = "\""
            for scalar in text.unicodeScalars {
                switch scalar {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
                default: out.unicodeScalars.append(scalar)
                }
            }
            return out + "\""
        }
        let entries = profiles.enumerated().map { index, profile in
            let settings = profile.scanSettings
            return """
                {
                  "scan_info" : [
                    {
                      "service_name" : "",
                      "paper_handling" : "\(settings?.sides?.rawValue ?? "both")",
                      "doc_type" : "document",
                      "resolution" : "\(settings?.quality?.rawValue ?? "auto")",
                      "color_mode_select" : [ "auto", "color", "gray", "monochrome" ],
                      "long_page" : true,
                      "paper_handling_select" : [ "both", "single" ],
                      "resolution_select" : [ "auto", "normal", "fine", "superfine", "excellent" ],
                      "color_mode" : "\(settings?.colorMode?.rawValue ?? "auto")"
                    }
                  ],
                  "operate_limit" : 0,
                  "prof_type" : 0,
                  "prof_id" : \(quoted(profile.id)),
                  "user_name" : \(quoted(userName)),
                  "user_id" : \(quoted(userID)),
                  "feed" : "normal",
                  "scan_limit" : 0,
                  "color_id" : \(profile.colorID ?? colorID),
                  "prof_revision" : 1,
                  "prof_name" : \(quoted(names[index])),
                  "classification_type" : 1,
                  "host_address" : \(quoted(hostAddress)),
                  "isScanSnapCloud" : false,
                  "prof_desc" : \(quoted(profile.description)),
                  "use_default" : true,
                  "feed_select" : [ "normal", "continuous", "manual" ],
                  "disp_order" : \(index + 1),
                  "sdk_prof" : 0,
                  "icon_id" : \(profile.iconID)
                }
            """
        }
        let selectionKind = selection.kind.map { ",\n      \"kind\" : \($0)" } ?? ""
        return Array("""
        {
          "conn_user" : {
            "users" : [
              {
                "name" : \(quoted(userName)),
                "app_ver" : 1,
                "prof_stat" : 1,
                "scloud_user" : "",
                "host_id" : \(quoted(hostID)),
                "icon_id" : 9,
                "color_id" : \(colorID)
              }
            ],
            "select" : {
              "id" : \(quoted(selection.id))\(selectionKind)
            }
          },
          "version" : 3,
          "profiles" : [
        \(entries.joined(separator: ",\n"))
          ]
        }
        """.utf8)
    }

    /// The scanner's profile list (`readProfiles`' JSON) with one host's user and profiles (`profileWriteJSON`) merged
    /// in, for `JSONCall.writeProfiles`: the user is added if the list lacks its host ID, every other user and the
    /// chosen user stay as they are. With `updatingUser` (or `replacingProfiles`) that user's name and colour replace
    /// what it had; with `replacingProfiles` its profiles replace its old ones (all of them: one left out is
    /// removed). Without it the list's profiles are left alone (a user that is not the chosen one). Nil if either is
    /// not a profile list.
    public static func mergedProfileList(_ current: [UInt8], adding ours: [UInt8], userID: String,
                                         updatingUser: Bool = false, replacingProfiles: Bool) -> [UInt8]? {
        guard var list = (try? JSONSerialization.jsonObject(with: Data(current))) as? [String: Any],
              let mine = (try? JSONSerialization.jsonObject(with: Data(ours))) as? [String: Any],
              let mineUsers = mine["conn_user"] as? [String: Any],
              var user = (mineUsers["users"] as? [[String: Any]])?.first,
              let hostID = user["host_id"] as? String,
              let name = user["name"] as? String,
              let myProfiles = mine["profiles"] as? [[String: Any]] else { return nil }
        var users = list["conn_user"] as? [String: Any] ?? [:]
        var userList = users["users"] as? [[String: Any]] ?? []
        let otherNames = userList.filter { $0["host_id"] as? String != hostID }.compactMap { $0["name"] as? String }
        let userName = availablePanelName(panelName(name), reserved: Set(otherNames))
        user["name"] = userName
        if let index = userList.firstIndex(where: { $0["host_id"] as? String == hostID }) {
            if updatingUser || replacingProfiles {
                userList[index]["name"] = user["name"]
                userList[index]["color_id"] = user["color_id"]
            }
        } else {
            userList.append(user)
        }
        users["users"] = userList
        if users["select"] == nil { users["select"] = mineUsers["select"] }
        list["conn_user"] = users
        if replacingProfiles {
            // By the user ID given, not the profiles': writing none must still remove the user's old ones.
            let others = (list["profiles"] as? [[String: Any]] ?? []).filter { $0["user_id"] as? String != userID }
            list["profiles"] = others + myProfiles.map { profile in
                var profile = profile
                profile["user_name"] = userName
                return profile
            }
        } else if list["profiles"] == nil {
            list["profiles"] = [[String: Any]]()
        }
        if list["version"] == nil { list["version"] = 3 }
        return (try? JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .sortedKeys])).map(Array.init)
    }

    /// The scanner's profile list without one user: its entry (by host ID) and its profiles (by user ID). The chosen
    /// user is left as it is; do not remove the chosen one. Nil if it is not a profile list.
    public static func profileList(_ current: [UInt8], removingHostID hostID: String, userID: String) -> [UInt8]? {
        guard var list = (try? JSONSerialization.jsonObject(with: Data(current))) as? [String: Any],
              var users = list["conn_user"] as? [String: Any] else { return nil }
        users["users"] = (users["users"] as? [[String: Any]] ?? []).filter { $0["host_id"] as? String != hostID }
        list["conn_user"] = users
        list["profiles"] = (list["profiles"] as? [[String: Any]] ?? []).filter { $0["user_id"] as? String != userID }
        return (try? JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .sortedKeys])).map(Array.init)
    }

    /// Whether the scanner's list differs from what one host would write: its user's name or colour, and, given
    /// `profiles`, which of its tiles there are and their names, icons, colours (a tile without its own takes the
    /// user's) and descriptions. A user the list lacks counts as differing.
    public static func differs(_ list: ProfileList, hostID: String, userID: String, userName: String, colorID: Int,
                               profiles: [PanelProfile]?) -> Bool {
        guard let users = list.users?.users, let user = users.first(where: { $0.hostID == hostID }) else { return true }
        let otherNames = users.filter { $0.hostID != hostID }.map(\.name)
        let userName = availablePanelName(panelName(userName), reserved: Set(otherNames))
        if user.name != userName || user.colorID.map({ $0 != colorID }) == true { return true }
        guard let profiles else { return false }
        let ours = Dictionary(list.profiles.filter { $0.userID == userID }.map { ($0.id, $0) },
                              uniquingKeysWith: { first, _ in first })
        guard Set(ours.keys) == Set(profiles.map(\.id)) else { return true }
        return zip(profiles, panelTileNames(profiles)).contains { wanted, name in
            guard let have = ours[wanted.id] else { return true }
            return have.name != name || have.userName.map { $0 != userName } == true || have.iconID != wanted.iconID
                || have.colorID != (wanted.colorID ?? colorID) || (have.description ?? "") != wanted.description
                || wanted.scanSettings.map { settingsDiffer(have.scanSettings, $0) } == true
        }
    }

    /// Whether a tile's settings on the scanner differ from the ones wanted; a nil wanted field is not compared.
    static func settingsDiffer(_ have: ScanSettings?, _ wanted: ScanSettings) -> Bool {
        guard let have else { return true }
        return wanted.colorMode.map { $0 != have.colorMode } == true || wanted.sides.map { $0 != have.sides } == true
            || wanted.quality.map { $0 != have.quality } == true
    }

    // MARK: Notices

    /// A 48-byte notice from the scanner: `u32 length | ssNR | u32 kind | u32 0 | counter | ... | IPv4 at 20 | MAC at 24`.
    public struct Notice: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            /// Kind 1, to the chosen user's host port: Scan was pressed on the panel. Sent three times, 0.5 s
            /// apart, with the same counter. Ask `JSONCall.panelProfile` which profile it was for.
            case scanButton
            /// Kind 0x30, to UDP 53220: seen after each profile-list write.
            case profilesChanged
            /// Kind 0x11, to the host port: another user was chosen on the touch panel. The scanner then holds no
            /// profiles and waits ("Waiting for the user ... to connect") for the chosen user's host to write them.
            case userChosen
            case other(UInt32)
        }

        public let kind: Kind
        /// Shared by all notices; a repeat of one notice carries the same value.
        public let counter: UInt8

        public init?(_ bytes: [UInt8]) {
            guard bytes.count >= 48, Array(bytes[4..<8]) == SSNR.magic else { return nil }
            kind = switch VENS.readUInt32(bytes, at: 8) {
            case 1: .scanButton
            case 0x30: .profilesChanged
            case 0x11: .userChosen
            case let value: .other(value)
            }
            counter = bytes[16]
        }
    }

    // MARK: Discovery

    /// A discovery probe or heartbeat: VENS's 32-byte layout with `ssNR` (`VENS.probe`).
    public static func probe(hostIP: [UInt8], hostMAC: [UInt8], replyPort: UInt16, flag: UInt16 = discoveryFlag,
                             sequence: UInt32 = 0) -> [UInt8] {
        magic + Array(VENS.probe(hostIP: hostIP, hostMAC: hostMAC, replyPort: replyPort, flag: flag,
                                 sequence: sequence).dropFirst(4))
    }

    // MARK: Scan settings

    /// `VENS.Command.setParameters` data for the iX1500. For `.automatic` and `.longPage` with `cropsToPaper` (the
    /// default) the scanner crops each side to the paper (`croppingParameterBlock`); otherwise it is ScanSnap Home's
    /// block (`homeParameterBlock`), which brings the whole window. At 600 dpi it is always Home's block: the cropping
    /// block hung the scanner there (`wiFiParameters`). Black and white is always `blackAndWhiteParameterBlock`.
    public static func parameterBlock(_ parameters: VENS.ScanParameters) -> [UInt8] {
        if parameters.colorMode == .blackAndWhite { return blackAndWhiteParameterBlock(parameters) }
        return parameters.cropsToPaper && parameters.resolution != 600 && [.automatic, .longPage].contains(parameters.pageSize)
            ? croppingParameterBlock(parameters) : homeParameterBlock(parameters)
    }

    /// Whether a scan with `parameters` sends `E9` (`VENS.windowBlock`) before `D4`: in colour, as ScanSnap Home does.
    /// Black and white does not, as the ScanSnap iOS app (2026-12-12): its `E9` would carry a colour window.
    public static func sendsPreReadMode(_ parameters: VENS.ScanParameters) -> Bool {
        parameters.colorMode == .color
    }

    /// The settings the iX1500 is sent over Wi-Fi for `parameters`. At 600 dpi a `.longPage` becomes `.automatic`
    /// (373 mm), and the scanner does not crop: each side comes back with the whole window's width, grey backing
    /// beside the paper, cut to the sheet's length. Other resolutions, and black and white (whose window is at most
    /// 300 dpi), are sent as given.
    ///
    /// Checked from a Mac in one-button mode (firmware AB00, 2026-12-11): at 600 dpi `D4` with the long page was
    /// refused (sense 05/26/00) with cropping on and off; the cropping block at the automatic size was taken, but the
    /// first read never came and the scanner answered nothing until it was turned off and on. Home's block at the
    /// automatic size scanned both sides (5224 pixels wide) in 7.5 s. A sheet longer than 373 mm needs 300 dpi or less.
    /// What a Scan press or hold on a tile scans over Wi-Fi (`IX1500Scanner.standby`): an app can record the settings a
    /// button scan used without copying these rules.
    ///
    /// - A press scans `parameters`; a hold `onHold`, else `parameters` as a long page.
    /// - With `tile` (the tapped tile's settings, when `followsPanelSettings` is on) they replace the app's
    ///   (`ScanSettings.applied(to:)`), and `includeBacks` follows the tile's sides.
    /// - A hold without `onHold` is for a sheet longer than the automatic size, so it stays a long page: colour at
    ///   600 dpi goes at 300, as the iX1500 refuses a long page at 600 (2026-12-11), also when the tile asks for 600.
    ///   `onHold` is scanned as given (with the tile's settings).
    /// - Then `wiFiParameters`: colour at 600 dpi goes at the automatic size, uncropped.
    public static func buttonScanParameters(_ parameters: VENS.ScanParameters, includeBacks: Bool, held: Bool,
                                            onHold: VENS.ScanParameters? = nil, tile: ScanSettings? = nil)
        -> (parameters: VENS.ScanParameters, includeBacks: Bool) {
        var scan = parameters
        if held {
            if let onHold { scan = onHold } else { scan.pageSize = .longPage }
        }
        var backs = includeBacks
        if let tile {
            let followed = tile.applied(to: scan)
            scan = followed.parameters
            backs = followed.includeBacks ?? backs
        }
        if held, onHold == nil, scan.colorMode == .color, scan.resolution == 600 { scan.resolution = 300 }
        return (wiFiParameters(scan), backs)
    }

    public static func wiFiParameters(_ parameters: VENS.ScanParameters) -> VENS.ScanParameters {
        guard parameters.colorMode == .color, parameters.resolution == 600 else { return parameters }
        var sent = parameters
        if sent.pageSize == .longPage { sent.pageSize = .automatic }
        sent.cropsToPaper = false
        return sent
    }

    /// ScanSnap Home's `D4` data for the iX1500: the iX500's block (`VENS.parameterBlock`) with Home's iX1500
    /// quality byte (40) for 300 dpi, `0d` where the iX500's is `00`. Other resolutions are sent as for the iX500.
    /// The scanner sends the whole window's width, grey backing beside the paper: Home crops on the computer
    /// (2608 pixels wide at 300 dpi for every sheet, captured 2026-12-06).
    /// Colour only.
    public static func homeParameterBlock(_ parameters: VENS.ScanParameters) -> [UInt8] {
        var block = VENS.parameterBlock(parameters)
        if parameters.resolution == 300 { block[40] = 0x0D }
        return block
    }

    /// `D4` data that has the iX1500 crop each side to the paper, as the ScanSnap iOS app asks for it (captured
    /// 2026-12-06, 200 dpi, automatic size and colour). With the app's block the window was the whole 8.7 in, and
    /// the JPEGs came back 1166 × 806 and 1174 × 803 pixels for a slip; with Home's block every side is 1741 pixels
    /// wide at 200 dpi.
    ///
    /// The layout is the iX100's (`VENS.iX100ParameterBlock`) with byte 1 = 3 and byte 4 the iX500's double-feed
    /// detection. It differs from Home's block in byte 5 (1), byte 9 (`C8`), byte 10 (`80` at every resolution),
    /// and the window descriptor's `82 0B` (Home: `81` and a quality) and `01 01 01` at 22. Which of them makes the
    /// scanner crop is not known, so they are sent together. Two things differ from the app's block: one colour
    /// window (the app adds a grey one, id 1, and byte 7 `C1`, for automatic colour; the iX100's app sends one
    /// window and `80` for colour), and the height is `pageSize`'s, as in the `E9` window (the app's automatic
    /// height is `45A4`, 14.86 in; the app sends no `E9`). Byte 13 is `80` at 600 dpi, as Home sends it.
    /// Checked from a Mac at 300 dpi, long page (2026-12-09): a slip came back 1720 and 1722 pixels wide of 2608.
    /// The iX500 over Wi-Fi took it at 150, 200 and 300 dpi, automatic size and long page, and at 600 dpi at the
    /// automatic size (2026-12-12 and 12-13). Never send it to an iX1500 at 600 dpi: the scanner took it at the
    /// automatic size, then sent no image and stopped answering until turned off and on (2026-12-11), also with byte 13 `00` and without `E9`
    /// as the iOS app sends it (2026-12-12); `parameterBlock` sends Home's there.
    public static func croppingParameterBlock(_ parameters: VENS.ScanParameters) -> [UInt8] {
        precondition(parameters.isValid, "Unsupported: \(parameters.invalidReason ?? "")")
        precondition(parameters.colorMode == .color, "Black and white: blackAndWhiteParameterBlock")
        let dpi = UInt16(parameters.resolution)
        let size = parameters.pageSize.size
        var descriptor: [UInt8] = [0x00, 0x10] + VENS.bigEndian(dpi) + VENS.bigEndian(dpi) + [5, 0x82, 0x0B, 0]
        descriptor += VENS.bigEndian(size.width) + VENS.bigEndian(size.height) + [4, 0, 0, 0, 1, 1, 1]
        descriptor += [UInt8](repeating: 0, count: 48 - descriptor.count)
        return croppingBlockHeader(parameters, dpi: dpi) + descriptor
    }

    /// `D4` data for black and white made and cropped on the iX1500, as the ScanSnap iOS app asks for its Best black
    /// and white (captured 2026-12-12): the cropping block's 32 bytes (`croppingParameterBlock`, byte 13 `00`), then
    /// the iX100 app's black-and-white window (`VENS.iX100ParameterBlock`): `00 40`, the window's resolution
    /// (`ScanParameters.windowResolution`, half the pages'), `00 03 00 00`, width and height, `04`, `01 01 01 01` at 22
    /// and `06` at 28. Sent with no `E9` (`sendsPreReadMode`). At a 300 dpi window the scanner sent a clean G4 TIFF at
    /// 600 dpi, cropped to the sheet; a 600 dpi window gave broken G4 data marked 1200 dpi (never sent:
    /// `ScanParameters.blackAndWhiteResolutions`).
    ///
    /// Two things differ from the app's block. Byte 1 is 3 (both sides), where the app sent 1 and read the front only,
    /// so a sheet's sides are read as in colour (front `2n`, back `2n + 1`). The height is `pageSize`'s, as in the
    /// colour cropping block (the app's automatic height is `45A4`, ours `44DC`).
    ///
    /// Checked from a Mac in one-button mode (firmware AB00, 2026-12-12), one marked sheet each: 600 dpi pages at the
    /// automatic size and as a long page, 400 and 300 dpi as a long page. Both sides came back each time as clean G4
    /// TIFFs at the pages' resolution, cropped to the sheet and at its own length (3488 × 2490 at 600 dpi).
    public static func blackAndWhiteParameterBlock(_ parameters: VENS.ScanParameters) -> [UInt8] {
        precondition(parameters.isValid, "Unsupported: \(parameters.invalidReason ?? "")")
        precondition(parameters.colorMode == .blackAndWhite, "Colour: parameterBlock")
        let dpi = UInt16(parameters.windowResolution)
        let size = parameters.pageSize.size
        var descriptor: [UInt8] = [0x00, 0x40] + VENS.bigEndian(dpi) + VENS.bigEndian(dpi) + [0, 0x03, 0, 0]
        descriptor += VENS.bigEndian(size.width) + VENS.bigEndian(size.height) + [4, 0, 0, 0, 1, 1, 1, 1, 0, 0, 6]
        descriptor += [UInt8](repeating: 0, count: 48 - descriptor.count)
        return croppingBlockHeader(parameters, dpi: dpi) + descriptor
    }

    /// The 32 bytes before the window in the iOS app's blocks, for a window of `dpi`.
    private static func croppingBlockHeader(_ parameters: VENS.ScanParameters, dpi: UInt16) -> [UInt8] {
        var block = [UInt8](repeating: 0, count: 32)
        block[1] = 3
        block[2] = 1
        block[3] = 1
        block[4] = parameters.detectsDoubleFeed ? 0xD0 : 0x00
        block[5] = 1
        block[6] = 0xC1
        block[7] = 0x80
        block[8] = parameters.removesBlankPages ? 0xE0 : 0x80
        block[9] = 0xC8
        block.replaceSubrange(10...12, with: [0x80, 0x80, 0x80])
        block[13] = dpi == 600 ? 0x80 : 0x00
        block[31] = 0x30
        return block
    }
}
