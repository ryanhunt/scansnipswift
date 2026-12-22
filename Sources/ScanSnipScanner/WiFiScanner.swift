import Foundation
import ScanSnipProtocol

/// Scans from a ScanSnap over Wi-Fi. One scan at a time; every scan registers, keeps the session alive with
/// heartbeats, and always ends the job and releases the scanner, after errors and cancellation too (an iX100
/// released mid-job stays busy until it is power-cycled).
///
/// Supports the iX100 (checked on hardware, firmware 0V00) with `scan(_:)` and `VENS.IX100ScanParameters`. The
/// iX500 has its own sequence, `scan(_:includeBacks:)` with `VENS.ScanParameters`: both sides of every sheet in
/// one job, colour JPEGs. It follows ScanSnack's and open-scansnap's notes; checked on hardware at 150 dpi
/// (firmware 0U00, 2026-11-30), not yet at other resolutions.
///
/// ```swift
/// let transport = NetworkTransport(host: "192.0.2.20")
/// let scanner = try await ScannerDiscovery.find(using: transport)
/// let client = WiFiScanner(transport: transport, scanner: scanner,
///                          configuration: .init(clientMAC: savedClientMAC))
/// for try await page in await client.scan(.init(colorMode: .automatic)) {
///     save(page.data, as: page.format)
/// }
/// ```
public actor WiFiScanner {
    public struct Configuration: Sendable {
        /// The MAC this client sends; the scanner keys the session to it. Use a stable, locally administered
        /// address per device (`randomClientMAC()` once, then store it).
        public var clientMAC: [UInt8]
        /// The scanner's password; nil uses the factory password (the last four characters of the serial).
        public var password: String?
        /// Register as this paired host (`VENS.Registrant.pairedHost`) instead of as a mobile client: the iX500 then
        /// checks that the ID is in its host table, written over USB (`USBScanner.pair(hostID:)`). Nil, the
        /// default, registers as the ScanSnap mobile apps do, which needs no pairing and gets the Scan button too.
        public var pairedHostID: [UInt8]?
        /// How long to wait for a scanner reply.
        public var commandTimeout: Duration = .seconds(15)
        /// How long to wait for a page image (feeding and scanning a sheet takes several seconds).
        public var readTimeout: Duration = .seconds(60)
        /// How long to wait for the first sheet to be put in.
        public var firstSheetTimeout: Duration = .seconds(180)
        /// How long to wait for another sheet after a page; when it passes, the job ends normally.
        public var nextSheetTimeout: Duration = .seconds(10)
        /// How often to read the paper sensor while waiting for a sheet.
        public var pollInterval: Duration = .milliseconds(500)
        /// How often to send heartbeats (the scanner drops a session after about 40 s without them).
        public var heartbeatInterval: Duration = .seconds(5)
        /// Called as a scan moves along, for status in the UI ("Insert a sheet", "Scanning page 2") and for
        /// diagnosis. Called on the scanner's actor: hop to the main actor before touching UI state.
        public var onProgress: (@Sendable (Progress) -> Void)?

        public init(clientMAC: [UInt8], password: String? = nil) {
            precondition(clientMAC.count == 6, "A MAC address is 6 bytes")
            self.clientMAC = clientMAC
            self.password = password
        }

        /// A random locally administered MAC (first byte 0x02). Generate it once per device and keep it.
        public static func randomClientMAC() -> [UInt8] {
            [0x02] + (0..<5).map { _ in UInt8.random(in: 0...255) }
        }
    }

    /// Where a scan is, reported through `Configuration.onProgress`.
    public enum Progress: Sendable, Equatable {
        /// Waiting for a sheet to be put in.
        case waitingForSheet
        /// A sheet is at the slot but the scanner has not loaded it yet.
        case sheetAtSlot
        /// The scanner has loaded a sheet; it is fed at once.
        case sheetLoaded
        /// Scanning the sheet that becomes this page (pages count from 0).
        case reading(page: Int)
        case pageRead(page: Int, bytes: Int)
        /// A sheet came back with no image (seen with blank sheets).
        case blankSheetSkipped
        /// Ending the job and releasing the scanner.
        case finishing
        /// The first bytes of the hardware status whenever they change, for diagnosis.
        case hardwareStatus([UInt8])
        /// The scanner's status, read right after registering (battery level on the iX100).
        case scannerStatus(VENS.ControlStatus)
    }

    /// What `readInfo()` reports about a scanner.
    public struct Info: Sendable, Equatable {
        /// Status word and, on the iX100, the battery level.
        public let status: VENS.ControlStatus?
        /// Vendor, product and firmware revision.
        public let inquiry: VENS.Inquiry?
        /// Lifetime page count and the other counters.
        public let counters: VENS.PageCounters?
    }

    public enum PageFormat: Sendable, Equatable {
        case jpeg
        /// Black and white: a 1-bit TIFF, CCITT Group 4.
        case tiff
    }

    public struct Page: Sendable, Equatable {
        /// Pages count from 0 in a scan.
        public let index: Int
        public let format: PageFormat
        /// A JPEG or TIFF file. The iX500's JPEGs came upright for a sheet loaded top edge first.
        public let data: Data
        /// Which side of the sheet this is; always the front on the single-sided iX100.
        public let side: FujitsuUSB.Side
        /// Sheets count from 0 in a scan; an iX500 sheet gives two pages with the same number, an iX100 sheet one
        /// (two slips fed side by side into the iX100 are two sheets).
        public let sheet: Int
    }

    /// What a scan does: the iX100's one job per sheet, or the iX500's duplex job.
    enum Job: Sendable {
        case iX100(VENS.IX100ScanParameters)
        case iX500(VENS.ScanParameters, includeBacks: Bool)

        var model: ScanSnapModel {
            switch self {
            case .iX100: .iX100
            case .iX500: .iX500
            }
        }

        /// The iX500's job with long-page detection, when the Scan button was held and the page size is automatic.
        /// The iX100's long-page settings are not known, so its job is unchanged.
        var isLongPage: Bool {
            if case .iX500(let parameters, _) = self { parameters.pageSize == .longPage } else { false }
        }

        var forLongPage: Job {
            guard case .iX500(var parameters, let includeBacks) = self, parameters.pageSize == .automatic else {
                return self
            }
            parameters.pageSize = .longPage
            // A long page at 600 dpi jammed the iX500 (sense 3/80/01, 2026-12-13), so a hold there scans 300 dpi, as the
            // iX1500's does.
            if parameters.resolution == 600 { parameters.resolution = 300 }
            return .iX500(parameters, includeBacks: includeBacks)
        }
    }

    private let transport: any VENSTransport
    private let scanner: DiscoveredScanner

    // Home 4.2.0 groups iX110 and iX100. Borrow the job only on a VENS announcement.
    // Keep the actual identity for settings guards, provenance and warnings.
    private var jobModel: ScanSnapModel? {
        guard scanner.wiFiProtocol == .vens else { return nil }
        return scanner.model == .iX110 ? .iX100 : scanner.model
    }

    private let configuration: Configuration
    private var scanning = false
    /// Sheets whose read came back with no image during the last scan (seen with blank sheets; they produce
    /// no page).
    public private(set) var blankPagesSkipped = 0
    private var stopRequested = false
    private var scanStream: (any VENSStream)?
    private var jobOpen = false
    private var registered = false
    private var endsJobOnNewConnection = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    public init(transport: any VENSTransport, scanner: DiscoveredScanner, configuration: Configuration) {
        self.transport = transport
        self.scanner = scanner
        self.configuration = configuration
    }

    /// Scans sheets until none is put in within `nextSheetTimeout` after the last page, one job per sheet.
    /// Pages arrive as they are read. Stop iterating, or cancel the task, to end the scan early; the job is
    /// still ended and the scanner released, in the background: await `waitUntilIdle()` before scanning again
    /// or letting the app suspend.
    public func scan(_ parameters: VENS.IX100ScanParameters = .init()) -> AsyncThrowingStream<Page, Error> {
        start(.iX100(parameters))
    }

    /// Scans from an iX500: one job for the whole stack, both sides of each sheet read as colour JPEGs, front
    /// then back (`includeBacks` false drops the backs; the scanner reads them anyway). Grey and black and white
    /// are the app's to make, as ScanSnap Home makes them. Ends once the feeder has been empty for
    /// `nextSheetTimeout` after a sheet, then ends the job on a new connection and releases the scanner. Checked
    /// on hardware at 150 dpi (2026-11-30), 300 and 600 dpi (2026-12-04, from a Mac and an iPhone); 200 dpi and sides
    /// larger than one read (3 MB) are not yet. Blank-page removal at 600 dpi is refused (`ScanParameters.invalidReason`), and so is a long page
    /// at 600 dpi (it jams the iX500).
    ///
    /// Stopping (`stopAfterCurrentSheet()` or cancelling) with paper left in the feeder ends the job with `D6` on a
    /// new connection. Over USB the iX500 had already started picking the next sheet by then, and a job left open
    /// jammed it on the next scan; whether `D6` over Wi-Fi leaves that sheet ready is not yet checked.
    public func scan(_ parameters: VENS.ScanParameters, includeBacks: Bool = true) -> AsyncThrowingStream<Page, Error> {
        if let reason = Self.iX500Refusal(parameters) {
            let (stream, continuation) = AsyncThrowingStream.makeStream(of: Page.self)
            continuation.finish(throwing: ScannerError.commandFailed(reason, nil))
            return stream
        }
        return start(.iX500(parameters, includeBacks: includeBacks))
    }

    /// Why the iX500 cannot scan `parameters`: `ScanParameters.invalidReason`, black and white, which it does not
    /// make (only the iX1500 does, `IX1500Scanner`), or a long page at 600 dpi: the scanner took the settings, fed the
    /// sheet and stopped with a paper jam (sense 3/80/01; firmware 0U00, 2026-12-13, Home's block). Use 300 dpi or less,
    /// or the automatic size.
    static func iX500Refusal(_ parameters: VENS.ScanParameters) -> String? {
        if parameters.colorMode == .blackAndWhite { return "black and white (the iX500 scans colour only)" }
        if parameters.pageSize == .longPage, parameters.resolution == 600 {
            return "a long page at 600 dpi (it jams the iX500; use 300 dpi or less, or the automatic size)"
        }
        return parameters.invalidReason
    }

    private func start(_ job: Job) -> AsyncThrowingStream<Page, Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Page.self)
        guard !scanning else {
            continuation.finish(throwing: ScannerError.alreadyScanning)
            return stream
        }
        scanning = true
        blankPagesSkipped = 0
        stopRequested = false
        let task = Task { await self.run(job, continuation) }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Ends the scan normally once the sheet being scanned, if any, is read: no more sheets are waited for,
    /// and the stream finishes without an error. On the iX500, see `scan(_:includeBacks:)` about paper left in the
    /// feeder. Gentler than cancelling, which abandons a page mid-read;
    /// for example when an iOS app is about to run out of background time.
    public func stopAfterCurrentSheet() {
        if scanning { stopRequested = true }
    }

    /// Returns once no scan is running and its clean-up (ending the job, releasing the scanner) is done.
    public func waitUntilIdle() async {
        guard scanning else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    private func run(_ job: Job, _ continuation: AsyncThrowingStream<Page, Error>.Continuation) async {
        defer {
            scanning = false
            let waiters = idleWaiters
            idleWaiters = []
            for waiter in waiters { waiter.resume() }
        }
        do {
            try await session(job, continuation)
            continuation.finish()
        } catch {
            continuation.finish(throwing: error)
        }
    }

    private var mac: [UInt8] { configuration.clientMAC }

    private var registrant: VENS.Registrant {
        configuration.pairedHostID.map { .pairedHost(hostID: $0) } ?? .mobile
    }

    /// The status read when the last scan or `readInfo()` registered (battery level on the iX100).
    public private(set) var lastStatus: VENS.ControlStatus?

    /// Reads the scanner's status (battery), INQUIRY (product, firmware) and page counters, then releases it.
    /// Uses the scanner the way a scan does, so not while one runs (`ScannerError.alreadyScanning`).
    public func readInfo() async throws -> Info {
        try await session { stream in
            let identity = try await self.command(stream, VENS.Command.inquiry, inputLength: 0x60)
            let count = try await self.command(stream, VENS.Command.counters, inputLength: 0x20)
            return Info(status: self.lastStatus, inquiry: identity.isGood ? VENS.Inquiry(data: identity.data) : nil,
                        counters: count.isGood ? VENS.PageCounters(data: count.data) : nil)
        }
    }

    /// Reads the automatic power-off setting (`VENS.PowerOff`), then releases the scanner. Not during a scan.
    public func readPowerOff() async throws -> VENS.PowerOff {
        try await session { stream in try await self.powerOff(stream) }
    }

    /// The automatic power-off setting before and after `setPowerOff(_:)`.
    public struct PowerOffChange: Sendable, Equatable {
        public let before: VENS.PowerOff
        public let after: VENS.PowerOff
    }

    /// Sets the iX500's automatic power-off as ScanSnap Home does (capture, 2026-12-03): reads it, writes the four
    /// bytes back with byte 0 for `choice`, then reads it again, and releases the scanner. A write the scanner keeps:
    /// it lasts across power cycles like Home's. Throws `ScannerError.unexpectedReply` if the read after does not
    /// show `choice`. iX500 only: the iX100's values (battery and USB power) are not known.
    public func setPowerOff(_ choice: VENS.PowerOff.Choice) async throws -> PowerOffChange {
        guard scanner.model == .iX500 else { throw ScannerError.unsupportedModel(scanner.announcement.model) }
        return try await session { stream in
            let before = try await self.powerOff(stream)
            try await self.expectGood("set power-off", stream, VENS.Command.setPowerOff, output: before.writing(choice))
            let after = try await self.powerOff(stream)
            guard after.choice == choice else {
                throw ScannerError.unexpectedReply("power-off read back as " + after.bytes.map { String(format: "%02x", $0) }
                    .joined(separator: " "))
            }
            return PowerOffChange(before: before, after: after)
        }
    }

    private func powerOff(_ stream: any VENSStream) async throws -> VENS.PowerOff {
        let reply = try await command(stream, VENS.Command.getPowerOff, inputLength: 4)
        guard reply.isGood else { throw ScannerError.unexpectedStatus("read power-off", reply.status) }
        guard let value = VENS.PowerOff(data: reply.data) else {
            throw ScannerError.protocolError(.truncated(expected: 4, actual: reply.data.count))
        }
        return value
    }

    /// Registers, opens the scan channel, runs `body` on it, then ends the session and releases the scanner, the
    /// way a scan uses it, so not while one runs (`ScannerError.alreadyScanning`).
    private func session<T: Sendable>(_ body: (any VENSStream) async throws -> T) async throws -> T {
        guard !scanning else { throw ScannerError.alreadyScanning }
        scanning = true
        defer {
            scanning = false
            let waiters = idleWaiters
            idleWaiters = []
            for waiter in waiters { waiter.resume() }
        }
        guard jobModel?.wiFi == .vens else { throw ScannerError.unsupportedModel(scanner.announcement.model) }
        guard let password = configuration.password ?? scanner.announcement.factoryPassword else {
            throw ScannerError.passwordRequired
        }
        let result: Result<T, Error>
        do {
            try await register(password: password)
            let stream = try await openScanChannel()
            scanStream = stream
            result = .success(try await body(stream))
        } catch {
            result = .failure(error)
        }
        await Task { await self.finishSession() }.value
        return try result.get()
    }

    /// Who holds the scanner, as `owner()` finds it. A Scan-button press goes to the holder.
    public enum Owner: Sendable, Equatable {
        /// Nobody: a registration was accepted, and released at once. A press now reaches no app until one
        /// stands by (`standby`).
        case nobody
        /// A computer holds the scanner over USB (discovery's hold status `2`, `VENS.Announcement.isHeldOverUSB`),
        /// and gets the presses, but a registration over Wi-Fi was still accepted: a client standing by over Wi-Fi
        /// takes the presses from it. Checked on the iX100 (0V00) and the iX500 (0U00) with ScanSnap Home holding
        /// each over USB (2026-12-01): a press went to Home, and with `standby` running to the Wi-Fi client, not Home.
        case computerOnUSB
        /// This `WiFiScanner`: a scan, `standby` or `readInfo` is running. While it stands by, presses come here.
        case thisClient
        /// Another client: the registration was refused as busy (-4), or discovery showed a paired host holding
        /// the scanner. `holder` is who the scanner's discovery reply named, nil if it named none. A holder on this
        /// device's own address is another app or process here.
        ///
        /// A paired host (`.pairedHost`, ScanSnap Home's way in) is not asked: the iX500 gives the scanner to any
        /// mobile registration while a paired host holds it (2026-12-01), so registering would take it away. A mobile
        /// holder blocks every registration, paired ones included.
        case anotherClient(VENS.Announcement.Holder?)
    }

    /// Finds who holds the scanner: asks for a fresh discovery reply, then registers, which only a free scanner
    /// accepts, and releases straight away. If discovery shows a paired host holding it, it does not register, as
    /// that would take the scanner from the paired host. For that moment the scanner is this client's, so another client
    /// registering then is refused; do not call it in a loop. Needs the password, as a scan does.
    ///
    /// Without registering, `DiscoveredScanner.announcement.holder` gives the Wi-Fi holder that discovery saw, but
    /// a free-looking reply does not prove the scanner is free.
    public func owner() async throws -> Owner {
        if scanning { return .thisClient }
        guard jobModel?.wiFi == .vens else { throw ScannerError.unsupportedModel(scanner.announcement.model) }
        guard let password = configuration.password ?? scanner.announcement.factoryPassword else {
            throw ScannerError.passwordRequired
        }
        scanning = true
        defer {
            scanning = false
            let waiters = idleWaiters
            idleWaiters = []
            for waiter in waiters { waiter.resume() }
        }
        let fresh = try? await ScannerDiscovery.find(using: transport, timeout: configuration.commandTimeout)
        if let holder = fresh?.announcement.holder, holder.kind == .pairedHost {
            return .anotherClient(holder)
        }
        do {
            try await register(password: password)
        } catch ScannerError.registrationRefused(.busy) {
            return .anotherClient(fresh?.announcement.holder)
        } catch {
            await Task { await self.finishSession() }.value
            throw error
        }
        await Task { await self.finishSession() }.value
        return fresh?.announcement.isHeldOverUSB == true ? .computerOnUSB : .nobody
    }

    /// What `readNetworkSetup(listNetworks:)` reads. `settings` holds the scanner's password and Wi-Fi keys
    /// (encoded): never log it.
    public struct NetworkSetupReading: Sendable, Equatable {
        /// The setup version (`02.02` on the iX100 and the iX500).
        public let version: String
        /// The settings file (`FujitsuUSB.NetworkSetup.Settings`).
        public let settings: FujitsuUSB.NetworkSetup.Settings
        /// The 560-byte network state (docs/PROTOCOL-iX500-WiFi.md, `0x07`).
        public let networkState: [UInt8]
        /// The networks the scanner sees, when asked for.
        public let networks: [FujitsuUSB.NetworkSetup.Network]?

        /// Whether the scanner is on its network (byte 116 of the network state is 1).
        public var isJoined: Bool { networkState.count > 116 && networkState[116] == 1 }
        /// The scanner's own Wi-Fi MAC address (`FujitsuUSB.NetworkSetup.stateMACAddress`).
        public var macAddress: [UInt8]? { FujitsuUSB.NetworkSetup.stateMACAddress(networkState) }
    }

    /// Reads the scanner's Wi-Fi setup over Wi-Fi with control command 0x40 (`VENS.WiFiTool`) and changes nothing:
    /// registers, then reads the setup version, the settings file, the network state and, with `listNetworks`, the
    /// networks it sees, then releases it. The same reads as `USBScanner.readNetworkSetup` over USB, without the host
    /// table. Not while a scan runs. Checked on an iX100 only (firmware 0V00, 2026-11-30).
    public func readNetworkSetup(listNetworks: Bool = false) async throws -> NetworkSetupReading {
        guard !scanning else { throw ScannerError.alreadyScanning }
        scanning = true
        defer {
            scanning = false
            let waiters = idleWaiters
            idleWaiters = []
            for waiter in waiters { waiter.resume() }
        }
        guard scanner.model == .iX100 else { throw ScannerError.unsupportedModel(scanner.announcement.model) }
        guard let password = configuration.password ?? scanner.announcement.factoryPassword else {
            throw ScannerError.passwordRequired
        }
        typealias Setup = FujitsuUSB.NetworkSetup
        var failure: Error?
        var reading: NetworkSetupReading?
        do {
            try await register(password: password)
            let version = try await setupRead(.version, dataLength: 16).text
            guard let length = try await setupRead(.settingsLength, dataLength: 0).settingsLength,
                  length <= VENS.WiFiTool.blockLength - 16 else {
                throw ScannerError.unexpectedReply("settings length")
            }
            let settings = Setup.Settings(data: try await setupRead(.settings, dataLength: length).data)
            let state = try await setupRead(.networkState, dataLength: 560).data
            var networks: [Setup.Network]?
            if listNetworks {
                guard let list = Setup.Network.list(from: try await setupRead(.networks, dataLength: 1928).data) else {
                    throw ScannerError.unexpectedReply("networks")
                }
                networks = list
            }
            reading = NetworkSetupReading(version: version, settings: settings, networkState: state, networks: networks)
        } catch {
            failure = error
        }
        await Task { await self.finishSession() }.value
        if let failure { throw failure }
        guard let reading else { throw ScannerError.unexpectedReply("Wi-Fi setup") }
        return reading
    }

    /// One Wi-Fi setup read over control command 0x40. A reply that is not the opcode's, or not in the known shape
    /// (a busy answer has not been seen over Wi-Fi), is an error: the read is not repeated.
    private func setupRead(_ opcode: FujitsuUSB.NetworkSetup.Opcode, dataLength: Int) async throws
        -> FujitsuUSB.NetworkSetup.Reply {
        let name = "Wi-Fi setup \(String(opcode.rawValue, radix: 16))"
        let frame = try await control(.wifiTool, body: VENS.WiFiTool.request(opcode, dataLength: dataLength))
        guard let reply = VENS.WiFiTool.reply(frame), !reply.isBusy, reply.opcode == opcode.rawValue else {
            throw ScannerError.unexpectedReply(name)
        }
        return reply
    }

    // MARK: Standby

    /// What `standby(scanOnButton:onHold:noticePort:)` scans when the Scan button is pressed.
    public enum ButtonScan: Sendable {
        case iX100(VENS.IX100ScanParameters)
        /// Both sides as colour JPEGs, as `scan(_:includeBacks:)`.
        case iX500(VENS.ScanParameters, includeBacks: Bool = true)

        var job: Job {
            switch self {
            case .iX100(let parameters): .iX100(parameters)
            case .iX500(let parameters, let includeBacks): .iX500(parameters, includeBacks: includeBacks)
            }
        }
    }

    /// What happens while standing by, in order.
    public enum StandbyEvent: Sendable {
        /// Registered: the scanner sends its notices to this UDP port on this host.
        case listening(port: UInt16)
        /// A notice from the scanner, once (it sends each three times), with its bytes for diagnosis.
        case notice(VENS.Notice, bytes: [UInt8])
        /// A notice from an address other than the scanner's, once, and not acted on. Either another scanner
        /// (the lid-opened notice is broadcast), or this one with a new address: a scanner turned off and on can
        /// get a new DHCP lease, and its notices then never reach this standby. If it is this scanner, stop
        /// standing by and find it again (`ScannerDiscovery.locateSelected` with its saved record).
        case noticeFromAnotherAddress(VENS.Notice, sender: [UInt8])
        /// The 32-byte hardware status (`C2`), read straight after a Scan-button notice, before any scan.
        case hardwareStatus([UInt8])
        /// Registered again after the scanner announced it was turned on (the lid-opened notice).
        case registeredAgain
        /// The Scan button started a scan. `held` when it was held until the light flashed (iX500); `longPage`
        /// when the job is a long-page one (`VENS.PageSize.longPage`), as a hold gives by default.
        case scanStarted(longPage: Bool, held: Bool)
        case page(Page)
        /// The scan the button started is over and its job ended; the error, if it failed. Standing by goes on.
        case scanEnded((any Error)?)
    }

    /// Holds the scanner as ScanSnap Home does, waiting for its Scan button: registers (as a
    /// mobile client, as every session here does) with `noticePort` as the notification port, sends heartbeats,
    /// and reports the scanner's notices until the stream is dropped or its task cancelled. With `scanOnButton`,
    /// a Scan-button notice starts that scan on the same registration and its pages arrive as `.page` events.
    /// `onHold` is the scan for a held button (the iX500; the iX100's button has no hold). Without it, a hold scans
    /// `scanOnButton` as a long page when its page size is automatic, and as it is otherwise. Pass the same job as
    /// `scanOnButton` to scan a hold like a press and tell them apart by `.scanStarted`'s `held`.
    ///
    /// While standing by, other computers and phones get "busy" (-4) from the scanner. Also listens on
    /// `VENS.startupNoticePort` for the lid-opened notice, when that port is free, and registers again on it.
    /// ScanSnap Home can use that port too, and warns that its start-up notification port is taken when another
    /// program holds it first (an app's helper standing by from login, say). Pass `listensForStartupNotice: false`
    /// to leave it alone: only `noticePort` is bound, the lid-opened notice is not heard, and `.registeredAgain`
    /// never comes, so the app finds a scanner that was turned off and on by discovery and stands by again
    /// (checked on the iX500, 2026-12-21: the stream stays open and silent; not yet on the iX100).
    /// Pass 0 for `noticePort` to use any free port. Not while a scan runs (`ScannerError.alreadyScanning`).
    /// When another client takes the scanner (a phone, or ScanSnap Home over USB), the stream reports that notice
    /// and ends with `ScannerError.taken(by:)`, without sending a release.
    ///
    /// Checked on the iX500 (firmware 0U00) and the iX100 (0V00, in ScanSnap Cloud mode) on 2026-11-30: both send
    /// the Scan-button notice to this mobile registration, on any port it names, and a scan started by it worked at
    /// 150 dpi, on the iX100 on battery too, and twice in one session.
    /// Checks fresh discovery for a holder first. With `oneBatch`, supply a scan job and the
    /// scanner will be released after the first attempt, including a reported scan error.
    public func standby(scanOnButton: ButtonScan? = nil, onHold: ButtonScan? = nil,
                        noticePort: UInt16 = VENS.notificationPort, oneBatch: Bool = false,
                        listensForStartupNotice: Bool = true) -> AsyncThrowingStream<StandbyEvent, Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: StandbyEvent.self)
        for case .iX500(let parameters, _) in [scanOnButton, onHold].compactMap({ $0 }) {
            if let reason = Self.iX500Refusal(parameters) {
                continuation.finish(throwing: ScannerError.commandFailed(reason, nil))
                return stream
            }
        }
        if oneBatch && scanOnButton == nil {
            continuation.finish(throwing: ScannerError.commandFailed("oneBatch needs a scanOnButton job", nil))
            return stream
        }
        if onHold != nil, scanOnButton == nil || onHold?.job.model != scanOnButton?.job.model {
            continuation.finish(throwing: ScannerError.commandFailed("onHold needs a scanOnButton for the same model",
                                                                     nil))
            return stream
        }
        guard !scanning else {
            continuation.finish(throwing: ScannerError.alreadyScanning)
            return stream
        }
        scanning = true
        let jobs = scanOnButton.map { press in ButtonJobs(press: press.job, hold: onHold?.job ?? press.job.forLongPage, oneBatch: oneBatch) }
        let task = Task { await self.runStandby(jobs, noticePort, listensForStartupNotice, continuation) }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// The jobs a standing registration scans: one for a press, one for a hold.
    struct ButtonJobs: Sendable {
        let press: Job
        let hold: Job
        let oneBatch: Bool
    }

    private func runStandby(_ jobs: ButtonJobs?, _ port: UInt16, _ listensForStartupNotice: Bool,
                            _ continuation: AsyncThrowingStream<StandbyEvent, Error>.Continuation) async {
        defer {
            scanning = false
            let waiters = idleWaiters
            idleWaiters = []
            for waiter in waiters { waiter.resume() }
        }
        do {
            try await standbySession(jobs, port, listensForStartupNotice, continuation)
            continuation.finish()
        } catch {
            continuation.finish(throwing: error)
        }
    }

    private func standbySession(_ jobs: ButtonJobs?, _ port: UInt16, _ listensForStartupNotice: Bool,
                                _ continuation: AsyncThrowingStream<StandbyEvent, Error>.Continuation) async throws {
        guard let model = jobModel, model.wiFi == .vens, jobs == nil || jobs?.press.model == model else {
            throw ScannerError.unsupportedModel(scanner.announcement.model)
        }
        endsJobOnNewConnection = model == .iX500
        guard let password = configuration.password ?? scanner.announcement.factoryPassword else {
            throw ScannerError.passwordRequired
        }
        var listeners: [any VENSNoticeListener] = []
        var readers: [Task<Void, Never>] = []
        var heartbeat: (socket: any VENSDatagramSocket, task: Task<Void, Never>)?
        var failure: Error?
        do {
            let listener = try await transport.noticeListener(port: port)
            listeners.append(listener)
            // ScanSnap Home's helper may hold the start-up port; the button notices do not need it.
            // An app can leave it to Home altogether (`listensForStartupNotice`).
            if listensForStartupNotice, listener.port != VENS.startupNoticePort,
               let startup = try? await transport.noticeListener(port: VENS.startupNoticePort) {
                listeners.append(startup)
            }
            let (datagrams, feed) = AsyncStream.makeStream(of: (bytes: [UInt8], sender: [UInt8]).self)
            for each in listeners {
                readers.append(Task.detached {
                    while !Task.isCancelled {
                        do {
                            if let datagram = try await each.receive(timeout: .seconds(1)) { feed.yield(datagram) }
                        } catch {
                            break
                        }
                    }
                })
            }
            try await checkStandbyOwner()
            try await register(password: password, notificationPort: listener.port)
            heartbeat = try await startHeartbeat()
            continuation.yield(.listening(port: listener.port))
            // Each notice comes three times with the same counter (and the lid-opened one to two ports).
            var recent: [(event: ArraySlice<UInt8>, counter: UInt8)] = []
            var lastElsewhere: (sender: [UInt8], event: ArraySlice<UInt8>, counter: UInt8)?
            notices: for await (bytes, sender) in datagrams {
                guard let notice = VENS.Notice(bytes) else { continue }
                guard sender == scanner.announcement.ipAddress else {
                    // Another scanner, or this one at a new address (a new DHCP lease after it was turned off),
                    // which this standby cannot follow: reported, not acted on.
                    let key = (sender: sender, event: bytes[8..<12], counter: notice.counter)
                    if let lastElsewhere, lastElsewhere.sender == key.sender, lastElsewhere.event == key.event,
                       lastElsewhere.counter == key.counter { continue }
                    lastElsewhere = key
                    continuation.yield(.noticeFromAnotherAddress(notice, sender: sender))
                    continue
                }
                let key = (event: bytes[8..<12], counter: notice.counter)
                if recent.contains(where: { $0.event == key.event && $0.counter == key.counter }) { continue }
                if notice.event == .lidOpened { recent.removeAll() }
                recent.append(key)
                if recent.count > 16 { recent.removeFirst() }
                continuation.yield(.notice(notice, bytes: bytes))
                switch notice.event {
                case .scanButton:
                    // The notice is the same for a press and a hold: the hardware status tells them apart.
                    let status = try? await readHardwareStatus()
                    // A stop while the status was read must not feed a sheet (the `try?` hides its cancellation).
                    try Task.checkCancellation()
                    if let status { continuation.yield(.hardwareStatus(status)) }
                    if let jobs {
                        let held = status.flatMap(VENS.scanButton) == .held
                        try await buttonScan(held ? jobs.hold : jobs.press, held: held, continuation)
                        if jobs.oneBatch { break notices }
                    }
                case .lidOpened:
                    // The scanner was off, so its registration is gone; it may take a moment to answer.
                    registered = false
                    try await registerAgain(password: password, notificationPort: listener.port)
                    continuation.yield(.registeredAgain)
                case .taken(let taker):
                    // The reservation now belongs to the other client: a release from here must not reach it,
                    // and heartbeats keep nothing (iX500, 2026-12-03). The heartbeat stops below.
                    registered = false
                    throw ScannerError.taken(by: taker)
                default:
                    break
                }
            }
            try Task.checkCancellation()
        } catch {
            failure = error
        }
        for reader in readers { reader.cancel() }
        await Task { await self.finishSession() }.value
        if let heartbeat {
            heartbeat.task.cancel()
            await heartbeat.socket.close()
        }
        for listener in listeners { await listener.close() }
        if let failure, !(failure is CancellationError) { throw failure }
    }

    /// One hardware status read on a scan connection of its own, closed (and awaited) before this returns, so a
    /// scan started next never has two scan connections open.
    private func readHardwareStatus() async throws -> [UInt8] {
        let stream = try await openScanChannel()
        let reply: VENS.SCSIReply
        do {
            reply = try await command(stream, VENS.Command.hardwareStatus, inputLength: 0x20)
        } catch {
            await stream.close()
            throw error
        }
        await stream.close()
        guard reply.isGood else { throw ScannerError.unexpectedStatus("HardwareStatus", reply.status) }
        return reply.data
    }

    private func checkStandbyOwner() async throws {
        let fresh = try await ScannerDiscovery.find(using: transport, timeout: configuration.commandTimeout).announcement
        let selected = scanner.announcement
        guard fresh.ipAddress == selected.ipAddress, fresh.model == selected.model,
              fresh.macAddress == selected.macAddress else {
            throw ScannerError.unexpectedReply("Standby discovery no longer matches the selected scanner")
        }
        guard fresh.holder == nil, ![2, 3, 4].contains(fresh.holdStatus) else {
            throw ScannerError.registrationRefused(.busy)
        }
        try Task.checkCancellation()
    }

    private func registerAgain(password: String, notificationPort: UInt16) async throws {
        var attempt = 0
        while true {
            do {
                try await checkStandbyOwner()
                return try await register(password: password, notificationPort: notificationPort)
            } catch ScannerError.registrationRefused(.busy) {
                throw ScannerError.registrationRefused(.busy)
            } catch let error as ScannerError {
                attempt += 1
                if attempt == 3 { throw error }
                try await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// One scan started by the Scan button, on the standing registration. A failure is reported and standing by
    /// goes on, once the job is ended; a job that cannot be ended stops it (the clean-up then tries again, and
    /// does not release the scanner if that fails too).
    private func buttonScan(_ job: Job, held: Bool,
                            _ continuation: AsyncThrowingStream<StandbyEvent, Error>.Continuation) async throws {
        stopRequested = false
        blankPagesSkipped = 0
        continuation.yield(.scanStarted(longPage: job.isLongPage, held: held))
        var failure: Error?
        do {
            switch job {
            case .iX100(let parameters): try await scanPages(parameters) { continuation.yield(.page($0)) }
            case .iX500(let parameters, let includeBacks):
                try await scanDuplexJob(parameters, includeBacks: includeBacks) { continuation.yield(.page($0)) }
            }
        } catch {
            failure = error
        }
        if Task.isCancelled { throw failure ?? CancellationError() }
        guard await endOpenJob() else { throw failure ?? ScannerError.commandFailed("EndJob", nil) }
        continuation.yield(.scanEnded(failure))
    }

    // MARK: Session

    private func session(_ job: Job, _ continuation: AsyncThrowingStream<Page, Error>.Continuation) async throws {
        guard jobModel == job.model else { throw ScannerError.unsupportedModel(scanner.announcement.model) }
        // The iX500 answers the end of a job only on a new connection, once the scan connection is closed.
        endsJobOnNewConnection = job.model == .iX500
        guard let password = configuration.password ?? scanner.announcement.factoryPassword else {
            throw ScannerError.passwordRequired
        }
        var failure: Error?
        var heartbeat: (socket: any VENSDatagramSocket, task: Task<Void, Never>)?
        do {
            // Inside the clean-up path: a registration the scanner accepted is released even if what follows
            // it (the status read, or the reply itself) fails or is cancelled.
            try await register(password: password)
            heartbeat = try await startHeartbeat()
            switch job {
            case .iX100(let parameters): try await scanPages(parameters) { continuation.yield($0) }
            case .iX500(let parameters, let includeBacks):
                try await scanDuplexJob(parameters, includeBacks: includeBacks) { continuation.yield($0) }
            }
        } catch {
            failure = error
        }
        // Clean up in a task of its own, so a cancelled scan still ends the job and releases the scanner.
        await Task { await self.finishSession() }.value
        if let heartbeat {
            heartbeat.task.cancel()
            await heartbeat.socket.close()
        }
        if let failure { throw failure }
    }

    private func register(password: String, notificationPort: UInt16 = VENS.notificationPort) async throws {
        let body = try wire { () throws(VENSError) in
            try VENS.registrationBody(interfaceVersion: scanner.announcement.interfaceVersion,
                                      hostIP: scanner.localIPv4, password: password, registrant: registrant,
                                      date: Date(), timeZone: .current, notificationPort: notificationPort)
        }
        // Counted as registered from the moment the frame may reach the scanner, so a failure or cancellation
        // before the reply is read still releases it (a release from a client that does not hold it is ignored).
        registered = true
        let reply = try await control(.register, body: body)
        let status = try wire { () throws(VENSError) in try VENS.RegistrationStatus(reply: reply) }
        guard status == .accepted else {
            registered = false
            throw ScannerError.registrationRefused(status)
        }
        // The iOS app reads the status straight after registering; do the same (byte 11 of the reply looks
        // like the battery level).
        let statusReply = try await control(.status)
        lastStatus = VENS.ControlStatus(reply: statusReply)
        if let lastStatus { configuration.onProgress?(.scannerStatus(lastStatus)) }
    }

    /// Sends heartbeats until cancelled. If the socket closes (a network drop), it opens a new one.
    private func startHeartbeat() async throws -> (socket: any VENSDatagramSocket, task: Task<Void, Never>) {
        let first = try await transport.datagramSocket(port: VENS.discoveryPort)
        let holder = SocketHolder(first)
        let transport = transport
        let (hostIP, mac, interval) = (scanner.localIPv4, mac, configuration.heartbeatInterval)
        let task = Task {
            while !Task.isCancelled {
                var socket = holder.socket
                let beat = VENS.probe(hostIP: hostIP, hostMAC: mac, replyPort: socket.localPort,
                                      flag: VENS.heartbeatFlag, sequence: 1)
                try? await socket.send(beat)
                // Drain the scanner's 12-byte answers while waiting.
                let until = ContinuousClock.now + interval
                while ContinuousClock.now < until, !Task.isCancelled {
                    do {
                        _ = try await socket.receive(timeout: until - ContinuousClock.now)
                    } catch {
                        await socket.close()
                        guard let reopened = try? await transport.datagramSocket(port: VENS.discoveryPort) else {
                            try? await Task.sleep(until: until, clock: .continuous)
                            break
                        }
                        socket = reopened
                        holder.socket = reopened
                        break
                    }
                }
            }
        }
        return (HolderSocket(holder), task)
    }

    /// Ends an open job (on the scan connection, or a new one if that is gone) and releases the scanner.
    /// If the job cannot be ended, the scanner is not released: an iX100 released mid-job stays busy until it
    /// is power-cycled, while an unreleased session lapses about 40 s after the heartbeats stop.
    private func finishSession() async {
        configuration.onProgress?(.finishing)
        let jobEnded = await endOpenJob()
        if registered {
            if jobEnded { _ = try? await control(.release) }
            registered = false
        }
    }

    /// Ends an open job (on the scan connection, or a new one if that is gone) and closes the scan connection,
    /// keeping the registration. True if no job is left open.
    private func endOpenJob() async -> Bool {
        var jobEnded = true
        if jobOpen {
            jobEnded = false
            if !endsJobOnNewConnection, let stream = scanStream,
               (try? await command(stream, VENS.Command.endJob))?.isGood == true {
                jobEnded = true
            }
            if !jobEnded, let stream = scanStream {
                await stream.close()
                scanStream = nil
            }
            if !jobEnded, let stream = try? await openScanChannel() {
                jobEnded = (try? await command(stream, VENS.Command.endJob))?.isGood == true
                await stream.close()
            }
            jobOpen = false
        }
        if let stream = scanStream {
            await stream.close()
            scanStream = nil
        }
        return jobEnded
    }

    /// One short job per feed: wait until a sheet is loaded, then start the job, feed and read, read any further
    /// image the scanner holds (two slips side by side give two), and end the job. A sheet that comes back with
    /// no image (seen with blank sheets) is counted in `blankPagesSkipped` and not yielded.
    private func scanPages(_ parameters: VENS.IX100ScanParameters, _ emit: (Page) -> Void) async throws {
        let block = VENS.iX100ParameterBlock(parameters)
        var index = 0
        var sheetsFed = 0
        // Every feed is its own job, counting images from 0; it is ended before the one-byte index could wrap.
        while !stopRequested {
            let first = sheetsFed == 0
            let stream = try await openScanChannel()
            scanStream = stream
            let timeout = first ? configuration.firstSheetTimeout : configuration.nextSheetTimeout
            guard try await waitForSheet(stream, timeout: timeout) else {
                await stream.close()
                scanStream = nil
                if first, !stopRequested { throw ScannerError.noSheet }
                return
            }
            try await expectGood("CancelRead", stream, VENS.Command.cancelRead)
            try await expectGood("SetParameters", stream, VENS.iX100SetParametersCommand(length: block.count),
                                 output: block)
            jobOpen = true
            try await expectGood("StartJob", stream, VENS.Command.startJob,
                                 output: [UInt8](repeating: 0, count: 8), inputLength: 8)
            let feed = try await command(stream, VENS.Command.startPaper)
            if feed.isCheckCondition {
                let sense = try await requestSense(stream)
                if sense.paperProblem == .feederEmpty {
                    // The sheet was taken out between the sensor reading and the feed.
                    try await endJob(stream)
                    if first { throw ScannerError.noSheet }
                    return
                }
                throw sense.paperProblem != nil ? ScannerError.paper(sense) : ScannerError.commandFailed("StartPaper", sense)
            } else if !feed.isGood {
                throw ScannerError.unexpectedStatus("StartPaper", feed.status)
            }
            // Each job counts images from 0. Two slips fed side by side come back as two images of one feed:
            // after the first, the status still reads loaded, and the iOS app starts the next image (`E0`) and
            // reads index 1 in the same job (capture, 2026-12-01). Ending the job instead drops the second slip.
            // It is read even after a stop was asked for, as it has already gone through the scanner.
            var imageIndex = 0
            while true {
                configuration.onProgress?(.reading(page: index))
                let image = try await readImage(stream, index: imageIndex)
                sheetsFed += 1
                if image.isEmpty {
                    // Some blank sheets come back with no image, in colour and automatic modes (2026-11-27):
                    // the scanner's blank-page removal (`D4` byte 8).
                    blankPagesSkipped += 1
                    configuration.onProgress?(.blankSheetSkipped)
                } else {
                    configuration.onProgress?(.pageRead(page: index, bytes: image.count))
                    emit(Page(index: index, format: parameters.returnsTIFF ? .tiff : .jpeg,
                              data: Data(image), side: .front, sheet: index))
                    index += 1
                }
                try Task.checkCancellation()
                guard imageIndex + 1 < VENS.maximumSheetsPerJob,
                      try await holdsAnotherImage(stream),
                      try await startNextImage(stream)
                else { break }
                imageIndex += 1
            }
            try await endJob(stream)
            await stream.close()
            scanStream = nil
            try Task.checkCancellation()
        }
    }

    /// Whether the iX100 still reads loaded right after an image: a second slip fed beside the first, or a
    /// sheet put in at once.
    private func holdsAnotherImage(_ stream: any VENSStream) async throws -> Bool {
        let status = try await command(stream, VENS.Command.hardwareStatus, inputLength: 0x20)
        guard status.isGood else { throw ScannerError.unexpectedStatus("HardwareStatus", status.status) }
        return VENS.iX100SheetReady(status.data) == true
    }

    /// `E0` for the next image in the job; false if the scanner answers that there is no paper after all.
    private func startNextImage(_ stream: any VENSStream) async throws -> Bool {
        let feed = try await command(stream, VENS.Command.startPaper)
        if feed.isGood { return true }
        guard feed.isCheckCondition else { throw ScannerError.unexpectedStatus("StartPaper", feed.status) }
        let sense = try await requestSense(stream)
        if sense.paperProblem == .feederEmpty { return false }
        throw sense.paperProblem != nil ? ScannerError.paper(sense) : ScannerError.commandFailed("StartPaper", sense)
    }

    // MARK: The iX500

    /// The iX500's job, per ScanSnack's notes (without the REQUEST SENSE Home sends after `D4`; the hardware
    /// status comes from waiting for paper): start the job (`D5`), `D8`, the window (`E9`) and parameters
    /// (`D4`); then for each sheet feed (`E0`), read the front (image index 2n) and the back (2n + 1), and read
    /// the image information. A feed answering 3/80/03 with the feeder empty ends the job; `finishSession` sends
    /// `D6` on a new connection. A new job is started before the one-byte image index could wrap.
    private func scanDuplexJob(_ parameters: VENS.ScanParameters, includeBacks: Bool,
                               _ emit: (Page) -> Void) async throws {
        var stream = try await openScanChannel()
        scanStream = stream
        guard try await waitForPaper(stream, timeout: configuration.firstSheetTimeout) else {
            if !stopRequested { throw ScannerError.noSheet }
            return
        }
        try await startDuplexJob(stream, parameters)
        var sheet = 0, sheetsInJob = 0, index = 0
        while !stopRequested {
            // The scanner picks the next sheet while it reads one, so the last sheet of a stack can have left the
            // feeder sensor already: feed once before trusting it. "Feeder empty" then means none was picked.
            // Ending the job instead left that sheet half picked (iX500 over Wi-Fi, firmware 0U00, 2026-12-04).
            var fed = false
            if sheet > 0, sheetsInJob < VENS.maximumSheetsPerJob {
                let status = try await command(stream, VENS.Command.hardwareStatus, inputLength: 0x20)
                guard status.isGood else { throw ScannerError.unexpectedStatus("HardwareStatus", status.status) }
                guard let paper = VENS.hopperHasPaper(status.data) else {
                    throw ScannerError.protocolError(.truncated(expected: 4, actual: status.data.count))
                }
                configuration.onProgress?(.hardwareStatus(Array(status.data.prefix(4))))
                try Task.checkCancellation()
                if stopRequested { return }
                // A second C2 can show empty because the scanner just picked the remaining
                // paper. Ask E0 once either way before waiting for newly loaded sheets.
                if paper { configuration.onProgress?(.sheetLoaded) }
                fed = try await feedSheet(stream, firstSheet: false)
            }
            if sheet > 0, !fed {
                guard try await waitForPaper(stream, timeout: configuration.nextSheetTimeout) else { return }
            }
            if sheetsInJob == VENS.maximumSheetsPerJob {
                // Never start a job over one that could not be ended: stop, and let the clean-up try again (and
                // not release the scanner if that fails too).
                guard await finishJobOnNewConnection() else { throw ScannerError.commandFailed("EndJob", nil) }
                stream = try await openScanChannel()
                scanStream = stream
                try await startDuplexJob(stream, parameters)
                sheetsInJob = 0
            }
            if !fed, try await !feedSheet(stream, firstSheet: sheet == 0) { return }
            let imageIndex = sheetsInJob * 2
            configuration.onProgress?(.reading(page: index))
            let front = try await readDuplexSide(stream, back: false, imageIndex: imageIndex)
            let back = try await readDuplexSide(stream, back: true, imageIndex: imageIndex + 1)
            // The image information after both sides gives the window's size, then the sheet's. At 600 dpi the JPEGs
            // have the whole window's height (5224 × 8808 for a 2768-line slip); at 300 dpi they already have the
            // sheet's (iX500, firmware 0U00, 2026-12-12). Each side is cut to the sheet's lines.
            let info = try await command(stream, VENS.imageInfoCommand(imageIndex: imageIndex + 1), inputLength: 0x20)
            let lines = info.isGood ? FujitsuUSB.PageSize(data: info.data)?.lines ?? 0 : 0
            for (side, image) in [(FujitsuUSB.Side.front, front), (.back, back)] where side == .front || includeBacks {
                guard !image.isEmpty else {
                    blankPagesSkipped += 1
                    configuration.onProgress?(.blankSheetSkipped)
                    continue
                }
                let cut = FujitsuUSB.cutting(image, to: lines)
                configuration.onProgress?(.pageRead(page: index, bytes: cut.count))
                emit(Page(index: index, format: .jpeg, data: Data(cut), side: side, sheet: sheet))
                index += 1
            }
            sheet += 1
            sheetsInJob += 1
            try Task.checkCancellation()
        }
    }

    /// Feeds an iX500 sheet (`E0`). False if the feeder was empty: the end of the job, or the paper was taken out
    /// after the sensor saw it. On the first sheet, paper still in the feeder means it did not feed: that reports
    /// the feed's sense, not an empty feeder.
    private func feedSheet(_ stream: any VENSStream, firstSheet: Bool) async throws -> Bool {
        let feed = try await command(stream, VENS.Command.startPaper)
        if feed.isGood { return true }
        guard feed.isCheckCondition else { throw ScannerError.unexpectedStatus("StartPaper", feed.status) }
        let sense = try await requestSense(stream)
        guard sense.paperProblem == .feederEmpty else {
            throw sense.paperProblem != nil ? ScannerError.paper(sense) : ScannerError.commandFailed("StartPaper", sense)
        }
        if firstSheet {
            let status = try await command(stream, VENS.Command.hardwareStatus, inputLength: 0x20)
            if VENS.hopperHasPaper(status.data) == true { throw ScannerError.paper(sense) }
            throw ScannerError.noSheet
        }
        return false
    }

    private func startDuplexJob(_ stream: any VENSStream, _ parameters: VENS.ScanParameters) async throws {
        jobOpen = true
        try await expectGood("StartJob", stream, VENS.Command.startJob, output: [UInt8](repeating: 0, count: 8),
                             inputLength: 8)
        try await expectGood("CancelRead", stream, VENS.Command.cancelRead)
        try await expectGood("SetPreReadMode", stream, VENS.Command.setPreReadMode, output: VENS.windowBlock(parameters))
        try await expectGood("SetParameters", stream, VENS.Command.setParameters, output: VENS.iX500ParameterBlock(parameters))
    }

    /// Closes the scan connection and ends the job on a new one, as the iX500 needs (it does not answer `D6` on
    /// the connection that started the job). True if the job ended.
    private func finishJobOnNewConnection() async -> Bool {
        if let stream = scanStream {
            await stream.close()
            scanStream = nil
        }
        guard let stream = try? await openScanChannel() else { return false }
        if (try? await command(stream, VENS.Command.endJob))?.isGood == true { jobOpen = false }
        await stream.close()
        return !jobOpen
    }

    /// Polls the iX500's feeder sensor (hardware status byte 3 bit 7 clear: paper in the feeder). It has no
    /// loading step. Returns false on timeout.
    private func waitForPaper(_ stream: any VENSStream, timeout: Duration) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        var lastStatus: [UInt8]?
        configuration.onProgress?(.waitingForSheet)
        while true {
            let status = try await command(stream, VENS.Command.hardwareStatus, inputLength: 0x20)
            guard status.isGood else { throw ScannerError.unexpectedStatus("HardwareStatus", status.status) }
            let head = Array(status.data.prefix(4))
            if head != lastStatus { configuration.onProgress?(.hardwareStatus(head)) }
            lastStatus = head
            guard let paper = VENS.hopperHasPaper(status.data) else {
                throw ScannerError.protocolError(.truncated(expected: 4, actual: status.data.count))
            }
            // A stop asked for while waiting wins over paper that arrives at the same moment.
            if stopRequested { return false }
            if paper {
                configuration.onProgress?(.sheetLoaded)
                return true
            }
            if ContinuousClock.now >= deadline || stopRequested { return false }
            try await Task.sleep(for: configuration.pollInterval)
        }
    }

    /// Reads one side's JPEG: reads of `VENS.readLength` until CHECK CONDITION with end of medium. Each read's
    /// data starts with the image index and a chunk number; a whole 300 dpi side has fitted in one read, and how
    /// the chunk number counts further reads is not known, so only the index is checked.
    private func readDuplexSide(_ stream: any VENSStream, back: Bool, imageIndex: Int) async throws -> [UInt8] {
        var image: [UInt8] = []
        let deadline = ContinuousClock.now + configuration.readTimeout
        while true {
            try Task.checkCancellation()
            let reply = try await command(stream, VENS.readImageCommand(back: back, imageIndex: imageIndex),
                                          inputLength: VENS.readLength, timeout: configuration.readTimeout)
            // GOOD with nothing would be read again for ever.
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
                // Not ready yet, as the iX500's USB reads answer (over Wi-Fi reads are said to wait instead); any
                // data with it is not image.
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

    private func endJob(_ stream: any VENSStream) async throws {
        try await expectGood("EndJob", stream, VENS.Command.endJob)
        jobOpen = false
    }

    /// Polls the hardware status until the scanner has loaded a sheet (`VENS.iX100SheetReady`). A sheet that
    /// only touches the entry slot is not ready (the app never feeds it; doing so stalled a read). After a
    /// page the sensor reads empty at once, as in the app's captures. Returns false on timeout.
    private func waitForSheet(_ stream: any VENSStream, timeout: Duration) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        var lastStatus: [UInt8]?
        var lastState: Progress?
        func report(_ state: Progress) {
            if state != lastState { configuration.onProgress?(state) }
            lastState = state
        }
        report(.waitingForSheet)
        while true {
            let status = try await command(stream, VENS.Command.hardwareStatus, inputLength: 0x20)
            guard status.isGood else { throw ScannerError.unexpectedStatus("HardwareStatus", status.status) }
            let head = Array(status.data.prefix(4))
            if head != lastStatus { configuration.onProgress?(.hardwareStatus(head)) }
            lastStatus = head
            let ready = VENS.iX100SheetReady(status.data)
            guard ready != nil else { throw ScannerError.protocolError(.truncated(expected: 3, actual: status.data.count)) }
            // A stop asked for while waiting wins over a sheet that is loaded at the same moment.
            if stopRequested { return false }
            if ready == true {
                report(.sheetLoaded)
                return true
            }
            report(VENS.hopperHasPaper(status.data) == true ? .sheetAtSlot : .waitingForSheet)
            if ContinuousClock.now >= deadline { return false }
            try await Task.sleep(for: configuration.pollInterval)
        }
    }

    /// Reads one page. A page larger than one read comes in several; every read after the first repeats the
    /// image's opening segments, which are checked and dropped (`VENS.iX100ContinuationPrefixLength`).
    private func readImage(_ stream: any VENSStream, index: Int) async throws -> [UInt8] {
        var image: [UInt8] = []
        var first = true
        while true {
            let reply = try await command(
                stream, VENS.readImageCommand(back: false, imageIndex: index, length: VENS.iX100ReadLength),
                inputLength: VENS.iX100ReadLength, timeout: configuration.readTimeout)
            // The chunk number stays 0 on the iX100's continuation reads.
            let piece = try wire { () throws(VENSError) in
                try VENS.ImageChunk(data: reply.data, imageIndex: index, chunk: 0)
            }
            if first {
                image += piece.bytes
            } else {
                let bytes = Array(piece.bytes)
                guard let prefix = VENS.iX100ContinuationPrefixLength(image), prefix >= 2,
                      image.count >= prefix, bytes.count >= prefix, bytes[2..<prefix] == image[2..<prefix]
                else { throw ScannerError.commandFailed("ReadImage: a continuation read in an unknown layout", nil) }
                image += bytes[prefix...]
            }
            first = false
            if reply.isGood { continue }
            guard reply.isCheckCondition else { throw ScannerError.unexpectedStatus("ReadImage", reply.status) }
            let sense = try await requestSense(stream)
            guard sense.endOfMedium else { throw ScannerError.commandFailed("ReadImage", sense) }
            return image
        }
    }

    // MARK: Channels

    /// One control command on its own connection, sent the moment the greeting arrives.
    private func control(_ command: VENS.ControlCommand, body: [UInt8] = []) async throws -> [UInt8] {
        let stream = try await transport.connect(port: VENS.controlPort)
        do {
            let greeting = try await stream.receiveFrame(timeout: configuration.commandTimeout)
            guard greeting.count == VENS.serverHeaderLength else {
                throw ScannerError.protocolError(.badLength(greeting.count))
            }
            try await stream.send(VENS.clientFrame(command: command.rawValue, mac: mac, body: body))
            let reply = try await stream.receiveFrame(timeout: configuration.commandTimeout)
            await stream.close()
            return reply
        } catch {
            await stream.close()
            throw error
        }
    }

    private func openScanChannel() async throws -> any VENSStream {
        let stream = try await transport.connect(port: VENS.scanPort)
        do {
            _ = try await stream.receiveFrame(timeout: configuration.commandTimeout)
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
            try await stream.send(VENS.scsiFrame(mac: mac, cdb: cdb, output: output, inputLength: inputLength))
            frame = try await stream.receiveFrame(timeout: timeout ?? configuration.commandTimeout)
        } catch {
            // A late reply could still arrive and be taken for the next command's: never reuse this
            // connection. The clean-up then ends the job on a new one.
            await stream.close()
            if let current = scanStream, current as AnyObject === stream as AnyObject { scanStream = nil }
            throw error
        }
        return try wire { () throws(VENSError) in try VENS.SCSIReply(frame: frame) }
    }

    private func expectGood(_ name: String, _ stream: any VENSStream, _ cdb: [UInt8], output: [UInt8] = [],
                            inputLength: Int = 0) async throws {
        let reply = try await command(stream, cdb, output: output, inputLength: inputLength)
        guard !reply.isGood else { return }
        guard reply.isCheckCondition else { throw ScannerError.unexpectedStatus(name, reply.status) }
        let sense = try? await requestSense(stream)
        throw ScannerError.commandFailed(name, sense)
    }

    private func requestSense(_ stream: any VENSStream) async throws -> SCSISense {
        let reply = try await command(stream, VENS.Command.requestSense, inputLength: 18)
        guard let sense = SCSISense(reply.data) else {
            throw ScannerError.protocolError(.truncated(expected: 18, actual: reply.data.count))
        }
        return sense
    }
}

/// The heartbeat's current socket, which the heartbeat task replaces if it closes.
final class SocketHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var current: any VENSDatagramSocket

    init(_ socket: any VENSDatagramSocket) {
        current = socket
    }

    var socket: any VENSDatagramSocket {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }
}

/// Closes whichever socket the heartbeat holds at the end.
struct HolderSocket: VENSDatagramSocket {
    let holder: SocketHolder
    init(_ holder: SocketHolder) { self.holder = holder }
    var localIPv4: [UInt8] { holder.socket.localIPv4 }
    var localPort: UInt16 { holder.socket.localPort }
    func send(_ bytes: [UInt8]) async throws { try await holder.socket.send(bytes) }
    func receive(timeout: Duration) async throws -> [UInt8]? { try await holder.socket.receive(timeout: timeout) }
    func close() async { await holder.socket.close() }
}
