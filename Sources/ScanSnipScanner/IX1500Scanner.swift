import Foundation
import ScanSnipProtocol

/// A client for the ScanSnap iX1500 over Wi-Fi that owns a user on the scanner's touch panel and scans when Scan is
/// pressed on one of that user's profiles. The user and its profiles are written to the scanner beforehand (pairing,
/// `SSNR.JSONCall.writeProfiles`); this client connects as that user and stands by.
///
/// The session follows ScanSnap Home for macOS (docs/PROTOCOL-iX1500-WiFi.md): connect (`INQUIRY`, page `F0`, `E7`
/// and hardware status on the scan channel; name, profiles, announce and registration on the control channel), then
/// hardware status every 250 ms, the announce every 10 s and a UDP heartbeat. On the Scan notice it asks which
/// profile the panel shows (`panelProfile`) and scans the iX500's way (`D5` ... `D6`) on the same connection.
///
/// The scanner accepts the registration only while this user is the one chosen on the touch panel; until then
/// `standby()` reports `.waitingForPanel` and tries again.
///
/// `Configuration.Mode.scanButton` works as the ScanSnap iOS app does instead: no panel user, no tiles, no pairing.
/// It registers in mode 1 with the identity's name, the panel shows "Scan to the mobile device" and one Scan button
/// during registration. `standby()` waits for a press. `scan(onPage:)` starts the job directly.
///
/// The iX1600 (`DiscoveredScanner.wiFiProtocol` `.ssnr`) is driven the same way, from public information only: it is
/// not yet checked on hardware (`ScanSnapModel.iX1600.untestedWarning`), so show the user that warning first. It was
/// seen to send no Scan notice, so on that model `standby()` also takes a press from the hardware status
/// (`SSNR.ScanRequest`). A press already waiting when standing by starts feeds nothing.
public actor IX1500Scanner {
    /// Who this client is on the scanner. Keep it: the scanner's user and profiles name it.
    public struct Identity: Sendable, Equatable, Codable {
        /// A locally administered MAC address, sent in every frame. The host ID is made from it (`SSNR.hostID`).
        public var mac: [UInt8]
        /// The user's ID: 32 hexadecimal digits, the profiles' `user_id`.
        public var userID: String
        /// The UDP port the scanner sends the Scan notice to.
        public var hostPort: UInt16
        /// The user's name on the touch panel, normalised to fit the panel.
        public var name: String {
            didSet { name = SSNR.panelName(name) }
        }
        /// The user's colour on the touch panel, for its icon and for every tile without its own: one of
        /// `SSNR.userColorIDs` (1 blue, ScanSnap Home's; 2 red; 3 yellow-orange; 4 green; 5 teal; 6 royal blue;
        /// 7 purple; 8 pink).
        public var colorID: Int

        /// A new identity: a random locally administered MAC and a random user ID. Keep it (it is `Codable`): the
        /// scanner's user and profiles name it, and a lost identity leaves a user on the panel nobody answers for.
        public static func generate(name: String, colorID: Int = 1, hostPort: UInt16 = 55266) -> Identity {
            var mac = (0..<6).map { _ in UInt8.random(in: 0...255) }
            mac[0] = mac[0] & 0xFC | 0x02
            let userID = UUID().uuidString.filter(\.isHexDigit).uppercased()
            return Identity(mac: mac, userID: userID, hostPort: hostPort, name: name, colorID: colorID)
        }

        public init(mac: [UInt8], userID: String, hostPort: UInt16, name: String, colorID: Int = 1) {
            precondition(mac.count == 6, "A MAC address is 6 bytes")
            self.mac = mac
            self.userID = userID
            self.hostPort = hostPort
            self.name = SSNR.panelName(name)
            self.colorID = colorID
        }

        enum CodingKeys: String, CodingKey {
            case mac, userID = "user_id", hostPort = "host_port", name, colorID = "color_id"
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let text = try container.decode(String.self, forKey: .mac).filter(\.isHexDigit)
            let mac = stride(from: 0, to: text.count, by: 2).compactMap { offset -> UInt8? in
                let start = text.index(text.startIndex, offsetBy: offset)
                return UInt8(text[start..<text.index(start, offsetBy: 2, limitedBy: text.endIndex)!], radix: 16)
            }
            guard text.count == 12, mac.count == 6 else {
                throw DecodingError.dataCorruptedError(forKey: .mac, in: container, debugDescription: "not a MAC address")
            }
            self.mac = mac
            userID = try container.decode(String.self, forKey: .userID)
            hostPort = try container.decode(UInt16.self, forKey: .hostPort)
            name = SSNR.panelName(try container.decode(String.self, forKey: .name))
            colorID = try container.decodeIfPresent(Int.self, forKey: .colorID) ?? 1
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(mac.map { String(format: "%02x", $0) }.joined(), forKey: .mac)
            try container.encode(userID, forKey: .userID)
            try container.encode(hostPort, forKey: .hostPort)
            try container.encode(name, forKey: .name)
            try container.encode(colorID, forKey: .colorID)
        }
    }

    public struct Configuration: Sendable {
        /// How the client appears on the touch panel.
        public enum Mode: Sendable, Equatable {
            /// A user of its own with tiles (`profiles`), as ScanSnap Home for a computer: `addUser()` first, and
            /// Scan comes here only while that user is chosen on the panel.
            case panelUser
            /// As the ScanSnap iOS app: the panel shows one Scan button and the identity's name while this client
            /// holds the scanner, and goes back to the chosen user when it leaves. Both `scan(onPage:)` and
            /// `standby()` skip pairing and profiles. The identity's colour and user ID are unused.
            case scanButton
        }

        public var identity: Identity
        public var mode: Mode = .panelUser
        /// The tiles this user shows on the touch panel. The scanner keeps only the chosen user's profiles and drops
        /// them when another user is chosen, so they are written again whenever this user is chosen.
        public var profiles: [SSNR.PanelProfile]
        /// The scan settings. The iX1500 scans colour and both sides at 300 dpi, the only resolution checked on
        /// hardware. The page size is `.longPage` (863 mm): with the automatic size (373 mm) a longer sheet, such as a
        /// receipt, stops the scan with a jam (sense 3/80/01) instead of being cut, and in `.scanButton` mode a hold of
        /// Scan does not reach the host. Shorter sheets still come back at their own length (checked 2026-12-06; a
        /// long page's JPEG is cut to the sheet). A hold on a tile scans a long page whatever this says, unless
        /// `standby(onHold:)` names its own settings. At 600 dpi the scanner takes neither a long page nor cropping,
        /// so a scan there is sent at the automatic size, uncropped (`SSNR.wiFiParameters`), and a hold scans a long
        /// page at 300 dpi.
        ///
        /// `colorMode` `.blackAndWhite` has the scanner make G4 TIFFs cropped to the paper, as the ScanSnap iOS app gets
        /// them: `resolution` is then the pages' (300, 400 or 600) and the window is sent at half of it
        /// (`SSNR.blackAndWhiteParameterBlock`). `.panelUser` mode scans the same settings.
        public var parameters = VENS.ScanParameters(pageSize: .longPage)
        /// Whether backs are returned as pages (blank backs too: blank-page removal is off).
        public var includeBacks = true
        /// In `.panelUser` mode, whether a scan from a tile follows the settings chosen for it on the panel
        /// (`SSNR.Profile.scanSettings`, `SSNR.ScanSettings.applied(to:)`): one side or both, colour or black and
        /// white, and the quality's resolution, in place of `parameters` and `includeBacks`. Grey and automatic
        /// values keep the app's. The tile's settings come with `.scanStarted` either way.
        public var followsPanelSettings = true
        public var commandTimeout: Duration = .seconds(10)
        public var readTimeout: Duration = .seconds(60)
        /// Between hardware-status reads while standing by, as ScanSnap Home polls.
        public var statusInterval: Duration = .milliseconds(250)
        public var announceInterval: Duration = .seconds(10)
        public var heartbeatInterval: Duration = .milliseconds(500)
        /// Between registrations while another user is chosen on the panel.
        public var retryInterval: Duration = .seconds(3)

        public init(identity: Identity, profiles: [SSNR.PanelProfile]) {
            self.identity = identity
            self.profiles = profiles
        }
    }

    public enum Event: Sendable {
        /// Registered. In `.panelUser` mode `.chosenOnPanel` or `.notChosenOnPanel` follows at once: the scanner
        /// can accept the registration while another user is chosen on the touch panel (seen with ScanSnap Home's
        /// user chosen, 2026-12-11), and Scan on the panel then goes to that user's host, not here.
        case connected
        /// The scanner refused the registration because another user is chosen on the touch panel, or the panel is
        /// busy (`ScannerError.panelBusy`: another host connected or pairing, a Scan-button client, its user list
        /// open), so nothing was registered. Choose this user there, or free the panel; the client keeps trying
        /// every `retryInterval`. Reported once per wait.
        case waitingForPanel
        /// This user was chosen on the panel and its profiles were written to the scanner.
        case profilesWritten
        /// This user is the one chosen on the touch panel: Scan on one of its profiles comes here. Sent once right
        /// after `.connected` if it is chosen then, and whenever the panel chooses it later (the client then connects
        /// again and writes its profiles, `.profilesWritten`). `.panelUser` mode only.
        case chosenOnPanel
        /// Another user is chosen on the touch panel, so Scan there goes to that user's host; choose this user on the
        /// panel. Sent once right after `.connected` if another user is chosen then, and whenever the panel chooses
        /// another later. `.panelUser` mode only.
        case notChosenOnPanel
        /// The hardware status changed (0x30 bytes); for learning what the scanner reports.
        case statusChanged([UInt8])
        /// A notice from the scanner (each one once, not its repeats).
        case notice(SSNR.Notice)
        /// Scan was pressed with this profile on the panel (nil if the scanner named none).
        case scanButton(SSNR.Profile?)
        /// The profile belongs to another user, so nothing was scanned.
        case notOurProfile(SSNR.Profile?)
        /// A scan began: from this profile, or nil in `.scanButton` mode. `held` when Scan was held for 3 s or more
        /// (the button turns yellow): the scan then uses `standby(onHold:)`'s settings, or by default
        /// `Configuration.parameters` as a long page. `longPage` when the job is a long-page one (`PageSize.longPage`):
        /// after a hold by default, and on every scan with the default parameters. As
        /// `WiFiScanner.StandbyEvent.scanStarted`. Only a tile's Scan can be held: in `.scanButton` mode a hold reads as
        /// a press.
        case scanStarted(SSNR.Profile?, longPage: Bool, held: Bool)
        case page(WiFiScanner.Page)
        /// The scan ended: nil when the feeder ran empty, else why it stopped. Standing by goes on.
        case scanEnded((any Error)?)
    }

    private let transport: any VENSTransport
    private let configuration: Configuration
    private var hostIP: [UInt8] = [0, 0, 0, 0]
    /// Whether a press is also read from the hardware status: only on the iX1600, by its INQUIRY. The iX1500 sends a
    /// notice, and taking its status as well could scan twice for one press.
    private var readsPressFromStatus = false
    private var mac: [UInt8] { configuration.identity.mac }

    public init(transport: any VENSTransport, configuration: Configuration) {
        self.transport = transport
        self.configuration = configuration
    }

    /// A client for reads that need no panel user of its own (`readInfo()`, `readStatus()`): a made-up identity and
    /// no profiles. `addUser()` and `standby()` need the identity kept from one run to the next.
    public init(transport: any VENSTransport) {
        self.init(transport: transport,
                  configuration: Configuration(identity: .generate(name: "ScanSnip"), profiles: []))
    }

    // MARK: Reads

    /// Reads INQUIRY (product, firmware) and the page counters (`D9`, which ScanSnap Home also reads). Needs no
    /// registration, so it works whichever user is chosen on the panel and leaves the panel alone; status is nil
    /// (the iX1500 has no battery). The iX1500 (firmware AB00, 2026-12-06) gave the same count three times, then
    /// zeros. Not while standing by.
    public func readInfo() async throws -> WiFiScanner.Info {
        try await withScanChannel { stream in
            let identity = try await self.command(stream, VENS.Command.inquiry, inputLength: 0x60)
            let count = try await self.command(stream, VENS.Command.counters, inputLength: 0x20)
            return WiFiScanner.Info(status: nil, inquiry: identity.isGood ? VENS.Inquiry(data: identity.data) : nil,
                                    counters: count.isGood ? VENS.PageCounters(data: count.data) : nil)
        }
    }

    /// What `readStatus()` reports: the iX1500's answer to `WiFiScanner.owner()`. On this scanner the panel, not a
    /// registration, decides which computer gets Scan: the chosen user's.
    public struct Status: Sendable, Equatable {
        /// The panel's state (hardware status byte 16).
        public let panel: SSNR.PanelState
        /// The host ID of the user chosen on the panel (hardware status bytes 32-39), nil if none (all zeros).
        public let chosenHostID: [UInt8]?
        /// Whether the feeder holds paper (hardware status byte 3), nil if the status was short.
        public let hopperHasPaper: Bool?
        /// The panel's users (`conn_user`), empty when the scanner leaves the list out. Names and host IDs only:
        /// the profile list also carries ScanSnap Cloud tokens, which are never kept.
        public let users: [SSNR.ProfileList.User]
        /// The user this client's identity names, if the scanner lists it.
        public let thisUser: SSNR.ProfileList.User?
        /// The 0x30 bytes of hardware status, for diagnosis.
        public let hardwareStatus: [UInt8]

        /// The user chosen on the panel, if the scanner lists it.
        public var chosenUser: SSNR.ProfileList.User? {
            guard let id = chosenHostID.map(Self.hex) else { return nil }
            return users.first { $0.hostID == id }
        }

        /// Whether this client's user is the one chosen on the panel, so Scan on its tiles comes here.
        public var isThisUserChosen: Bool { thisUser != nil && chosenUser == thisUser }

        static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
    }

    /// Reads who is chosen on the touch panel and the users it lists, with the hardware status and the profile list
    /// (sub `0x0100`), neither of which needs a registration. Not while standing by.
    public func readStatus() async throws -> Status {
        try await withScanChannel { stream in
            let status = try await self.command(stream, SSNR.hardwareStatus, inputLength: 0x30)
            guard status.isGood else { throw ScannerError.unexpectedStatus("hardware status", status.status) }
            let users: [SSNR.ProfileList.User]
            if let text = try await self.json(.readProfiles).json {
                users = try JSONDecoder().decode(SSNR.ProfileList.self, from: Data(text)).users?.users ?? []
            } else {
                users = []
            }
            let ours = SSNR.hostIDText(mac: self.mac)
            let chosen = SSNR.chosenHostID(status: status.data).flatMap { $0.contains { $0 != 0 } ? $0 : nil }
            return Status(panel: SSNR.PanelState(status: status.data), chosenHostID: chosen,
                          hopperHasPaper: VENS.hopperHasPaper(status.data), users: users,
                          thisUser: users.first { $0.hostID == ours }, hardwareStatus: status.data)
        }
    }

    /// Runs `body` on a scan channel, opened as ScanSnap Home opens it, with this host's address learned first.
    private func withScanChannel<T: Sendable>(_ body: (any VENSStream) async throws -> T) async throws -> T {
        guard !running else { throw ScannerError.alreadyScanning }
        running = true
        defer { finishOperation() }
        let socket = try await transport.datagramSocket(port: VENS.discoveryPort)
        hostIP = socket.localIPv4
        await socket.close()
        return try await onScanChannel(body)
    }

    /// One channel within an operation that already owns the client and knows its local address.
    private func onScanChannel<T: Sendable>(_ body: (any VENSStream) async throws -> T) async throws -> T {
        let stream = try await openScanChannel()
        do {
            let result = try await body(stream)
            await stream.close()
            return result
        } catch {
            await stream.close()
            throw error
        }
    }

    /// One explicit app-initiated job. In `.scanButton` mode, temporarily register as a mobile client
    /// on an idle scanner with paper loaded. Never wait for a press or read or write profiles.
    /// Checked from a Mac on the iX1500, firmware AB00, 2026-12-16.
    /// The default `.panelUser` mode retains the experimental unregistered attempt, which the iX1500
    /// refused at StartJob (2026-12-15). Neither mode falls back to the other.
    ///
    /// Delivers pages in order. Return promptly from onPage. Cancel the calling task to abort,
    /// or use stopAfterCurrentSheet() to finish the current sheet. Returns after channel cleanup.
    public func scan(onPage: @Sendable (WiFiScanner.Page) async throws -> Void) async throws {
        try Task.checkCancellation()
        let parameters = SSNR.wiFiParameters(configuration.parameters)
        if let reason = parameters.invalidReason { throw ScannerError.commandFailed(reason, nil) }
        if configuration.mode == .scanButton {
            return try await mobileScan(parameters, onPage)
        }
        try await withScanChannel { stream in
            try await self.checkPanel(stream, expecting: .idle, requirePaper: false)
            try Task.checkCancellation()
            try await self.scanJob(stream, parameters, includeBacks: self.configuration.includeBacks,
                                   registered: false, onPage)
        }
    }

    private func checkPanel(_ stream: any VENSStream, expecting panel: SSNR.PanelState,
                            requirePaper: Bool) async throws {
        let status = try await command(stream, SSNR.hardwareStatus, inputLength: 0x30)
        guard status.isGood else { throw ScannerError.unexpectedStatus("hardware status", status.status) }
        if panel == .idle, status.data.count == 0x30 {
            let state = SSNR.PanelState(status: status.data)
            if state != .idle { throw ScannerError.panelBusy(state) }
        }
        guard status.data.count == 0x30, SSNR.PanelState(status: status.data) == panel else {
            throw ScannerError.unexpectedReply("iX1500: cannot confirm the panel is \(panel)")
        }
        if requirePaper, VENS.hopperHasPaper(status.data) != true { throw ScannerError.noSheet }
    }

    private func mobileScan(_ parameters: VENS.ScanParameters,
                            _ onPage: @Sendable (WiFiScanner.Page) async throws -> Void) async throws {
        guard !running else { throw ScannerError.alreadyScanning }
        running = true
        defer { finishOperation() }
        let socket = try await transport.datagramSocket(port: VENS.discoveryPort)
        hostIP = socket.localIPv4
        var heartbeat: Task<Void, Never>?
        do {
            // Mode 1 can take the panel from a connected computer. Check first, then verify the
            // mobile panel on the job channel before StartJob. A button notice never triggers a feed.
            try await onScanChannel { try await self.checkPanel($0, expecting: .idle, requirePaper: true) }
            try Task.checkCancellation()
            heartbeat = startHeartbeat(socket)
            try await registerForScanButton()
            try Task.checkCancellation()
            try await prepareMobileSession()
            try await onScanChannel { stream in
                try await self.checkPanel(stream, expecting: .scanButtonClient, requirePaper: true)
                try Task.checkCancellation()
                try await self.scanJob(stream, parameters, includeBacks: self.configuration.includeBacks,
                                       registered: true, onPage)
            }
        } catch {
            if reservationPending { await Task { await self.leave() }.value }
            heartbeat?.cancel()
            await socket.close()
            throw error
        }
        await Task { await self.leave() }.value
        heartbeat?.cancel()
        await socket.close()
    }

    /// Connects and stands by until the stream is cancelled, then leaves as ScanSnap Home does on quitting. Ends
    /// with an error if the scanner stops answering.
    ///
    /// `onHold` is the scan for a tile's Scan held 3 s (the button turns yellow). Without it, a hold scans
    /// `Configuration.parameters` as a long page. With it, a hold scans exactly those settings, so pass a long page
    /// there unless the sheet is known to be short: the automatic size jams on a longer one. A press always scans
    /// `Configuration.parameters`; `.scanStarted`'s `held` tells them apart. In `.scanButton` mode a hold reads as a
    /// press, so `onHold` is not used there. `Configuration.includeBacks` applies to both. Both jobs go through
    /// `SSNR.wiFiParameters`: at 600 dpi a long page is sent as the automatic size and nothing is cropped; the hold
    /// made from `Configuration.parameters` at 600 dpi colour is a long page at 300 dpi instead.
    /// With `oneBatch`, leave after the first scan attempt, including a reported scan error.
    public func standby(onHold: VENS.ScanParameters? = nil, oneBatch: Bool = false) -> AsyncThrowingStream<Event, any Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Event.self, throwing: (any Error).self)
        if let reason = onHold?.invalidReason {
            continuation.finish(throwing: ScannerError.commandFailed(reason, nil))
            return stream
        }
        guard !running else {
            continuation.finish(throwing: ScannerError.alreadyScanning)
            return stream
        }
        running = true
        let jobs = ButtonParameters(press: configuration.parameters, onHold: onHold, oneBatch: oneBatch)
        let task = Task { await self.runStandby(jobs, continuation) }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// What `addUser()` did.
    public enum AddUserResult: Sendable, Equatable {
        /// The user was written to the scanner; choose it on the touch panel to use it.
        case added
        /// The scanner already lists a user with this identity's host ID; nothing was written.
        case alreadyAdded
    }

    /// Adds this identity's user to the scanner's touch panel, as ScanSnap Home adds a computer: a pairing
    /// registration and a profile-list write with every user the scanner lists plus this one, the chosen user left
    /// unchanged. Its profiles are not written now (the scanner keeps only the chosen user's, so they would show
    /// on another user's panel); `standby()` writes them once the user is chosen on the panel.
    ///
    /// Quit ScanSnap Home first, and leave the panel's settings screen closed: the scanner pairs with one computer
    /// at a time. Not while standing by.
    public func addUser() async throws -> AddUserResult {
        try checkColor()
        return try await panelSession("Add user") { stream, list, selection in
            let hostID = SSNR.hostIDText(mac: self.mac)
            if list.users?.users.contains(where: { $0.hostID == hostID }) == true { return .alreadyAdded }
            try await self.pairedWrite(stream, "Add user") { fresh in
                try self.mergedProfiles(fresh, selection: selection, updatingUser: false, writingOurs: false)
            }
            return .added
        }
    }

    /// What `updateUser()` did.
    public enum UpdateUserResult: Sendable, Equatable {
        /// The user's name or colour, or its tiles, were written.
        case updated
        /// The scanner already held them as configured; nothing was written.
        case unchanged
    }

    /// Writes this identity's name and colour to its user on the panel, and its configured tiles if the user is the
    /// chosen one (the scanner holds no other user's tiles; `standby()` writes them when the user is chosen). Use it
    /// after renaming the user (`Identity.name`) or changing, renaming or removing tiles (`Configuration.profiles`).
    /// Throws if the scanner does not list the user (`addUser()` first). Not while standing by; quit ScanSnap Home.
    public func updateUser() async throws -> UpdateUserResult {
        try checkColor()
        return try await panelSession("Update user") { stream, list, selection in
            let hostID = SSNR.hostIDText(mac: self.mac)
            guard list.users?.users.contains(where: { $0.hostID == hostID }) == true else {
                throw ScannerError.commandFailed("Update user: the scanner does not list this user; add it first", nil)
            }
            let chosen = selection.id == hostID
            guard self.needsWrite(list, includingProfiles: chosen) else { return .unchanged }
            try await self.pairedWrite(stream, "Update user") { fresh in
                try self.mergedProfiles(fresh, selection: selection, updatingUser: true, writingOurs: chosen)
            }
            return .updated
        }
    }

    /// What `removeUser()` did.
    public enum RemoveUserResult: Sendable, Equatable {
        /// The user and its tiles were taken off the panel.
        case removed
        /// The scanner does not list the user; nothing was written.
        case notOnPanel
    }

    /// Takes this identity's user, and its tiles, off the touch panel: the scanner's list written back without
    /// them. Refused while the user is the chosen one; choose another user on the panel first. Not while standing
    /// by; quit ScanSnap Home.
    public func removeUser() async throws -> RemoveUserResult {
        try await panelSession("Remove user") { stream, list, selection in
            let hostID = SSNR.hostIDText(mac: self.mac)
            guard list.users?.users.contains(where: { $0.hostID == hostID }) == true else { return .notOnPanel }
            guard selection.id != hostID else {
                throw ScannerError.commandFailed("Remove user: the user is chosen on the panel; choose another first", nil)
            }
            try await self.pairedWrite(stream, "Remove user") { fresh in
                guard let without = SSNR.profileList(fresh, removingHostID: hostID,
                                                     userID: self.configuration.identity.userID) else {
                    throw ScannerError.unexpectedReply("Remove user: not the expected JSON")
                }
                return without
            }
            let after = try await json(.readProfiles).json
                .map { try JSONDecoder().decode(SSNR.ProfileList.self, from: Data($0)) }
            guard after?.users?.users.contains(where: { $0.hostID == hostID }) != true else {
                throw ScannerError.commandFailed("Remove user: the scanner took the write but still lists the user", nil)
            }
            return .removed
        }
    }

    /// A one-off session with the panel, as ScanSnap Home opens one: the scan channel asked who it is, the name, the
    /// profile list with its chosen user. Refused while standing by or while another computer is pairing.
    private func panelSession<T: Sendable>(
        _ name: String,
        _ body: (any VENSStream, SSNR.ProfileList, SSNR.ProfileList.Selection) async throws -> T
    ) async throws -> T {
        guard !running else { throw ScannerError.alreadyScanning }
        running = true
        defer { finishOperation() }

        let socket = try await transport.datagramSocket(port: VENS.discoveryPort)
        hostIP = socket.localIPv4
        await socket.close()

        let stream = try await openScanChannel()
        do {
            _ = try await command(stream, VENS.Command.inquiry, inputLength: 0x60)
            _ = try await command(stream, [0x12, 0x01, 0xF0, 0x00, 0x90, 0x00], inputLength: 0x90)
            _ = try await command(stream, [0xE7, 0x00, 0x01, 0, 0, 0, 0, 0, 0x0C, 0], inputLength: 0x0C)
            let before = SSNR.PanelState(status: try await command(stream, SSNR.hardwareStatus, inputLength: 0x30).data)
            guard before != .pairing else {
                throw ScannerError.unexpectedReply("\(name): the scanner is pairing with another computer")
            }
            _ = try await control(.name)
            guard let text = try await json(.readProfiles).json else {
                throw ScannerError.unexpectedReply("\(name): no profile list")
            }
            let list = try JSONDecoder().decode(SSNR.ProfileList.self, from: Data(text))
            guard let selection = list.users?.select else {
                throw ScannerError.unexpectedReply("\(name): the profile list names no chosen user")
            }
            let result = try await body(stream, list, selection)
            await stream.close()
            return result
        } catch {
            await stream.close()
            throw error
        }
    }

    /// A profile-list write inside a pairing registration, the only way the scanner takes one (checked 2026-12-06),
    /// built from the list read while pairing; then back to a plain registration.
    private func pairedWrite(_ stream: any VENSStream, _ name: String,
                             _ build: ([UInt8]) throws -> [UInt8]) async throws {
        _ = try await control(.status)
        _ = try? await control(.cancel, extra: [0, 0, 0, 1], timeout: .seconds(2))
        let paired = SSNR.RegistrationResult(frame: try await control(.register, body: registration(.pair)))
        guard paired == .accepted else { throw ScannerError.unexpectedReply("\(name): register to pair: \(paired)") }
        do {
            let state = SSNR.PanelState(status: try await command(stream, SSNR.hardwareStatus, inputLength: 0x30).data)
            guard state == .pairing else {
                throw ScannerError.unexpectedReply("\(name): the scanner did not start pairing (\(state))")
            }
            try await announce()
            guard let fresh = try await json(.readProfiles).json else {
                throw ScannerError.unexpectedReply("\(name): no profile list while pairing")
            }
            _ = try await json(.writeProfiles, try build(fresh))
        } catch {
            await finishPairing()
            await cancelPairingIfStuck(stream)
            throw error
        }
        await finishPairing()
        await cancelPairingIfStuck(stream)
    }

    /// Whether the scanner's list differs from this configuration: the user's name or colour, and with
    /// `includingProfiles` its tiles (which, their names, icons, colours and descriptions).
    private func needsWrite(_ list: SSNR.ProfileList, includingProfiles: Bool) -> Bool {
        SSNR.differs(list, hostID: SSNR.hostIDText(mac: mac), userID: configuration.identity.userID,
                     userName: configuration.identity.name, colorID: configuration.identity.colorID,
                     profiles: includingProfiles ? configuration.profiles : nil)
    }

    /// As the script that first added a user did, and as ScanSnap Home cancels a pairing: if the scanner still
    /// reads pairing after the registration back to connect, `leave` and `cancel`.
    private func cancelPairingIfStuck(_ stream: any VENSStream) async {
        guard let reply = try? await command(stream, SSNR.hardwareStatus, inputLength: 0x30),
              SSNR.PanelState(status: reply.data) == .pairing else { return }
        _ = try? await json(.leave, announceJSON)
        _ = try? await control(.cancel, extra: [0, 0, 0, 1], timeout: .seconds(2))
    }

    /// Ends the scan job running now once the sheet being read is done: both its sides come back, no further sheet
    /// is fed, and the job ends (`D6`) with `.scanEnded(nil)`. Standing by goes on; cancel the stream to leave as
    /// well. Gentler than cancelling, which abandons a side mid-read; for example when an iOS app is about to run out
    /// of background time (as `WiFiScanner.stopAfterCurrentSheet()`). Does nothing when no scan is running. Whether
    /// the iX1500, like the iX500, has already started picking the next sheet by then, and leaves it ready after `D6`,
    /// is not yet checked on hardware.
    public func stopAfterCurrentSheet() {
        if scanning { stopRequested = true }
    }

    private var scanning = false
    private var stopRequested = false

    /// Returns after the current operation and its clean-up (ending a job, closing channels, leaving).
    public func waitUntilIdle() async {
        guard running else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    private var running = false
    /// The scan settings for a press and for a hold, fixed when standing by starts.
    struct ButtonParameters: Sendable {
        let press: VENS.ScanParameters
        let onHold: VENS.ScanParameters?
        let oneBatch: Bool
    }
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    private func finishOperation() {
        running = false
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func runStandby(_ jobs: ButtonParameters, _ continuation: AsyncThrowingStream<Event, any Error>.Continuation) async {
        defer { finishOperation() }
        var notices: (any VENSNoticeListener)?
        var heartbeat: Task<Void, Never>?
        var heartbeatSocket: (any VENSDatagramSocket)?
        var polling: (any VENSStream)?
        var failure: (any Error)?
        do {
            let listener = try await transport.noticeListener(port: configuration.identity.hostPort)
            notices = listener
            let socket = try await transport.datagramSocket(port: VENS.discoveryPort)
            heartbeatSocket = socket
            hostIP = socket.localIPv4
            guard let peer = socket.remoteIPv4, peer.count == 4, peer.contains(where: { $0 != 0 }) else {
                throw ScannerError.unexpectedReply("Cannot identify the standby scanner's IPv4 address")
            }
            if configuration.mode == .scanButton {
                // Never register over a busy panel: wait for it, as a panel user waits to be chosen.
                var reportedWaiting = false
                while true {
                    try Task.checkCancellation()
                    do {
                        try await onScanChannel { try await self.checkPanel($0, expecting: .idle, requirePaper: false) }
                        break
                    } catch ScannerError.panelBusy {
                        if !reportedWaiting { continuation.yield(.waitingForPanel) }
                        reportedWaiting = true
                        try await Task.sleep(for: configuration.retryInterval)
                    }
                }
            }
            try Task.checkCancellation()
            heartbeat = startHeartbeat(socket)

            let scanButton = configuration.mode == .scanButton
            if scanButton { try await registerForScanButton() } else { try await connect(continuation) }
            try Task.checkCancellation()
            if scanButton { try await prepareMobileSession() }
            var poll = try await openScanChannel()
            polling = poll
            if scanButton { try await checkPanel(poll, expecting: .scanButtonClient, requirePaper: false) }
            continuation.yield(.connected)
            var lastAnnounce = ContinuousClock.now
            var recent: [SSNR.Notice] = []
            var lastStatus: [UInt8] = []
            // The press marks in the status before, nil until the first one after connecting or a scan: marks already
            // set then are from an earlier press.
            var lastRequest: SSNR.ScanRequest?
            // The chosen user as found, so a client knows it from the start: the loop below reports only changes.
            var chosen = false
            if !scanButton {
                chosen = try await isChosen()
                continuation.yield(chosen ? .chosenOnPanel : .notChosenOnPanel)
            }
            while !Task.isCancelled {
                if let (bytes, sender) = try await listener.receive(timeout: configuration.statusInterval),
                   sender == peer, let notice = SSNR.Notice(bytes), !recent.contains(notice) {
                    recent.append(notice)
                    if recent.count > 16 { recent.removeFirst() }
                    continuation.yield(.notice(notice))
                    if notice.kind == .scanButton {
                        let scanned = try await answerPress(on: poll, jobs, continuation)
                        if scanned && jobs.oneBatch { break }
                        lastRequest = nil
                        await poll.close()
                        try await keepAlive()
                        poll = try await openScanChannel()
                        polling = poll
                        lastAnnounce = .now
                        continue
                    }
                }
                let status: [UInt8]
                do {
                    status = try await command(poll, SSNR.hardwareStatus, inputLength: 0x30).data
                } catch ScannerError.timedOut {
                    // Once on an iPhone (2026-12-06) a status read went unanswered and standing by ended, though the
                    // same scan worked on the next try: give it one fresh connection before giving up.
                    await poll.close()
                    poll = try await openScanChannel()
                    polling = poll
                    status = try await command(poll, SSNR.hardwareStatus, inputLength: 0x30).data
                }
                let statusChanged = status != lastStatus
                if statusChanged {
                    if !lastStatus.isEmpty { continuation.yield(.statusChanged(status)) }
                    lastStatus = status
                }
                // Choosing this user on the panel: the scanner then waits for this host to connect and write its
                // profiles. The status names the chosen user (no notice comes reliably).
                if statusChanged, !scanButton, let chosenID = SSNR.chosenHostID(status: status) {
                    let nowChosen = chosenID == SSNR.hostID(mac: mac)
                    if nowChosen != chosen {
                        chosen = nowChosen
                        continuation.yield(nowChosen ? .chosenOnPanel : .notChosenOnPanel)
                        if nowChosen {
                            await poll.close()
                            try await connect(continuation)
                            poll = try await openScanChannel()
                            polling = poll
                            lastRequest = nil
                            lastAnnounce = .now
                            continue
                        }
                    }
                }
                if readsPressFromStatus {
                    let request = SSNR.ScanRequest(status: status)
                    let isNew = lastRequest.map { !request.subtracting($0).isEmpty } ?? false
                    lastRequest = request
                    // The status is the same for every host: act only while the panel's Scan comes here.
                    let ours = scanButton ? SSNR.PanelState(status: status) == .scanButtonClient : chosen
                    if isNew, ours {
                        let scanned = try await answerPress(on: poll, jobs, continuation)
                        if scanned && jobs.oneBatch { break }
                        // Should a notice come for this press after all, it must not scan again.
                        while let (bytes, sender) = try await listener.receive(timeout: configuration.statusInterval) {
                            guard sender == peer, let notice = SSNR.Notice(bytes), !recent.contains(notice) else { continue }
                            recent.append(notice)
                            if recent.count > 16 { recent.removeFirst() }
                            continuation.yield(.notice(notice))
                        }
                        await poll.close()
                        try await keepAlive()
                        poll = try await openScanChannel()
                        polling = poll
                        lastRequest = nil
                        lastAnnounce = .now
                        continue
                    }
                }
                if ContinuousClock.now - lastAnnounce >= configuration.announceInterval {
                    try await keepAlive()
                    lastAnnounce = .now
                }
            }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { failure = error }
        }
        await polling?.close()
        // This task is cancelled by now, which would cancel the leave's own connections: run it in a task of its own.
        if reservationPending { await Task { await self.leave() }.value }
        heartbeat?.cancel()
        await heartbeatSocket?.close()
        await notices?.close()
        continuation.finish(throwing: failure)
    }

    // MARK: Session

    /// ScanSnap Home's connection: the scan channel opened and asked who it is, then name, profiles, announce and
    /// registration. Repeats while another user is chosen on the panel.
    private func connect(_ continuation: AsyncThrowingStream<Event, any Error>.Continuation) async throws {
        var reportedWaiting = false
        while true {
            try Task.checkCancellation()
            let result: SSNR.RegistrationResult
            do {
                result = try await onScanChannel { stream in
                try await self.identify(stream)
                _ = try await self.command(stream, [0x12, 0x01, 0xF0, 0x00, 0x90, 0x00], inputLength: 0x90)
                _ = try await self.command(stream, [0xE7, 0x00, 0x01, 0, 0, 0, 0, 0, 0x0C, 0], inputLength: 0x0C)
                try await self.checkPanel(stream, expecting: .idle, requirePaper: false)
                _ = try await self.control(.name)
                _ = try await self.json(.readProfiles)
                try await self.announce()
                return try await self.reserve(.connect)
                }
            } catch ScannerError.panelBusy {
                // Another host holds the panel, or its user list is open: nothing registered; wait as below.
                if !reportedWaiting { continuation.yield(.waitingForPanel) }
                reportedWaiting = true
                try await Task.sleep(for: configuration.retryInterval)
                continue
            }
            switch result {
            case .accepted:
                _ = try await control(.status)
                try await writeProfilesIfChosen(continuation)
                return
            case .notChosenOnPanel:
                if !reportedWaiting { continuation.yield(.waitingForPanel) }
                reportedWaiting = true
                try await Task.sleep(for: configuration.retryInterval)
            case .pairing:
                throw ScannerError.unexpectedReply("Register: the scanner is pairing with another computer")
            case .refused(let status):
                throw ScannerError.unexpectedReply("Register: refused, status \(String(format: "%08x", status))")
            }
        }
    }

    // A cancelled receive may follow a successful registration. Release on an ambiguous
    // exchange, but never send cancel in response to an explicit refusal.
    private var reservationPending = false

    private func reserve(_ mode: SSNR.RegistrationMode) async throws -> SSNR.RegistrationResult {
        try Task.checkCancellation()
        let body = registration(mode)
        let result = SSNR.RegistrationResult(frame: try await control(.register, body: body, reserving: true))
        reservationPending = result == .accepted
        return result
    }

    /// The ScanSnap iOS app's connection (captured 2026-12-06): the registration in mode 1 with this identity's name and
    /// no host ID, then INQUIRY and page `F0` on the scan channel and the status call. No JSON call: no profiles, no
    /// announce, no panel user. The scanner accepted it while a computer's user was chosen and connected.
    private func registerForScanButton() async throws {
        let result = try await reserve(.scanButton)
        guard result == .accepted else {
            throw ScannerError.unexpectedReply("Register for the Scan button: refused (\(result))")
        }
    }

    /// INQUIRY, as both kinds of connection begin, which also says whether this is an iX1600.
    private func identify(_ stream: any VENSStream) async throws {
        let reply = try await command(stream, VENS.Command.inquiry, inputLength: 0x60)
        guard reply.isGood, let product = VENS.Inquiry(data: reply.data)?.product else { return }
        readsPressFromStatus = ScanSnapModel.matching(inquiryProduct: product) == .iX1600
    }

    /// Mark the reservation as ours before these reads so a failed INQUIRY still releases it.
    private func prepareMobileSession() async throws {
        try await onScanChannel { stream in
            try await self.identify(stream)
            _ = try await self.command(stream, [0x12, 0x01, 0xF0, 0x00, 0x90, 0x00], inputLength: 0x90)
        }
        _ = try await control(.status)
    }

    /// Every `announceInterval` and after a scan: the announce for a panel user, the status call (`0x30`) in
    /// `.scanButton` mode, which the iOS app sends now and then and which has no JSON.
    private func keepAlive() async throws {
        if configuration.mode == .scanButton { _ = try await control(.status) } else { try await announce() }
    }

    /// Whether this user is the one chosen on the touch panel (`readProfiles`' `conn_user.select`).
    private func isChosen() async throws -> Bool {
        guard let text = try await json(.readProfiles).json else { return false }
        let list = try JSONDecoder().decode(SSNR.ProfileList.self, from: Data(text))
        return list.users?.select?.id == SSNR.hostIDText(mac: mac)
    }

    /// The scanner holds only the chosen user's profiles, and none after a user is chosen until that user's host
    /// writes them. When this user is the chosen one and the scanner lacks its profiles, write them as the tile was
    /// first added (checked 2026-12-06): a plain write while connected is refused (a 20-byte reply), one inside a
    /// pairing registration is taken. Every user the scanner lists is written back with it.
    private func checkColor() throws {
        let colors = [configuration.identity.colorID] + configuration.profiles.compactMap(\.colorID)
        if let bad = colors.first(where: { !SSNR.userColorIDs.contains($0) }) {
            // As `WiFiScanner` reports settings the scanner would refuse.
            throw ScannerError.commandFailed("Colour \(bad) is not one the scanner takes "
                                             + "(\(SSNR.userColorIDs.lowerBound) to \(SSNR.userColorIDs.upperBound))", nil)
        }
    }

    private func writeProfilesIfChosen(_ continuation: AsyncThrowingStream<Event, any Error>.Continuation) async throws {
        try checkColor()
        guard let text = try await json(.readProfiles).json else { return }
        let list = try JSONDecoder().decode(SSNR.ProfileList.self, from: Data(text))
        let hostID = SSNR.hostIDText(mac: mac)
        guard let selection = list.users?.select, selection.id == hostID else { return }
        guard needsWrite(list, includingProfiles: true) else { return }

        _ = try? await control(.cancel, extra: [0, 0, 0, 1], timeout: .seconds(2))
        let paired = SSNR.RegistrationResult(frame: try await control(.register, body: registration(.pair)))
        guard paired == .accepted else { throw ScannerError.unexpectedReply("Register to write profiles: \(paired)") }
        do {
            try await announce()
            guard let fresh = try await json(.readProfiles).json else {
                throw ScannerError.unexpectedReply("Profiles: no list while pairing")
            }
            _ = try await json(.writeProfiles, try mergedProfiles(fresh, selection: selection, updatingUser: true,
                                                                  writingOurs: true))
        } catch {
            await finishPairing()
            throw error
        }
        await finishPairing()
        continuation.yield(.profilesWritten)
    }

    private func mergedProfiles(_ current: [UInt8], selection: SSNR.ProfileList.Selection, updatingUser: Bool,
                                writingOurs: Bool) throws -> [UInt8] {
        let ours = SSNR.profileWriteJSON(userName: configuration.identity.name, userID: configuration.identity.userID,
                                         hostID: SSNR.hostIDText(mac: mac), colorID: configuration.identity.colorID,
                                         hostAddress: hostIP.map(String.init).joined(separator: "."),
                                         selection: selection, profiles: configuration.profiles)
        guard let merged = SSNR.mergedProfileList(current, adding: ours, userID: configuration.identity.userID,
                                                  updatingUser: updatingUser,
                                                  replacingProfiles: writingOurs) else {
            throw ScannerError.unexpectedReply("Profiles: not the expected JSON")
        }
        return merged
    }

    /// Back from pairing to a plain connection, as the tile was first added.
    private func finishPairing() async {
        _ = try? await control(.status)
        _ = try? await control(.cancel, extra: [0, 0, 0, 1], timeout: .seconds(2))
        _ = try? await control(.register, body: registration(.connect))
    }

    private func registration(_ mode: SSNR.RegistrationMode) -> [UInt8] {
        let scanButton = mode == .scanButton
        let now = Date()
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
        let time = SSNR.Timestamp(year: parts.year ?? 2000, month: parts.month ?? 1, day: parts.day ?? 1,
                                  hour: parts.hour ?? 0, minute: parts.minute ?? 0, second: parts.second ?? 0,
                                  utcOffset: TimeZone.current.secondsFromGMT(for: now))
        return SSNR.registrationBody(mode, hostIP: hostIP, hostPort: configuration.identity.hostPort,
                                     hostID: scanButton ? [UInt8](repeating: 0, count: 8) : SSNR.hostID(mac: mac),
                                     time: time, name: scanButton ? configuration.identity.name : "")
    }

    private var announceJSON: [UInt8] {
        SSNR.announceJSON(hostAddress: hostIP.map(String.init).joined(separator: "."),
                          userID: configuration.identity.userID, hostPort: configuration.identity.hostPort)
    }

    private func announce() async throws {
        _ = try await json(.announce, announceJSON)
    }

    /// Release with control command 0x12 only, including for mobile reservations. Best effort.
    private func leave() async {
        reservationPending = false
        // Not JSON call 0x0410, though ScanSnap Home sends it on quitting: after this client sent it, the scanner
        // returned no profiles at all, every user's gone (2026-12-06). Until that is understood, only cancel.
        _ = try? await control(.cancel, extra: [0, 0, 0, 1], timeout: .milliseconds(500))
    }

    private func startHeartbeat(_ socket: any VENSDatagramSocket) -> Task<Void, Never> {
        let probe = SSNR.probe(hostIP: hostIP, hostMAC: mac, replyPort: socket.localPort,
                               flag: SSNR.heartbeatFlag, sequence: 1)
        return Task { await Self.beat(socket, probe: probe, every: configuration.heartbeatInterval) }
    }

    private static func beat(_ socket: any VENSDatagramSocket, probe: [UInt8], every interval: Duration) async {
        while !Task.isCancelled {
            guard (try? await socket.send(probe)) != nil else { return }
            // The scanner answers with 12 bytes, unreliably; reading them is the wait.
            let deadline = ContinuousClock.now + interval
            while ContinuousClock.now < deadline {
                guard (try? await socket.receive(timeout: deadline - .now)) != nil else { break }
            }
            // A socket that gives up before the deadline (closed, or a test double) must not make this a busy loop: it
            // would hold a thread of the cooperative pool for good.
            try? await Task.sleep(until: deadline, clock: .continuous)
        }
    }

    // MARK: Scanning

    /// A Scan press: a scan, unless the panel shows another user's tile. Returns whether it scanned.
    private func answerPress(on stream: any VENSStream, _ jobs: ButtonParameters,
                             _ continuation: AsyncThrowingStream<Event, any Error>.Continuation) async throws -> Bool {
        guard configuration.mode == .scanButton else { return try await scanFromPanel(on: stream, jobs, continuation) }
        continuation.yield(.scanButton(nil))
        try await scan(on: stream, profile: nil, jobs, continuation)
        return true
    }

    /// After the Scan notice: which profile the panel shows, then a scan if it is this user's.
    private func scanFromPanel(on stream: any VENSStream, _ jobs: ButtonParameters,
                               _ continuation: AsyncThrowingStream<Event, any Error>.Continuation) async throws -> Bool {
        let reply = try await json(.panelProfile)
        let profile = try reply.json.map { try JSONDecoder().decode(SSNR.ProfileList.self, from: Data($0)) }?.profiles.first
        continuation.yield(.scanButton(profile))
        guard let profile, profile.userID == configuration.identity.userID else {
            continuation.yield(.notOurProfile(profile))
            return false
        }
        _ = try await json(.readProfiles)
        try await scan(on: stream, profile: profile, jobs, continuation)
        return true
    }

    /// A scan job on the polling connection, reported as events; an error other than cancellation ends the scan, not
    /// standing by.
    private func scan(on stream: any VENSStream, profile: SSNR.Profile?, _ jobs: ButtonParameters,
                      _ continuation: AsyncThrowingStream<Event, any Error>.Continuation) async throws {
        // The first status after the notice tells a hold (byte 4 `21`, then `20`) from a press (`01`), as on the iX500.
        // The `20` stays until the next press, so a status read before the notice says nothing about this one
        // (checked from a tile, 2026-12-06). A notice can outlive the mobile reservation.
        let status = try await command(stream, SSNR.hardwareStatus, inputLength: 0x30)
        try Task.checkCancellation()
        guard status.isGood, status.data.count == 0x30 else {
            throw ScannerError.unexpectedReply("Cannot confirm panel status after Scan")
        }
        if configuration.mode == .scanButton, SSNR.PanelState(status: status.data) != .scanButtonClient {
            reservationPending = false
            throw ScannerError.unexpectedReply("Mobile panel reservation lost")
        }
        let held = VENS.scanButton(status.data) == .held
        let (parameters, includeBacks) = SSNR.buttonScanParameters(
            jobs.press, includeBacks: configuration.includeBacks, held: held, onHold: jobs.onHold,
            tile: configuration.followsPanelSettings ? profile?.scanSettings : nil)
        continuation.yield(.scanStarted(profile, longPage: parameters.pageSize == .longPage, held: held))
        do {
            try await scanJob(stream, parameters, includeBacks: includeBacks, registered: true) {
                continuation.yield(.page($0))
            }
            continuation.yield(.scanEnded(nil))
        } catch let error as CancellationError {
            throw error
        } catch {
            continuation.yield(.scanEnded(error))
        }
    }

    /// ScanSnap Home's panel scan: `D5`, `D8`, `E9`, `D4`, then per sheet `E0`, both sides and the image
    /// information, until the feeder is empty; then `D6` on the same connection. Black and white sends no `E9`, as the
    /// ScanSnap iOS app, and its pages are TIFFs, kept as they came.
    private func scanJob(_ stream: any VENSStream, _ parameters: VENS.ScanParameters, includeBacks: Bool, registered: Bool,
                         _ emit: @Sendable (WiFiScanner.Page) async throws -> Void) async throws {
        scanning = true
        stopRequested = false
        defer {
            scanning = false
            stopRequested = false
        }
        // A registered standby already owns the session. Without a reservation, a refused
        // StartJob may belong to a race with another client. Never send D6 for that job.
        var ownsJob = registered
        do {
            try await expectGood("StartJob", stream, SSNR.startJob, output: [UInt8](repeating: 0, count: 8),
                                 inputLength: 8)
            ownsJob = true
            try await scanSheets(stream, parameters, includeBacks: includeBacks, emit)
            try await expectGood("EndJob", stream, VENS.Command.endJob)
        } catch {
            // Network operations in the cancelled caller may themselves be cancelled immediately.
            if ownsJob { await Task { await self.endJob(stream) }.value }
            throw error
        }
    }

    private func scanSheets(_ stream: any VENSStream, _ parameters: VENS.ScanParameters, includeBacks: Bool,
                            _ emit: @Sendable (WiFiScanner.Page) async throws -> Void) async throws {
        _ = try await command(stream, SSNR.hardwareStatus, inputLength: 0x30)
        try await expectGood("CancelRead", stream, VENS.Command.cancelRead)
        if SSNR.sendsPreReadMode(parameters) {
            try await expectGood("SetPreReadMode", stream, VENS.Command.setPreReadMode, output: VENS.windowBlock(parameters))
        }
        try await expectGood("SetParameters", stream, VENS.Command.setParameters, output: SSNR.parameterBlock(parameters))
        _ = try await command(stream, SSNR.hardwareStatus, inputLength: 0x30)
        _ = try await requestSense(stream)
        var sheet = 0, index = 0
        while sheet < VENS.maximumSheetsPerJob, !stopRequested {
            try Task.checkCancellation()
            let feed = try await command(stream, VENS.Command.startPaper)
            if !feed.isGood {
                guard feed.isCheckCondition else { throw ScannerError.unexpectedStatus("StartPaper", feed.status) }
                let sense = try await requestSense(stream)
                guard sense.paperProblem == .feederEmpty else {
                    throw sense.paperProblem != nil ? ScannerError.paper(sense) : ScannerError.commandFailed("StartPaper", sense)
                }
                if sheet == 0 { throw ScannerError.noSheet }
                break
            }
            let imageIndex = sheet * 2
            let front = try await readSide(stream, back: false, imageIndex: imageIndex)
            let back = try await readSide(stream, back: true, imageIndex: imageIndex + 1)
            let info = try await command(stream, VENS.imageInfoCommand(imageIndex: imageIndex + 1), inputLength: 0x20)
            let lines = FujitsuUSB.PageSize(data: info.data)?.lines ?? 0
            for (side, read) in [(FujitsuUSB.Side.front, front), (.back, back)]
            where !read.isEmpty && (side == .front || includeBacks) {
                try await emit(Self.page(read, lines: lines, parameters, index: index, side: side, sheet: sheet))
                try Task.checkCancellation()
                index += 1
            }
            _ = try await command(stream, SSNR.hardwareStatus, inputLength: 0x30)
            sheet += 1
        }
    }

    /// Ends a job after an error: on the same connection, else on a new one. Best effort.
    private func endJob(_ stream: any VENSStream) async {
        if (try? await command(stream, VENS.Command.endJob))?.isGood == true { return }
        guard let fresh = try? await openScanChannel() else { return }
        _ = try? await command(fresh, VENS.Command.endJob)
        await fresh.close()
    }

    /// A side as a page: a colour JPEG cut to the sheet's `lines` (`cutting`), or black and white's TIFF as it came.
    static func page(_ read: [UInt8], lines: Int, _ parameters: VENS.ScanParameters, index: Int, side: FujitsuUSB.Side,
                     sheet: Int) -> WiFiScanner.Page {
        switch parameters.colorMode {
        case .color:
            WiFiScanner.Page(index: index, format: .jpeg, data: Data(cutting(read, to: lines)), side: side, sheet: sheet)
        case .blackAndWhite:
            WiFiScanner.Page(index: index, format: .tiff, data: Data(read), side: side, sheet: sheet)
        }
    }

    /// `jpeg` cut to the sheet's length when it is longer. The image information after each sheet gives the window's
    /// size, then the sheet's, as the iX500's USB page size does. A long page's JPEG has the whole window's height
    /// (10192 lines at 300 dpi for an 863 mm window), grey below a 752 mm receipt, where the information gave 8880;
    /// a short sheet's JPEG already had its own height (checked 2026-12-06). Never lengthens a JPEG.
    static func cutting(_ jpeg: [UInt8], to lines: Int) -> [UInt8] {
        FujitsuUSB.cutting(jpeg, to: lines)
    }

    /// One side's image: reads until CHECK CONDITION with end of medium, each read's data after its 2-byte header.
    private func readSide(_ stream: any VENSStream, back: Bool, imageIndex: Int) async throws -> [UInt8] {
        var image: [UInt8] = []
        let deadline = ContinuousClock.now + configuration.readTimeout
        while true {
            try Task.checkCancellation()
            let reply = try await command(stream, VENS.readImageCommand(back: back, imageIndex: imageIndex),
                                          inputLength: VENS.readLength, timeout: configuration.readTimeout)
            if reply.isGood && reply.data.count <= 2 { throw ScannerError.commandFailed("ReadImage: no data", nil) }
            func keep() throws {
                guard !reply.data.isEmpty else { return }
                guard reply.data.count >= 2, reply.data[0] == UInt8(imageIndex & 0xFF) else {
                    throw ScannerError.commandFailed("ReadImage: data for another image", nil)
                }
                image += reply.data.dropFirst(2)
            }
            if reply.isGood {
                try keep()
                continue
            }
            guard reply.isCheckCondition else { throw ScannerError.unexpectedStatus("ReadImage", reply.status) }
            let sense = try await requestSense(stream)
            if sense.key == 3, sense.additionalCode == 0x80, sense.additionalQualifier == 0x13 {
                guard ContinuousClock.now < deadline else { throw ScannerError.timedOut("ReadImage") }
                try await Task.sleep(for: .milliseconds(100))
                continue
            }
            guard sense.endOfMedium else {
                throw sense.paperProblem != nil ? ScannerError.paper(sense) : ScannerError.commandFailed("ReadImage", sense)
            }
            try keep()
            return image
        }
    }

    // MARK: Channels

    /// One control command on its own connection, sent the moment the greeting arrives.
    private func control(_ command: SSNR.ControlCommand, body: [UInt8] = [], extra: [UInt8] = [0, 0, 0, 0],
                         timeout: Duration? = nil, reserving: Bool = false) async throws -> [UInt8] {
        let stream = try await transport.connect(port: VENS.controlPort)
        do {
            let wait = timeout ?? configuration.commandTimeout
            let greeting = try await stream.receiveSSNRFrame(timeout: wait)
            guard greeting.count == VENS.serverHeaderLength else { throw ScannerError.protocolError(.badLength(greeting.count)) }
            if reserving {
                try Task.checkCancellation()
                reservationPending = true
            }
            try await stream.send(SSNR.clientFrame(command: command.rawValue, mac: mac, extra: extra, body: body))
            let reply = try await stream.receiveSSNRFrame(timeout: wait)
            await stream.close()
            return reply
        } catch ScannerError.timedOut(let what) {
            await stream.close()
            throw ScannerError.timedOut("\(what) to control command \(String(format: "0x%02X", command.rawValue))")
        } catch {
            await stream.close()
            throw error
        }
    }

    private func json(_ call: SSNR.JSONCall, _ body: [UInt8] = []) async throws -> SSNR.JSONReply {
        let frame = try await control(.json, body: SSNR.jsonBody(call, json: body))
        let name = String(format: "JSON call %04x", call.rawValue)
        guard frame.count >= 36 else {
            let status = frame.count >= 16 ? frame[12..<16].map { String(format: "%02x", $0) }.joined() : "none"
            throw ScannerError.unexpectedReply("\(name): refused, status \(status)")
        }
        let reply = try wire { () throws(VENSError) in try SSNR.JSONReply(frame: frame) }
        guard reply.call == call.rawValue else { throw ScannerError.unexpectedReply("\(name): answered for another call") }
        if reply.json == nil, reply.status != 0 {
            throw ScannerError.unexpectedReply("\(name): status \(String(format: "%08x", reply.status))")
        }
        return reply
    }

    private func openScanChannel() async throws -> any VENSStream {
        let stream = try await transport.connect(port: VENS.scanPort)
        do {
            _ = try await stream.receiveSSNRFrame(timeout: configuration.commandTimeout)
            return stream
        } catch {
            await stream.close()
            throw error
        }
    }

    private func command(_ stream: any VENSStream, _ cdb: [UInt8], output: [UInt8] = [], inputLength: Int = 0,
                         timeout: Duration? = nil) async throws -> VENS.SCSIReply {
        let frame: [UInt8]
        do {
            try await stream.send(SSNR.scsiFrame(mac: mac, hostIP: hostIP, cdb: cdb, output: output, inputLength: inputLength))
            frame = try await stream.receiveSSNRFrame(timeout: timeout ?? configuration.commandTimeout)
        } catch {
            // A late reply could be taken for the next command's: never reuse this connection.
            await stream.close()
            if case ScannerError.timedOut(let what) = error, let opcode = cdb.first {
                throw ScannerError.timedOut("\(what) to \(String(format: "%02X", opcode))")
            }
            throw error
        }
        return try wire { () throws(VENSError) in try SSNR.scsiReply(frame: frame) }
    }

    private func expectGood(_ name: String, _ stream: any VENSStream, _ cdb: [UInt8], output: [UInt8] = [],
                            inputLength: Int = 0) async throws {
        let reply = try await command(stream, cdb, output: output, inputLength: inputLength)
        guard !reply.isGood else { return }
        guard reply.isCheckCondition else { throw ScannerError.unexpectedStatus(name, reply.status) }
        throw ScannerError.commandFailed(name, try? await requestSense(stream))
    }

    private func requestSense(_ stream: any VENSStream) async throws -> SCSISense {
        let reply = try await command(stream, VENS.Command.requestSense, inputLength: 18)
        guard let sense = SCSISense(reply.data) else {
            throw ScannerError.protocolError(.truncated(expected: 18, actual: reply.data.count))
        }
        return sense
    }
}

extension VENSStream {
    /// One whole `ssNR` frame from the scanner, sized by its length field.
    func receiveSSNRFrame(timeout: Duration) async throws -> [UInt8] {
        let head = try await receive(exactly: 8, timeout: timeout)
        let length = try wire { () throws(VENSError) in try SSNR.frameLength(header: head) }
        return head + (try await receive(exactly: length - 8, timeout: timeout))
    }
}
