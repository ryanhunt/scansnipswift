import Foundation
import os
import ScanSnipProtocol
import ScanSnipScanner

/// Scans from a ScanSnap over USB, in colour, grey or black and white, one sheet at a time. One scan at a time; a scan always ends the
/// job, after errors and cancellation too.
///
/// Checked on an iX100 (firmware 0V00, 2026-11-29) with ScanSnap Cloud mode off. A scanner waiting to scan for
/// ScanSnap Cloud (Scan button purple) refuses to feed (`SCSISense.PaperProblem.heldByCloudOrMobile`), so when
/// the hardware status shows it waiting, a scan first ends the wait as ScanSnap Home does.
///
/// The iX500 scans both sides of each sheet at once and compresses them itself, as ScanSnap Home has it do
/// (`FujitsuUSB.DuplexJPEGWindow`): each side becomes a page, colour pages are JPEG files (`PixelFormat.jpeg`), and
/// grey and black-and-white pages are made on this device from them. The model comes from INQUIRY unless
/// `Configuration.model` names it. The caller opens and closes the channel (`USBChannel.open()` on macOS, sandboxed or
/// not; `DriverKitChannel` on iPadOS).
///
/// Models not yet checked on hardware use the closest checked sequence with a warning
/// (`Progress.untestedModel`). Setup writes are refused on them.
///
/// ```swift
/// let channel = try USBChannel.open()
/// let scanner = USBScanner(channel: channel, configuration: .init(resolution: 300))
/// for try await page in await scanner.scan() {
///     save(page.data, format: page.format, width: page.width, height: page.height)
/// }
/// await channel.close()
/// ```
public actor USBScanner {
    public struct Configuration: Sendable {
        /// Dots per inch across and along the page: 150, 200, 300 or 600.
        /// Home uses 300 for requests below 300 on iX2400 and iX2500. Page.resolution reports the actual value.
        public var resolution: Int
        /// The pages' pixel format. Black and white is made on this device from grey (`PixelConversion`).
        public var colorMode: ColorMode = .color
        /// For grey and black-and-white pages, ask the scanner for grey: a third of colour's data over USB.
        /// When false the scanner reads colour and this device makes grey from it. The iX500 always sends colour.
        public var grayFromScanner = true
        /// The scanner's model, which decides the command sequence (`ScanSnapModel.usbSequence`); nil reads it from
        /// INQUIRY. A known untested USB identity takes precedence over either. A model without
        /// `supportsUSB` is refused. A model not yet checked on hardware (`ScanSnapModel.untestedWarning`) gets the
        /// sequence of the checked model it most resembles, with a warning (`Progress.untestedModel`, and the log).
        public var model: ScanSnapModel?
        /// On a duplex scanner (the iX500 and iX1500), return the back of each sheet too, as a page after the front. It
        /// scans both sides either way; false drops the backs.
        public var includeBacks = true
        /// On a touch-panel scanner (`panelUser`), whether a scan from a tile follows the settings chosen for it on the
        /// panel (`SSNR.Profile.scanSettings`): one side or both, colour, grey or black and white (made on the device,
        /// as here always), and the quality's resolution, in place of `colorMode`, `resolution` and `includeBacks`.
        /// Automatic values keep the app's (`following(_:)`). `.tile` reports the tile's settings either way.
        public var followsPanelSettings = true
        /// Have the scanner crop each side to the paper, leaving out the grey backing beside it. On by default; off,
        /// a side has the whole window's width, as ScanSnap Home asks for it. Only on models that do it
        /// (`ScanSnapModel.cropsToPaperOverUSB`: the iX1500 and the iX500); the iX100 is not yet checked and is sent
        /// Home's setup either way. At 600 dpi the iX1500 cuts only the length: each side keeps the window's whole width
        /// (checked twice on one sheet, 2026-12-12), so crop the width in the app; the iX500 crops the width at 600 dpi
        /// too (2026-12-13). Black and white made here from the iX1500 at 600 dpi is cut to the paper's width first
        /// (`PaperEdges`), as its backing turns white once thresholded; colour and grey there keep the whole width.
        public var cropsToPaper = true
        /// End the scan after this many sheets; nil scans until none is left. On the iX500 a sheet left in the
        /// feeder may already have started to feed: the scan ends with halt and cancel, which ejects it unscanned
        /// (checked 2026-11-30). On the iX1500 each sheet ejected drags the next part-way in, so every sheet left in
        /// the feeder is ejected unscanned, about a second each (checked 2026-12-09). On the iX100 a sheet already
        /// loaded stays loaded, and the next scan reads it (checked 2026-11-30).
        public var maximumSheets: Int?
        /// How long to wait for an ordinary command.
        public var commandTimeout: Duration = .seconds(10)
        /// How long to wait for one image read (the first waits while the sheet feeds).
        public var readTimeout: Duration = .seconds(30)
        /// How long to wait for the first sheet to be put in.
        public var firstSheetTimeout: Duration = .seconds(180)
        /// How long to wait for another sheet after a page; when it passes, the scan ends normally.
        public var nextSheetTimeout: Duration = .seconds(10)
        /// How often to read the paper sensor while waiting for a sheet.
        public var pollInterval: Duration = .milliseconds(200)
        /// While standing by (`standby(scanOnButton:)`), how often to read the hardware status for the Scan button.
        /// The iX500 shows a press for only about 0.1 s, as the button is let go (checked 2026-12-05).
        public var buttonPollInterval: Duration = .milliseconds(40)
        /// After the hold bit shows (the button still down), how long to wait for it to be let go before scanning
        /// anyway.
        public var buttonReleaseWait: Duration = .seconds(10)
        /// How long a scan the Scan button started waits for a sheet. The iX500's feeder sensor shows paper at
        /// once; a short wait lets a sheet put in the iX100 just after the press load.
        public var buttonSheetTimeout: Duration = .seconds(3)
        /// If a scan had to end the scanner's wait for ScanSnap Cloud, put it back to waiting when the scan ends,
        /// as ScanSnap Home does when it quits, so the Scan button sends to the cloud again. Otherwise the wait
        /// stays ended until the scanner is turned off.
        public var resumesCloudWaiting = true
        /// On a scanner with a touch panel (the iX1500), the panel user this host is over USB, and its tiles:
        /// `standby(scanOnButton:oneBatch:)` needs it there. Leave nil for `standbyOnExistingTile(_:)`.
        /// `addPanelUser()` writes it. The same identity as `IX1500Scanner`'s over Wi-Fi is the same user.
        public var panelUser: PanelUser?
        /// Called as a scan moves along. Called on the scanner's actor: hop to the main actor for UI state.
        public var onProgress: (@Sendable (Progress) -> Void)?

        public init(resolution: Int = 150, colorMode: ColorMode = .color) {
            self.resolution = resolution
            self.colorMode = colorMode
        }
    }

    /// A user of the touch panel (`Configuration.panelUser`): who it is, and the tiles it shows while chosen.
    public struct PanelUser: Sendable, Equatable {
        /// Keep it: the scanner's user and tiles name it. Over USB its host port is only announced.
        public var identity: IX1500Scanner.Identity
        /// The tiles, written whenever the user is chosen and the scanner lacks them (it keeps only the chosen
        /// user's).
        public var profiles: [SSNR.PanelProfile]

        public init(identity: IX1500Scanner.Identity, profiles: [SSNR.PanelProfile]) {
            self.identity = identity
            self.profiles = profiles
        }
    }

    public enum ColorMode: Sendable, Equatable {
        case color
        case gray
        /// One bit per pixel; pixels darker than `threshold` (of 255) are black.
        case blackAndWhite(threshold: UInt8 = 128)
    }

    /// How a page's `data` is laid out. Lines run from the edge fed first.
    public enum PixelFormat: Sendable, Equatable {
        /// 3 bytes per pixel: red, green, blue.
        case rgb8
        /// 1 byte per pixel, 0 black to 255 white.
        case gray8
        /// 1 bit per pixel, the most significant first, 1 black; each line padded to whole bytes.
        case blackAndWhite1
        /// A colour JPEG file, as the iX500 compresses it, with the page's real height in its frame header.
        case jpeg

        /// Bytes in one line of `width` pixels. 0 for JPEG, which is compressed: never divide by it; the page's
        /// `width` and `height` are the JPEG's.
        public func bytesPerLine(width: Int) -> Int {
            switch self {
            case .rgb8: width * 3
            case .gray8: width
            case .blackAndWhite1: (width + 7) / 8
            case .jpeg: 0
            }
        }
    }

    /// Where a scan is, reported through `Configuration.onProgress`.
    public enum Progress: Sendable, Equatable {
        /// Waiting for a sheet to be put in.
        case waitingForSheet
        /// The scanner has loaded a sheet (the iX500: the feeder holds paper); it is fed at once.
        case sheetLoaded
        /// Scanning the sheet that becomes this page (pages count from 0).
        case reading(page: Int)
        case pageRead(page: Int, lines: Int)
        /// A sheet came back with no image.
        case blankSheetSkipped
        /// The scanner was waiting to scan for ScanSnap Cloud; the wait was ended, as ScanSnap Home does.
        case endedCloudWaiting
        /// The scanner was put back to waiting for ScanSnap Cloud at the end of the scan.
        case resumedCloudWaiting
        /// Ending the job.
        case finishing
        /// The first 8 bytes of the hardware status whenever they change, for diagnosis.
        case hardwareStatus([UInt8])
        /// The scanner is a model not yet checked on hardware
        /// (`ScanSnapModel.untestedWarning`). Reported once per `USBScanner`, before anything is sent to it that
        /// depends on the model; also written to the log as a warning.
        case untestedModel(ScanSnapModel)
    }

    /// One side of a sheet, lines in the order the sheet was fed (the edge that went in first at the top).
    public struct Page: Sendable, Equatable {
        /// Pages count from 0 in a scan.
        public let index: Int
        public let width: Int
        public let height: Int
        public let resolution: Int
        public let format: PixelFormat
        /// `format.bytesPerLine(width:) * height` bytes, or a JPEG file.
        public let data: Data
        /// Which side of the sheet this is; always the front on a single-sided scanner.
        public var side: FujitsuUSB.Side = .front
        /// Sheets count from 0 in a scan; a duplex sheet gives two pages with the same number.
        public var sheet = 0
    }

    /// What `readInfo()` reports.
    public struct Info: Sendable, Equatable {
        /// Vendor, product and firmware revision.
        public let inquiry: VENS.Inquiry?
        /// The 32-byte hardware status (iX100: byte 2 bit 7, a sheet is loaded; iX500: byte 3 bit 7 clear, paper
        /// in the feeder).
        public let hardwareStatus: [UInt8]

        /// The scanner's own limits (resolutions, page size, colour modes), or nil if it did not answer them.
        public let limits: FujitsuUSB.VitalProductData?

        /// The page counters (total sheets, the roller set), read only from models with
        /// `ScanSnapModel.readsPageCountOverUSB` (the iX500 and iX1500); nil elsewhere or if the scanner did not answer.
        public var pageCount: FujitsuUSB.PageCount? = nil

        /// The scanner is waiting to scan for ScanSnap Cloud (Scan button purple); `scan()` ends the wait first.
        public var isWaitingToScan: Bool { FujitsuUSB.isWaitingToScan(hardwareStatus: hardwareStatus) }
    }

    private let channel: any SCSIChannel
    private var configuration: Configuration
    /// The configuration now: the app's, except during a tile scan that follows the panel.
    var configurationForTesting: Configuration { configuration }
    private let window: FujitsuUSB.Window
    private var scanning = false
    private var stopRequested = false
    private var jobStarted = false
    private var endedCloudWait = false
    /// Whether this scan uses the iX500's duplex JPEG sequence.
    private var duplexJPEG = false
    private var ricohWindow: FujitsuUSB.RicohWindow?
    /// Whether this scan uses the S1500's sequence (`ScanSnapModel.USBSequence.s1500`): the S1500, S510 and S500.
    private var s1500Sequence = false
    /// The colour layout the S1500-family scanner accepted, once found (`FujitsuUSB.S1500.ColorLayout`).
    private var s1500Layout: FujitsuUSB.S1500.ColorLayout?
    /// Whether the scanner picks the next sheet while reading one, so its feeder can read empty with a sheet still to
    /// scan (the iX1500 over USB, 2026-12-06).
    private var picksAhead = false
    /// The active USB panel protocol, if any. Only the iX1500 has a verified batch display command.
    private var panelModel: ScanSnapModel?
    /// Whether this scan asks the scanner to crop to the paper: `Configuration.cropsToPaper` on a model that does it.
    private var cropsOnScanner = false
    /// The iX1500 at 600 dpi cuts only the length, so black and white made here is cut to the paper's width first.
    private var cropsWidthOnDevice = false
    /// The job already ended with a feed answered 3/80/03, so `finish` sends no other.
    private var jobEndedByFeed = false
    /// Whether `Progress.untestedModel` has been reported.
    private var warnedUntested = false
    private static let log = Logger(subsystem: "ScanSnip", category: "USBScanner")
    private var lastStatus: [UInt8] = []
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    /// Sheets that came back with no image during the last scan.
    public private(set) var blankPagesSkipped = 0

    public init(channel: any SCSIChannel, configuration: Configuration = .init()) {
        precondition([150, 200, 300, 600].contains(configuration.resolution), "Resolution is 150, 200, 300 or 600")
        self.channel = channel
        var configuration = configuration
        // A shared inquiry name (notably iX100 for 05CA:03C8) must never enable a checked model's writes.
        if let attached = channel.connectedModel, !attached.isCheckedOnHardware { configuration.model = attached }
        self.configuration = configuration
        let composition: FujitsuUSB.Composition = configuration.colorMode == .color || !configuration.grayFromScanner
            ? .color : .gray
        window = FujitsuUSB.Window(resolution: configuration.resolution, composition: composition)
    }

    /// Scans sheets until none is put in within `nextSheetTimeout` after the last page. Pages arrive as they
    /// are read. Stop iterating, or cancel the task, to end early; the job is still ended, in the background:
    /// await `waitUntilIdle()` before scanning again or closing the channel.
    public func scan() -> AsyncThrowingStream<Page, Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Page.self)
        guard !scanning else {
            continuation.finish(throwing: ScannerError.alreadyScanning)
            return stream
        }
        scanning = true
        stopRequested = false
        blankPagesSkipped = 0
        let task = Task { await self.run(continuation) }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Ends the scan normally once the sheet being scanned, if any, is read.
    public func stopAfterCurrentSheet() {
        if scanning { stopRequested = true }
    }

    /// Returns once no scan (or other call: a read, recovery or setup session) is running.
    public func waitUntilIdle() async {
        guard scanning else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    /// Reads INQUIRY, the scanner's limits, the hardware status and, on the iX500 and iX1500, the page counters. Not
    /// during a scan.
    public func readInfo() async throws -> Info {
        try await exclusively {
            try await self.wake()
            return try await self.identify()
        }
    }

    /// INQUIRY, the limits page, the hardware status and the page counters, on a scanner already awake.
    private func identify() async throws -> Info {
        let inquiry = try await command("INQUIRY", FujitsuUSB.Command.inquiry, inputLength: 0x60)
        let limits = try? await command("INQUIRY limits", FujitsuUSB.Command.inquiryLimits, inputLength: 0x90)
        let model = configuration.model
            ?? ScanSnapModel.matching(inquiryProduct: VENS.Inquiry(data: inquiry)?.product ?? "")
        if let model { warnIfUntested(model) }
        let status = try await hardwareStatus(s1500: model?.usbSequence == .s1500)
        // A read that changes nothing, sent only where ScanSnap Home was seen sending it.
        let count = model?.readsPageCountOverUSB == true
            ? try? await diagnostic("READ COUNT", FujitsuUSB.PageCount.request, replyLength: FujitsuUSB.PageCount.replyLength)
            : nil
        return Info(inquiry: VENS.Inquiry(data: inquiry), hardwareStatus: status,
                    limits: limits.flatMap(FujitsuUSB.VitalProductData.init(data:)),
                    pageCount: count.flatMap(FujitsuUSB.PageCount.init(data:)))
    }

    /// What `recover()` found.
    public struct Recovery: Sendable, Equatable {
        /// Bytes an earlier session left queued, read and dropped.
        public let bytesDropped: Int
        /// Sense data a command cut short left pending, if any (no sense key when nothing was pending).
        public let pendingSense: SCSISense?
        /// INQUIRY, the limits, the hardware status and the page counters, read afterwards.
        public let info: Info
    }

    /// Gets a scanner that an earlier session left mid-command answering again, then identifies it, as ScanSnap
    /// Home's "Recover USB" re-finds the scanner. Home's capture (iX500, 2026-11-30) shows no USB reset, only its usual
    /// find sequence; this sends the parts of it that change nothing (TEST UNIT READY, INQUIRY, the limits page, the
    /// hardware status) and leaves out its writes (MODE SELECT pages `2C` and `3A`, `FIRST READ DATE`). First it
    /// clears halts and drops data still queued (`SCSIChannel.flush()`), wakes the scanner, and reads any pending
    /// sense. It cannot help a scanner that has stopped answering altogether: turn that one off and on (or
    /// `DriverKitChannel.resetDevice()` on an iPad). Not during a scan.
    public func recover() async throws -> Recovery {
        try await exclusively {
            let dropped = await self.channel.flush()
            try await self.wake()
            let sense = try? await self.requestSense()
            return Recovery(bytesDropped: dropped, pendingSense: sense, info: try await self.identify())
        }
    }

    // MARK: Automatic power-off (iX500)

    /// Reads the automatic power-off setting (`GET POWOFF TIME `, two bytes). Not during a scan. Read on the iX500.
    public func readPowerOff() async throws -> VENS.PowerOff {
        try await exclusively {
            try await self.wake()
            return try await self.powerOff()
        }
    }

    /// The automatic power-off setting before and after `setPowerOff(_:)`.
    public struct PowerOffChange: Sendable, Equatable {
        public let before: VENS.PowerOff
        public let after: VENS.PowerOff
    }

    /// Sets the automatic power-off time as ScanSnap Home for Windows does over USB (capture, iX500 firmware 0U00,
    /// 2026-12-03): reads it, writes `SET POWOFF TIME ` with `VENS.PowerOff.writingOverUSB(_:)` (byte 1 `1e`, as
    /// Home writes it whatever it read), and reads it back, throwing `ScannerError.unexpectedReply` unless it reads back as `choice`. A setting
    /// the scanner keeps. iX500 only: anything else throws `ScannerError.unsupportedModel` before writing (the iX100
    /// has a battery-save time instead, not captured over USB). Not during a scan.
    public func setPowerOff(_ choice: VENS.PowerOff.Choice) async throws -> PowerOffChange {
        try await exclusively {
            try await self.wake()
            guard try await self.usbModel() == .iX500 else { throw ScannerError.unsupportedModel("not an iX500") }
            let before = try await self.powerOff()
            let data = FujitsuUSB.PowerOff.set(before.writingOverUSB(choice))
            try await self.command("SET POWOFF TIME", FujitsuUSB.Command.sendDiagnostic(length: data.count),
                                   output: data)
            let after = try await self.powerOff()
            guard after.choice == choice else {
                throw ScannerError.unexpectedReply("power-off read back as "
                    + after.bytes.map { String(format: "%02x", $0) }.joined(separator: " "))
            }
            return PowerOffChange(before: before, after: after)
        }
    }

    /// `GET POWOFF TIME ` on a scanner already awake.
    private func powerOff() async throws -> VENS.PowerOff {
        let answer = try await diagnostic("GET POWOFF TIME", FujitsuUSB.PowerOff.get,
                                          replyLength: FujitsuUSB.PowerOff.replyLength)
        guard let value = VENS.PowerOff(data: answer) else { throw ScannerError.unexpectedReply("GET POWOFF TIME") }
        return value
    }

    // MARK: Wi-Fi setup (iX500)

    /// What `readNetworkSetup(listNetworks:)` reads. `settings` holds the scanner's password and Wi-Fi keys
    /// (encoded): never log it.
    public struct NetworkSetupReading: Sendable, Equatable {
        /// The setup version (`02.02` on the iX500).
        public let version: String
        /// The settings file (`FujitsuUSB.NetworkSetup.Settings`).
        public let settings: FujitsuUSB.NetworkSetup.Settings
        /// The 560-byte network state (docs/PROTOCOL-iX500-WiFi.md, `0x07`).
        public let networkState: [UInt8]
        /// The networks the scanner sees, when asked for.
        public let networks: [FujitsuUSB.NetworkSetup.Network]?
        /// The host table (computers paired for Wi-Fi): byte 0 the number of hosts, then host IDs.
        public let hostTable: [UInt8]

        /// Whether the scanner is on its network (byte 116 of the network state is 1).
        public var isJoined: Bool { networkState.count > 116 && networkState[116] == 1 }
        /// The scanner's IPv4 address, netmask and gateway as the network state gives them (`0.0.0.0` before joining).
        public var addresses: (address: String, netmask: String, gateway: String)? {
            FujitsuUSB.NetworkSetup.stateAddresses(networkState)
        }
        /// The scanner's own Wi-Fi MAC address (`FujitsuUSB.NetworkSetup.stateMACAddress`), the one its Wi-Fi
        /// discovery reply carries.
        public var macAddress: [UInt8]? { FujitsuUSB.NetworkSetup.stateMACAddress(networkState) }
        /// Whether the settings file says DHCP (`[wlan] DhcpMode` 1); nil when it has no such key.
        public var usesDHCP: Bool? { settings.value("DhcpMode", in: "wlan").map { $0 == "1" } }
        /// The number of computers paired for Wi-Fi (byte 0 of the host table).
        public var hostCount: Int? { hostTable.first.map(Int.init) }
        /// The scanner's password, the one Wi-Fi registration asks for (`PwdCode`, decoded). Never log it.
        public var password: String? { settings.secret("PwdCode", in: "conn") }
    }

    /// Reads the Wi-Fi setup over USB, as ScanSnap Home does before changing it, and changes nothing:
    /// `SETUP NET START`, the setup version, the settings file, the network state, the networks it sees (only with
    /// `listNetworks`: the scanner looks for networks, a few seconds), the host table, then `SETUP NET END`, which
    /// is sent even when a read fails. Not during a scan. Checked on the iX500 and the iX100 (2026-11-30).
    public func readNetworkSetup(listNetworks: Bool = false) async throws -> NetworkSetupReading {
        try await inSetupSession { try await self.readSetup(listNetworks: listNetworks) }
    }

    /// The scanner's own Wi-Fi MAC address, read over USB: `SETUP NET START`, the network state (`0x07`), then
    /// `SETUP NET END`, sent even when the read fails. Changes nothing. A scanner found on Wi-Fi with the same address
    /// (`VENS.Announcement.hasMACAddress`) is this one, even when renamed (its Wi-Fi name then has no serial
    /// number). Not during a scan. Throws `ScannerError.unexpectedReply` if the state holds no MAC address.
    public func readWiFiMACAddress() async throws -> [UInt8] {
        let state = try await inSetupSession {
            try await self.setupRead(.networkState, dataLength: 560).data
        }
        guard let mac = FujitsuUSB.NetworkSetup.stateMACAddress(state) else {
            throw ScannerError.unexpectedReply("network state without a MAC address")
        }
        return mac
    }

    /// What `reapplyNetwork()` read before and after the join.
    public struct NetworkReapplying: Sendable, Equatable {
        public let before: NetworkSetupReading
        public let after: NetworkSetupReading

        /// The settings file came back as it was, the expected result of re-applying.
        public var settingsUnchanged: Bool { before.settings == after.settings }
    }

    /// Joins the network the scanner is already set up for again: the one write ScanSnap Home makes when the same
    /// network is applied again, with the join built from the settings file (`Settings.rejoinPayload`, byte for byte
    /// what Home sent) and nothing else changed. In one setup session: the reads of `readNetworkSetup(listNetworks:
    /// true)`, the join (`0x1006`, answered busy while the scanner rejoins, a few seconds), the reads again, then
    /// `SETUP NET END`, sent even when a step fails. The scanner leaves Wi-Fi while it rejoins. Only a network saved
    /// as `WPA2`/`AES` (the iX500) or `MIX`/`AUTO` (the iX100), with `WifiMode` 0 or 2 (`Settings.joinsNetworks`), is
    /// re-applied; otherwise it throws `ScannerError.setupRefused` before writing. Does not touch the host table.
    /// Checked on an iX500 and an iX100 (`MIX`/`AUTO`, `WifiMode` 2; 2026-11-30).
    public func reapplyNetwork() async throws -> NetworkReapplying {
        try await inSetupSession(writing: "re-applying its network") {
            typealias Setup = FujitsuUSB.NetworkSetup
            let before = try await self.readSetup(listNetworks: true)
            let settings = before.settings
            guard settings.joinsNetworks else {
                throw ScannerError.setupRefused("the scanner is not set to join a network (WifiMode is not 0 or 2)")
            }
            guard settings.savedSecurity != nil else {
                throw ScannerError.setupRefused("only a network saved as WPA2/AES or MIX/AUTO is re-applied")
            }
            guard let payload = settings.rejoinPayload, settings.secret("SecKey", in: "wlan") != nil else {
                throw ScannerError.setupRefused("the settings file has no network to re-apply")
            }
            let result = try await self.join(payload)
            guard result == 0 else { throw ScannerError.networkJoinFailed(result: result, restored: false) }
            let after = try await self.readSetup(listNetworks: false)
            return NetworkReapplying(before: before, after: after)
        }
    }

    /// What `joinNetwork(ssid:passphrase:)` read before and after the join.
    public struct NetworkJoining: Sendable, Equatable {
        public let before: NetworkSetupReading
        public let after: NetworkSetupReading
    }

    /// Joins the scanner to the network `ssid` with `passphrase`, as ScanSnap Home's Wi-Fi settings do: in one setup
    /// session, the reads of `readNetworkSetup(listNetworks: true)`, the join (`0x1006`, the passphrase encoded as the
    /// settings file holds it), the reads again, then `SETUP NET END`, sent even when a step fails. The scanner
    /// leaves Wi-Fi while it joins. Does not touch the host table.
    ///
    /// Before writing it throws `ScannerError.setupRefused` unless the scanner is set to join networks (`WifiMode`
    /// 0, or 2 on the iX100), the network is among those it sees (scanning up to `joinScans` times, since one scan
    /// can miss a network in range), as WPA2/AES (the only kind joined so far), and the
    /// passphrase has 8 to 63 printable characters. The join carries the authentication and cipher the scanner has
    /// saved for its network (`Settings.savedSecurity`: `MIX`/`AUTO` on the iX100), else the network's own; the iX100
    /// saved `MIX`/`AUTO` after a join by ScanSnap Home, which was not captured, so its join's words are inferred.
    ///
    /// **A wrong passphrase:** the scanner answers busy for about 13 s, then `joinFailedResult`, and has saved the
    /// wrong key over the one that worked (ScanSnap Home capture, 2026-11-30). This then re-sends the join of the
    /// network it had before, built from the settings file read first (as `reapplyNetwork()` does), and throws
    /// `ScannerError.networkJoinFailed` saying whether that worked. Checked on an iX500 (2026-11-30): its own
    /// network, another, an iPhone's hotspot, and a wrong passphrase followed by a successful rejoin. Not yet run on
    /// the iX100. A join that gets no result (it times out, or USB fails) also re-sends the previous network's
    /// join, then throws its own error; that path has not been seen on hardware.
    ///
    /// `ssid` is matched with `Network.named`, which ignores the style of apostrophes and quotes, and the join
    /// carries the name as the scanner listed it.
    public func joinNetwork(ssid: String, passphrase: String) async throws -> NetworkJoining {
        typealias Setup = FujitsuUSB.NetworkSetup
        guard Setup.isValidPassphrase(passphrase) else {
            throw ScannerError.setupRefused("a WPA2 passphrase has 8 to 63 printable characters")
        }
        guard let encodedKey = Setup.encodeSecret(passphrase) else {
            throw ScannerError.setupRefused("the passphrase cannot be encoded")
        }
        return try await inSetupSession(writing: "joining a network") {
            let before = try await self.readSetup(listNetworks: true)
            guard before.settings.joinsNetworks else {
                throw ScannerError.setupRefused("the scanner is not set to join a network (WifiMode is not 0 or 2)")
            }
            // One scan can miss a network in range (the iX500's lists of the same place held 7 to 11 networks,
            // and once missed an iPhone hotspot that later scans found; ScanSnap Home scans twice before joining).
            var seen = before.networks ?? []
            var found = Setup.Network.named(ssid, in: seen)
            var scans = 1
            while found == nil, scans < Self.joinScans {
                seen = try await self.scanNetworks()
                found = Setup.Network.named(ssid, in: seen)
                scans += 1
            }
            guard let network = found else {
                throw ScannerError.setupRefused("the scanner does not see that network (\(scans) scans; the last "
                                                + "saw \(seen.count) networks)")
            }
            guard network.authentication == "WPA2", network.cipher == "AES" else {
                throw ScannerError.setupRefused("only a WPA2/AES network is joined")
            }
            // The words the scanner saves after a join (MIX/AUTO on the iX100), else the network's own (WPA2/AES).
            let security = before.settings.savedSecurity ?? (network.authentication, network.cipher)
            guard let payload = Setup.joinPayload(ssid: network.ssid, authentication: security.authentication,
                                                  cipher: security.cipher, encodedKey: encodedKey) else {
                throw ScannerError.setupRefused("the network's name is too long")
            }
            // The scanner saves the key it is given before it knows whether it works, so whenever the join is not
            // known to have worked (a failure result, or no result: a timeout or USB error), the network it had
            // before is joined again.
            func restore() async -> Bool {
                guard let previous = before.settings.rejoinPayload, previous != payload else { return false }
                return (try? await self.join(previous)) == 0
            }
            let result: UInt32
            do {
                result = try await self.join(payload)
            } catch {
                _ = await restore()
                throw error
            }
            guard result == 0 else {
                throw ScannerError.networkJoinFailed(result: result, restored: await restore())
            }
            return NetworkJoining(before: before, after: try await self.readSetup(listNetworks: false))
        }
    }

    /// Sends a join inside a session and returns its result (0 when the scanner joined).
    private func join(_ payload: [UInt8]) async throws -> UInt32 {
        typealias Setup = FujitsuUSB.NetworkSetup
        return try await setupCommand("SETUP NET CMD 1006", Setup.joinRequest(payload), opcode: Setup.joinOpcode,
                                      replyLength: Setup.joinReplyLength).result
    }

    /// What `setAddressing(_:allowingOtherSubnet:)` read before and after the change.
    public struct AddressChange: Sendable, Equatable {
        public let before: NetworkSetupReading
        public let after: NetworkSetupReading
    }

    /// Sets how the scanner gets its IPv4 address on its network, as ScanSnap Home's Wi-Fi tool does (`0x1003`, USB
    /// capture of Home for Windows and an iX500, firmware 0U00, 2026-12-03): in one setup session the reads, the write
    /// (busy about 1 s), the reads again, then `SETUP NET END`, sent even when a step fails. The scanner takes the
    /// address at once. For `.dhcp` the payload carries the settings file's current addresses, as Home's did; the
    /// scanner then wrote `0.0.0.0` into them.
    ///
    /// **A fixed address the network does not route leaves the scanner out of reach over Wi-Fi** (it took an address
    /// outside its network's subnet without complaint, 2026-12-03) until it is set back over USB. So before writing
    /// this throws `ScannerError.setupRefused` when a fixed address has a `problem`, and, unless `allowingOtherSubnet`,
    /// when the scanner is on its network and the address or gateway lies outside the subnet it has there. Does not
    /// touch the network, its key or the host table. Checked on an iX500 (firmware 0U00, 2026-12-03): a fixed address
    /// in its subnet, then another (it answered there about 20 s later), then DHCP again; not on the iX100.
    public func setAddressing(_ addressing: FujitsuUSB.NetworkSetup.Addressing, allowingOtherSubnet: Bool = false)
        async throws -> AddressChange {
        typealias Setup = FujitsuUSB.NetworkSetup
        if let problem = addressing.problem { throw ScannerError.setupRefused(problem) }
        return try await inSetupSession(writing: "setting its address") {
            let before = try await self.readSetup(listNetworks: false)
            guard before.settings.joinsNetworks else {
                throw ScannerError.setupRefused("the scanner is not set to join a network (WifiMode is not 0 or 2)")
            }
            if case let .fixed(address, _, gateway) = addressing, !allowingOtherSubnet, before.isJoined,
               let current = before.addresses, let here = Setup.ipv4(current.address), here != 0,
               let mask = Setup.ipv4(current.netmask), mask != 0 {
                let subnet = here & mask
                guard Setup.ipv4(address).map({ $0 & mask == subnet }) == true,
                      Setup.ipv4(gateway).map({ $0 & mask == subnet }) == true else {
                    throw ScannerError.setupRefused("the address or gateway is outside the subnet the scanner is on "
                        + "now (\(current.address)/\(current.netmask)); the scanner would be out of reach over Wi-Fi")
                }
            }
            let settings = before.settings
            let previous = (settings.value("IpAddress", in: "wlan") ?? "", settings.value("IpNetmask", in: "wlan") ?? "",
                            settings.value("IpGateway", in: "wlan") ?? "")
            guard let payload = Setup.addressPayload(addressing, previous: previous) else {
                throw ScannerError.setupRefused("the settings file's addresses do not fit the request")
            }
            let reply = try await self.setupCommand("SETUP NET CMD 1003", Setup.addressRequest(payload),
                                                    opcode: Setup.addressOpcode, replyLength: Setup.addressReplyLength)
            guard reply.result == 0 else {
                throw ScannerError.unexpectedReply(String(format: "the address write answered result 0x%x", reply.result))
            }
            let after = try await self.readSetup(listNetworks: false)
            let wanted = addressing == .dhcp
            guard after.usesDHCP == wanted else {
                throw ScannerError.unexpectedReply("DhcpMode did not change to \(wanted ? 1 : 0)")
            }
            return AddressChange(before: before, after: after)
        }
    }

    /// What `rename(to:)` and `restoreFactoryName()` read before and after the change. The settings hold the
    /// password, and a factory name the serial number: never log them.
    public struct Renaming: Sendable, Equatable {
        public let before: NetworkSetupReading
        public let after: NetworkSetupReading
    }

    /// Renames the scanner, as ScanSnap Home's Wi-Fi tool does (USB capture of Home for Windows and an iX500, firmware
    /// 0U00, 2026-12-03): in one setup session the reads, the name write (`0x1002`) carrying the new name and the
    /// password exactly as the settings file holds it, the startup-notice port write (`0x100A`) carrying the file's
    /// port unchanged, the reads again, then `SETUP NET END`, sent even when a step fails. Only `[system] ScannerName`
    /// changes; the scanner's own access point keeps its factory name (`[ap] Essid`).
    ///
    /// Discovery then announces the new name, so a renamed scanner no longer shows its serial number and its factory
    /// password cannot be worked out: pass `WiFiScanner.Configuration.password`. `restoreFactoryName()` renames it back.
    ///
    /// Throws `ScannerError.setupRefused` before writing unless `name` is `NetworkSetup.isValidScannerName` (1 to 64
    /// letters, digits and `-`), and the settings file has the password, `PwdMode` and `PwdDisp` 1 (the only values
    /// seen) and a startup-notice port. Checked on an iX500 (firmware 0U00, 2026-12-05): renamed and back, discovery
    /// announcing each name at once, a Wi-Fi registration with the unchanged password accepted. The same on an
    /// iX100 (firmware 0V00, 2026-12-05), though Home was not captured renaming one.
    public func rename(to name: String) async throws -> Renaming {
        guard FujitsuUSB.NetworkSetup.isValidScannerName(name) else {
            throw ScannerError.setupRefused("a scanner name has 1 to 64 letters, digits and -")
        }
        return try await writeName { _ in name }
    }

    /// Renames the scanner back to its factory name, `[ap] Essid` (`iX500-<serial>`), as `rename(to:)` does, so
    /// discovery shows the serial number again and the factory password can be derived (if it is still the
    /// password). Throws `ScannerError.setupRefused` before writing if the settings file has no factory name.
    /// Checked on an iX500 (0U00) and an iX100 (0V00), 2026-12-05: discovery showed the factory name again and the factory
    /// password registered.
    public func restoreFactoryName() async throws -> Renaming {
        try await writeName { settings in
            guard let name = settings.factoryName, FujitsuUSB.NetworkSetup.isValidScannerName(name) else {
                throw ScannerError.setupRefused("the settings file has no factory name ([ap] Essid)")
            }
            return name
        }
    }

    private func writeName(_ choose: @Sendable (FujitsuUSB.NetworkSetup.Settings) throws -> String) async throws
        -> Renaming {
        typealias Setup = FujitsuUSB.NetworkSetup
        return try await inSetupSession(writing: "renaming it") {
            let before = try await self.readSetup(listNetworks: false)
            let name = try choose(before.settings)
            guard let payload = before.settings.renamePayload(to: name) else {
                throw ScannerError.setupRefused("the settings file's password fields are not the ones a rename was "
                                                + "seen carrying (PwdCode, PwdMode 1, PwdDisp 1)")
            }
            guard let port = before.settings.readyNotificationPort else {
                throw ScannerError.setupRefused("the settings file has no startup-notice port (ReadyNotificationPort)")
            }
            let named = try await self.setupCommand("SETUP NET CMD 1002", Setup.nameRequest(payload),
                                                    opcode: Setup.nameOpcode, replyLength: Setup.nameReplyLength)
            guard named.result == 0 else {
                throw ScannerError.unexpectedReply(String(format: "the name write answered result 0x%x", named.result))
            }
            let ported = try await self.setupCommand("SETUP NET CMD 100a", Setup.portRequest(Setup.portPayload(port: port)),
                                                     opcode: Setup.portOpcode, replyLength: Setup.portReplyLength)
            guard ported.result == 0 else {
                throw ScannerError.unexpectedReply(String(format: "the port write answered result 0x%x", ported.result))
            }
            let after = try await self.readSetup(listNetworks: false)
            guard after.settings.scannerName == name else {
                throw ScannerError.unexpectedReply("ScannerName did not change to the name written")
            }
            guard after.settings.value("PwdCode", in: "conn") == before.settings.value("PwdCode", in: "conn") else {
                throw ScannerError.unexpectedReply("the scanner's password changed with its name")
            }
            return Renaming(before: before, after: after)
        }
    }

    // MARK: ScanSnap Cloud mode (iX100)

    /// Turns the iX100's ScanSnap Cloud mode off, as ScanSnap Home's Wi-Fi tool clears the cloud sign-in when it
    /// initializes a scanner (USB capture, iX500, 2026-11-30): in a setup session, `maintenanceRequest(on: true)`, then
    /// `eraseCloudTokenRequest` (the one program this package runs on a scanner), then `maintenanceRequest(on: false)`,
    /// sent even when the run fails. From the next power-on the scanner no longer waits for ScanSnap Cloud: the Scan
    /// button lights blue rather than purple, the hardware status no longer sets `FujitsuUSB.isWaitingToScan`, and a
    /// USB scan no longer has to end the wait. A setting the scanner keeps; the settings file and the Wi-Fi network are
    /// unchanged. Only PFU's apps set ScanSnap Cloud up again.
    ///
    /// Why: just after power-on in Cloud mode, a USB scan can fail where the same scan works minutes later (the wait's
    /// MODE SELECT answered 3/80/33, or the first image read overran and the scanner stopped answering until restarted
    /// with its cable unplugged; 2026-11-29 to 12-12). iX100 only: anything else throws
    /// `ScannerError.unsupportedModel` before the session. Throws `ScannerError.unexpectedReply` if the program's exit
    /// status is not 0. Not during a scan. Checked on an iX100 (firmware 0V00, 2026-12-12).
    public func turnOffCloudMode() async throws {
        typealias Setup = FujitsuUSB.NetworkSetup
        try await inSetupSession(writing: "turning ScanSnap Cloud off", only: .iX100) {
            try await self.setupCommand("SETUP NET CMD f001", Setup.maintenanceRequest(on: true),
                                        opcode: Setup.maintenanceOpcode, replyLength: Setup.maintenanceReplyLength)
            let ran: FujitsuUSB.NetworkSetup.Reply
            do {
                ran = try await self.setupCommand("SETUP NET CMD f003", Setup.eraseCloudTokenRequest,
                                                  opcode: Setup.runOpcode, replyLength: Setup.runReplyLength)
            } catch {
                _ = try? await self.setupCommand("SETUP NET CMD f001", Setup.maintenanceRequest(on: false),
                                             opcode: Setup.maintenanceOpcode, replyLength: Setup.maintenanceReplyLength)
                throw error
            }
            try await self.setupCommand("SETUP NET CMD f001", Setup.maintenanceRequest(on: false),
                                        opcode: Setup.maintenanceOpcode, replyLength: Setup.maintenanceReplyLength)
            let status = ran.exitStatus
            guard ran.result == 0, status == 0 else {
                throw ScannerError.unexpectedReply("erase_token answered result \(ran.result), exit status "
                                                   + (status.map { String($0) } ?? "missing"))
            }
        }
    }

    /// The host table before and after a change to it.
    public struct HostTableChange: Sendable, Equatable {
        public let before: FujitsuUSB.NetworkSetup.HostTable
        public let after: FujitsuUSB.NetworkSetup.HostTable
    }

    /// Reads the iX500's host table (the computers paired for Wi-Fi) in a setup session, changing nothing. Checked on
    /// an iX500 only.
    public func readHostTable() async throws -> FujitsuUSB.NetworkSetup.HostTable {
        try await inSetupSession { try await self.hostTable() }
    }

    /// Writes `hostID` to the iX500's host table without clearing it first (`REG HOSTID DATA ` alone; ScanSnap Home
    /// always sends `CLR HOSTID ADATA` before it), reading the table before and after, in one setup session.
    /// The iX500 (firmware 0U00) refuses it, answering `ff 00` and leaving the table as it was (2026-11-30), so this
    /// throws `ScannerError.unexpectedReply` there; it is kept to check other firmware and models. See
    /// docs/PROTOCOL-iX500-WiFi.md.
    public func addHost(_ hostID: [UInt8]) async throws -> HostTableChange {
        precondition(hostID.count == 8, "A host ID is 8 bytes")
        return try await inSetupSession(writing: "writing the host table") {
            let before = try await self.hostTable()
            try await self.hostCommand("REG HOSTID DATA", FujitsuUSB.NetworkSetup.registerHostID(hostID))
            return HostTableChange(before: before, after: try await self.hostTable())
        }
    }

    /// Replaces the iX500's host table with `hostIDs`, as ScanSnap Home pairs (`CLR HOSTID ADATA`, then `REG HOSTID
    /// DATA ` for each), reading the table before and after, in one setup session. Every computer not in `hostIDs`
    /// is unpaired. The iX500 (firmware 0U00) holds one: a second `REG` is answered `ff 00` (2026-11-30), so with more
    /// than one host ID this throws `ScannerError.unexpectedReply` after writing the first.
    public func replaceHosts(with hostIDs: [[UInt8]]) async throws -> HostTableChange {
        precondition(hostIDs.allSatisfy { $0.count == 8 }, "A host ID is 8 bytes")
        return try await inSetupSession(writing: "writing the host table") {
            let before = try await self.hostTable()
            try await self.hostCommand("CLR HOSTID ADATA", FujitsuUSB.NetworkSetup.clearHostIDs)
            for hostID in hostIDs {
                try await self.hostCommand("REG HOSTID DATA", FujitsuUSB.NetworkSetup.registerHostID(hostID))
            }
            return HostTableChange(before: before, after: try await self.hostTable())
        }
    }

    /// Pairs one device with the iX500 for Wi-Fi, as ScanSnap Home pairs a computer: the host table becomes just
    /// `hostID`, so **every other paired computer is unpaired** (the iX500 holds one; firmware 0U00, 2026-11-30). The
    /// device then registers over Wi-Fi with `WiFiScanner.Configuration.pairedHostID` set to the same ID. For a
    /// device with no real MAC to hand (iOS hides it), use `VENS.hostID(mac:)` of its stable client MAC.
    ///
    /// Pairing is not needed to scan or to get the Scan button: a mobile registration gets both. It is what a
    /// paired-host registration needs, which is how ScanSnap Home registers.
    public func pair(hostID: [UInt8]) async throws -> HostTableChange {
        precondition(hostID.count == 8, "A host ID is 8 bytes")
        return try await replaceHosts(with: [hostID])
    }

    /// Empties the iX500's host table (`CLR HOSTID ADATA` alone), unpairing every computer, as ScanSnap Home's Wi-Fi
    /// reset does. Mobile registrations do not need the table and keep working.
    public func unpairAll() async throws -> HostTableChange {
        try await replaceHosts(with: [])
    }

    /// `GET HOSTID LEN`, then `GET HOSTID DATA` of that length, inside a session.
    private func hostTable() async throws -> FujitsuUSB.NetworkSetup.HostTable {
        typealias Setup = FujitsuUSB.NetworkSetup
        guard let length = Setup.hostTableLength(
            try await diagnostic("GET HOSTID LEN", Setup.getHostIDLength, replyLength: 4)) else {
            throw ScannerError.unexpectedReply("GET HOSTID LEN")
        }
        return Setup.HostTable(data: try await diagnostic("GET HOSTID DATA", Setup.getHostIDData, replyLength: length))
    }

    /// A host-table write, answered `00 00` (or `80 00`, also done; `FujitsuUSB.NetworkSetup.hostCommandSucceeded`).
    private func hostCommand(_ name: String, _ data: [UInt8]) async throws {
        let answer = try await diagnostic(name, data, replyLength: FujitsuUSB.NetworkSetup.hostCommandReplyLength)
        guard FujitsuUSB.NetworkSetup.hostCommandSucceeded(answer) else {
            throw ScannerError.unexpectedReply(name + " answered " + answer.map { String(format: "%02x", $0) }.joined(separator: " "))
        }
    }

    /// `SETUP NET START`, then `body`, then `SETUP NET END`, which is sent even when `body` throws.
    /// Held as a scan holds the scanner, so nothing else is sent during the session. A session that writes names
    /// it in `writing`, and is refused on an iX1500 or a model not yet checked on hardware before it starts: the
    /// iX1500's reads were checked (2026-12-06), no write was.
    private func inSetupSession<T: Sendable>(writing: String? = nil, only model: ScanSnapModel? = nil,
                                             _ body: () async throws -> T) async throws -> T {
        try await exclusively {
            try await self.wake()
            if let writing { try await self.refuseSetupWrite(writing) }
            if let model, try await self.usbModel() != model {
                throw ScannerError.unsupportedModel("not an \(model.name)")
            }
            let started = try await self.diagnostic("SETUP NET START", FujitsuUSB.NetworkSetup.start, replyLength: 1)
            guard started == [0] else { throw ScannerError.unexpectedReply("SETUP NET START") }
            do {
                let result = try await body()
                try await self.endNetworkSetup()
                return result
            } catch {
                try? await self.endNetworkSetup()
                throw error
            }
        }
    }

    /// The reads, inside a session: the setup version, the settings file, the network state, the networks seen
    /// (with `listNetworks`) and the host table.
    private func readSetup(listNetworks: Bool) async throws -> NetworkSetupReading {
        typealias Setup = FujitsuUSB.NetworkSetup
        let version = try await setupRead(.version, dataLength: 16).text
        guard let length = try await setupRead(.settingsLength, dataLength: 0).settingsLength,
              length <= Setup.Opcode.settings.replyLength - Setup.headerLength else {
            throw ScannerError.unexpectedReply("settings length")
        }
        let settings = Setup.Settings(data: try await setupRead(.settings, dataLength: length).data)
        let state = try await setupRead(.networkState, dataLength: 560).data
        let networks = listNetworks ? try await scanNetworks() : nil
        let table = try await hostTable().data
        return NetworkSetupReading(version: version, settings: settings, networkState: state, networks: networks,
                                   hostTable: table)
    }

    /// How many network scans `joinNetwork` makes before saying the network is not there.
    static let joinScans = 3

    /// The networks the scanner sees (`0x06`: it looks for a few seconds), inside a session.
    private func scanNetworks() async throws -> [FujitsuUSB.NetworkSetup.Network] {
        typealias Setup = FujitsuUSB.NetworkSetup
        guard let list = Setup.Network.list(from: try await setupRead(.networks, dataLength: 1928).data) else {
            throw ScannerError.unexpectedReply("networks")
        }
        return list
    }

    private func endNetworkSetup() async throws {
        let ended = try await diagnostic("SETUP NET END", FujitsuUSB.NetworkSetup.end, replyLength: 1)
        guard ended == [0] else { throw ScannerError.unexpectedReply("SETUP NET END") }
    }

    /// SEND DIAGNOSTIC with `data`, then RECEIVE DIAGNOSTIC of `replyLength` bytes.
    private func diagnostic(_ name: String, _ data: [UInt8], replyLength: Int) async throws -> [UInt8] {
        try await command(name, FujitsuUSB.Command.sendDiagnostic(length: data.count), output: data)
        return try await command(name, FujitsuUSB.Command.receiveDiagnostic(length: replyLength),
                                 inputLength: replyLength)
    }

    /// One `SETUP NET CMD` read: the request, then its reply, asked again every half second while the scanner
    /// answers busy (as ScanSnap Home does), for up to 30 s.
    private func setupRead(_ opcode: FujitsuUSB.NetworkSetup.Opcode, dataLength: Int) async throws
        -> FujitsuUSB.NetworkSetup.Reply {
        try await setupCommand("SETUP NET CMD \(String(opcode.rawValue, radix: 16))",
                               FujitsuUSB.NetworkSetup.request(opcode, dataLength: dataLength),
                               opcode: opcode.rawValue, replyLength: opcode.replyLength)
    }

    /// Sends `request` (a whole `SETUP NET CMD`), then asks its reply every half second while the scanner answers
    /// busy (as ScanSnap Home does), for up to 30 s; the done reply must echo `opcode`.
    @discardableResult
    private func setupCommand(_ name: String, _ request: [UInt8], opcode: UInt32, replyLength: Int) async throws
        -> FujitsuUSB.NetworkSetup.Reply {
        try await command(name, FujitsuUSB.Command.sendDiagnostic(length: request.count), output: request)
        for _ in 0..<60 {
            let bytes = try await command(name, FujitsuUSB.Command.receiveDiagnostic(length: replyLength),
                                          inputLength: replyLength)
            guard let reply = FujitsuUSB.NetworkSetup.Reply(bytes) else { throw ScannerError.unexpectedReply(name) }
            if !reply.isBusy {
                guard reply.opcode == opcode else { throw ScannerError.unexpectedReply(name) }
                return reply
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw ScannerError.timedOut(name)
    }

    // MARK: The scan

    private func run(_ continuation: AsyncThrowingStream<Page, Error>.Continuation) async {
        do {
            try await wake()
            let model = try await usbModel()
            duplexJPEG = Self.takesDuplexJPEG(model)
            ricohWindow = model == .iX2400 || model == .iX2500 ? .init(resolution: configuration.resolution) : nil
            s1500Sequence = model?.usbSequence == .s1500
            picksAhead = model?.picksNextSheetEarly == true
            panelModel = model?.supportsUSBPanel == true ? model : nil
            cropsOnScanner = configuration.cropsToPaper && model?.cropsToPaperOverUSB == true
            cropsWidthOnDevice = cropsOnScanner && model == .iX1500
            try await endCloudWaiting(on: model)
            try await scanSheets(firstSheetTimeout: configuration.firstSheetTimeout,
                                 nextSheetTimeout: configuration.nextSheetTimeout, longPage: false) {
                continuation.yield($0)
            }
            await finish(cleanly: true)
            continuation.finish()
        } catch {
            await finish(cleanly: false)
            continuation.finish(throwing: error)
        }
        await resumeCloudWaiting()
        becomeIdle()
    }

    /// Scans sheets until none comes, `maximumSheets` is reached or a stop is asked for; the caller ends the job.
    /// `longPage` is for the iX500 only.
    private func scanSheets(firstSheetTimeout: Duration, nextSheetTimeout: Duration, longPage: Bool,
                            _ yield: (Page) -> Void) async throws {
        if s1500Sequence {
            try await scanS1500Sheets(firstSheetTimeout: firstSheetTimeout, nextSheetTimeout: nextSheetTimeout, yield)
            return
        }
        if duplexJPEG {
            try await scanDuplexSheets(firstSheetTimeout: firstSheetTimeout, nextSheetTimeout: nextSheetTimeout,
                                       longPage: longPage, yield)
            return
        }
        var index = 0
        while !stopRequested, index < configuration.maximumSheets ?? .max {
            let timeout = index == 0 ? firstSheetTimeout : nextSheetTimeout
            guard try await waitForSheet(timeout: timeout) else {
                if index == 0 && !stopRequested { throw ScannerError.noSheet }
                break
            }
            if let page = try await scanSheet(index: index) {
                yield(page)
                index += 1
            }
        }
    }

    // MARK: Standby

    /// What happens while standing by over USB, in order.
    public enum StandbyEvent: Sendable {
        /// Awake, out of any ScanSnap Cloud wait, and reading the hardware status for the Scan button.
        case standingBy
        /// The first 8 bytes of the hardware status whenever they change (byte 4 is the Scan button).
        case hardwareStatus([UInt8])
        /// The Scan button was pressed, or held about 3 s for a long page (`VENS.ScanButton.held`).
        case button(VENS.ScanButton)
        /// The Scan button started a scan; `longPage` when it was held on an iX500, which then scans up to 863 mm.
        case scanStarted(longPage: Bool)
        case page(Page)
        /// A hardware status read failed (a timeout, or the first transfer after the scanner woke); queued data
        /// was dropped and the scanner answered again. Standing by goes on; three in a row end it with the error.
        case recovered(any Error)
        /// The scan the button started is over and its job ended; the error, if it failed (`ScannerError.noSheet`
        /// when nothing was put in). Standing by goes on.
        case scanEnded((any Error)?)
        /// A touch-panel scanner: the user chosen on the panel is this host's (`Configuration.panelUser`), or no
        /// longer is. Scan reaches this host only while it is.
        case panelUserChosen(Bool)
        /// A touch-panel scanner: this user's tiles were written to the scanner, which lacked them.
        case profilesWritten
        /// A touch-panel scanner: Scan was tapped (or held) on a tile, the one the panel names (nil if it named none).
        /// A scan follows only for this user's tiles.
        case tile(SSNR.Profile?)
    }

    /// Waits for the scanner's Scan button over USB, as ScanSnap Home does: there are no notices
    /// on USB, so it reads the hardware status every `buttonPollInterval` (Home reads it over and over too) and
    /// watches byte 4. On the iX500 (firmware 0U00, 2026-12-05) a press is `01` for about 0.1 s as the button is
    /// let go; a hold is `20` once the button flashes (still down), `21` for about 0.1 s as it is let go, then `00`.
    /// A hold is taken once the button is let go, as the Wi-Fi notice comes. With `scanOnButton`, a press scans the sheets in
    /// the feeder with this configuration, and a hold scans an iX500 as a long page (up to 863 mm; the iX100 scans as
    /// for a press). Runs until the stream is dropped or its task cancelled; a scan the button started then still
    /// ends its job. A scanner waiting for ScanSnap Cloud is taken out of the wait first, so its button comes here,
    /// and put back afterwards when `resumesCloudWaiting`. Not while a scan runs (`ScannerError.alreadyScanning`).
    ///
    /// On a scanner with a touch panel (the iX1500) it needs `Configuration.panelUser`, whose user must already be on
    /// the panel (`addPanelUser()`, or `IX1500Scanner.addUser()` over Wi-Fi with the same identity): it takes the
    /// panel as ScanSnap Home does over USB, writes the user's tiles whenever the user is chosen and the scanner lacks
    /// them, watches hardware status byte 4 for a tap (`01`) or hold (`21`) on a tile, asks which tile it was, and
    /// scans for this user's tiles (a hold as a long page). It lets go of the panel when it stops. Built from captures of
    /// ScanSnap Home for Windows (2026-12-07); checked on an iX1500 from a Mac (firmware AB00, 2026-12-08): the tiles
    /// written once its user was chosen, two taps and a hold each scanned at 150 dpi, and it let go on stopping.
    ///
    /// ScanSnap Home's helper holds the USB interface while it runs, and must be quit first.
    /// With `oneBatch`, stop polling after the first scan attempt. Requires `scanOnButton`.
    public func standby(scanOnButton: Bool = true, oneBatch: Bool = false) -> AsyncThrowingStream<StandbyEvent, Error> {
        beginStandby(scanOnButton: scanOnButton, oneBatch: oneBatch, existingTile: nil)
    }

    /// iX1500 USB only. Wait for one short tap on a local computer tile explicitly chosen from
    /// `readPanel().profiles.profiles`. Leave `Configuration.panelUser` nil. Uses app settings and
    /// sends the images here, without running the tile's desktop workflow or saving a panel user.
    /// The normal computer screen stays visible. A different tile, hold or selection change ends the wait.
    public func standbyOnExistingTile(_ tile: SSNR.Profile) -> AsyncThrowingStream<StandbyEvent, Error> {
        beginStandby(scanOnButton: true, oneBatch: true, existingTile: tile)
    }

    private func beginStandby(scanOnButton: Bool, oneBatch: Bool, existingTile: SSNR.Profile?)
        -> AsyncThrowingStream<StandbyEvent, Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: StandbyEvent.self)
        guard !scanning else {
            continuation.finish(throwing: ScannerError.alreadyScanning)
            return stream
        }
        guard scanOnButton || !oneBatch else {
            continuation.finish(throwing: ScannerError.commandFailed("oneBatch needs scanOnButton", nil))
            return stream
        }
        scanning = true
        stopRequested = false
        let task = Task {
            await self.runStandby(scanOnButton: scanOnButton, oneBatch: oneBatch, existingTile: existingTile, continuation)
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private func runStandby(scanOnButton: Bool, oneBatch: Bool, existingTile: SSNR.Profile?,
                            _ continuation: AsyncThrowingStream<StandbyEvent, Error>.Continuation) async {
        do {
            try await wake()
            if let existingTile {
                try await runExistingTileStandby(existingTile, continuation)
                becomeIdle()
                continuation.finish()
                return
            }
            guard let model = try await usbModel() else {
                throw ScannerError.unsupportedModel("Unknown USB scanner for standby")
            }
            if model.touchPanel {
                guard model.supportsUSBPanel else {
                    throw ScannerError.unsupportedModel("\(model.name): USB panel control is unavailable. Use scan()")
                }
                guard let user = configuration.panelUser else {
                    throw ScannerError.unsupportedModel("\(model.name): standby() needs a panel user "
                                                        + "(Configuration.panelUser); or use scan()")
                }
                try await runPanelStandby(user, model: model, scanOnButton: scanOnButton, oneBatch: oneBatch, continuation)
                becomeIdle()
                continuation.finish()
                return
            }
            duplexJPEG = Self.takesDuplexJPEG(model)
            ricohWindow = model == .iX2400 || model == .iX2500 ? .init(resolution: configuration.resolution) : nil
            s1500Sequence = model.usbSequence == .s1500
            picksAhead = model.picksNextSheetEarly == true
            panelModel = nil
            cropsOnScanner = configuration.cropsToPaper && model.cropsToPaperOverUSB == true
            cropsWidthOnDevice = cropsOnScanner && model == .iX1500
            try await endCloudWaiting(on: model)
            continuation.yield(.standingBy)
            lastStatus = []
            // After a press, wait for the button to read released before taking another, so a bit the scanner
            // keeps set is not one press after another.
            var armed = true
            var failures = 0
            while true {
                try Task.checkCancellation()
                let button: VENS.ScanButton
                do {
                    button = try await pollButton(continuation)
                    failures = 0
                } catch where !(error is CancellationError) && !Task.isCancelled {
                    // A status read can time out (iX500, 2026-12-05: 0xE00002D6 after a button scan): drop what
                    // the read left queued, wake the scanner and go on; three failures in a row end standing by.
                    failures += 1
                    guard failures < 3 else { throw error }
                    continuation.yield(.recovered(error))
                    _ = await channel.flush()
                    try await wake()
                    lastStatus = []
                    continue
                }
                if !armed {
                    armed = button == .notPressed
                } else if button != .notPressed {
                    // A press shows only once let go; a hold shows while still down: wait for the release.
                    armed = button == .held ? try await waitForRelease(continuation) : false
                    continuation.yield(.button(button))
                    if scanOnButton {
                        try await buttonScan(longPage: button == .held && duplexJPEG, continuation)
                        if oneBatch { break }
                    }
                }
                try await Task.sleep(for: configuration.buttonPollInterval)
            }
        } catch {
            if error is CancellationError || Task.isCancelled {
                continuation.finish()
            } else {
                continuation.finish(throwing: error)
            }
        }
        await resumeCloudWaiting()
        becomeIdle()
        continuation.finish()
    }

    /// One hardware status read: reports it when it changed, and gives the Scan button's state.
    private func pollButton(_ continuation: AsyncThrowingStream<StandbyEvent, Error>.Continuation) async throws
        -> VENS.ScanButton {
        let status = try await hardwareStatus()
        let head = Array(status.prefix(8))
        if head != lastStatus {
            lastStatus = head
            continuation.yield(.hardwareStatus(head))
        }
        return VENS.scanButton(status) ?? .notPressed
    }

    /// After the hold bit shows: reads until the button reads released (true), or `buttonReleaseWait` passes
    /// (false: it still has to read released before another press counts).
    private func waitForRelease(_ continuation: AsyncThrowingStream<StandbyEvent, Error>.Continuation) async throws
        -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + configuration.buttonReleaseWait
        while clock.now < deadline {
            try await Task.sleep(for: configuration.buttonPollInterval)
            if try await pollButton(continuation) == .notPressed { return true }
        }
        return false
    }

    /// One scan the Scan button started. Its failure is reported and standing by goes on; the job is ended either
    /// way. Cancelled, it ends the job and stops standing by.
    private func buttonScan(longPage: Bool,
                            _ continuation: AsyncThrowingStream<StandbyEvent, Error>.Continuation) async throws {
        stopRequested = false
        blankPagesSkipped = 0
        continuation.yield(.scanStarted(longPage: longPage))
        var failure: (any Error)?
        do {
            // Only what is in the feeder now: a sheet put in for the next press must not be fed by this one
            // (iX500, 2026-12-05: one put in during the 10 s next-sheet wait was pulled in).
            try await scanSheets(firstSheetTimeout: configuration.buttonSheetTimeout, nextSheetTimeout: .zero,
                                 longPage: longPage) {
                continuation.yield(.page($0))
            }
            await finish(cleanly: true)
        } catch {
            failure = error
            await finish(cleanly: false)
        }
        if Task.isCancelled { throw failure ?? CancellationError() }
        continuation.yield(.scanEnded(failure))
    }

    // MARK: The touch panel (iX1500)

    /// What `readPanel()` reports.
    public struct PanelReading: Sendable, Equatable {
        /// The 48-byte hardware status: byte 16 is the panel's state, bytes 32-39 the chosen user's host ID.
        public let hardwareStatus: [UInt8]
        /// The panel's users, the chosen one, and the chosen user's tiles.
        public let profiles: SSNR.ProfileList

        public var panel: SSNR.PanelState { SSNR.PanelState(status: hardwareStatus) }
        /// The chosen user's host ID, or nil if none is chosen (all zeros) or the status was short.
        public var chosenHostID: [UInt8]? {
            SSNR.chosenHostID(status: hardwareStatus).flatMap { $0.contains { $0 != 0 } ? $0 : nil }
        }
    }

    /// Reads a touch-panel scanner's users and the chosen user's tiles over USB (the panel's
    /// `readProfiles` call, as ScanSnap Home for Windows sends it), with the hardware status. Writes nothing and does
    /// not take the panel. Needs no other call first (checked on an iX1500, firmware AB00, 2026-12-08).
    public func readPanel() async throws -> PanelReading {
        try await exclusively {
            try await self.wake()
            try await self.requireTouchPanel("reading the panel")
            let status = try await self.panelStatus()
            let (list, _) = try await self.readPanelList()
            return PanelReading(hardwareStatus: status, profiles: list)
        }
    }

    /// Adds `Configuration.panelUser`'s user to the touch panel over USB, its tiles left out (the
    /// scanner keeps only the chosen user's; `standby` writes them once the user is chosen): the panel taken as
    /// ScanSnap Home takes it, the scanner's list written back with this user added and the chosen user unchanged,
    /// then the panel let go. Over USB Home's profile write needed no pairing step (2026-12-07). Quit ScanSnap Home
    /// first, and leave the panel's settings screen closed. Checked on an iX1500 from a Mac (firmware AB00, 2026-12-08):
    /// the new user listed, the chosen user and its tiles unchanged.
    public func addPanelUser() async throws -> IX1500Scanner.AddUserResult {
        let user = try requirePanelUser()
        return try await exclusively {
            try await self.wake()
            try await self.requireTouchPanel("adding a panel user")
            let hostID = SSNR.hostIDText(mac: user.identity.mac)
            try await self.takePanel(user, reconnecting: false)
            do {
                let (list, json) = try await self.readPanelList()
                guard list.users?.users.contains(where: { $0.hostID == hostID }) != true else {
                    await self.letGoOfPanel(user)
                    return .alreadyAdded
                }
                guard let selection = list.users?.select else {
                    throw ScannerError.unexpectedReply("Add user: the profile list names no chosen user")
                }
                try await self.writePanelProfiles(user, current: json, selection: selection, writingOurs: false)
                let (after, _) = try await self.readPanelList()
                guard after.users?.users.contains(where: { $0.hostID == hostID }) == true else {
                    throw ScannerError.commandFailed("Add user: the scanner took the write but does not list the user", nil)
                }
            } catch {
                await letGoOfPanel(user)
                throw error
            }
            await letGoOfPanel(user)
            return .added
        }
    }

    /// Writes `Configuration.panelUser`'s name and colour to its user on the touch panel over USB,
    /// and its tiles if the user is the chosen one (the scanner holds no other user's tiles; `standby` writes them when
    /// the user is chosen), as `IX1500Scanner.updateUser()` does over Wi-Fi. Nothing is written when the scanner
    /// already holds them. Throws if the scanner does not list the user (`addPanelUser()` first). Quit ScanSnap Home
    /// first, and leave the panel's settings screen closed. Checked on an iX1500 from a Mac (firmware AB00, 2026-12-08):
    /// a user not chosen renamed and recoloured, and nothing written the second time.
    public func updatePanelUser() async throws -> IX1500Scanner.UpdateUserResult {
        let user = try requirePanelUser()
        try checkPanelColors(user)
        return try await exclusively {
            try await self.wake()
            try await self.requireTouchPanel("updating a panel user")
            let hostID = SSNR.hostIDText(mac: user.identity.mac)
            try await self.takePanel(user, reconnecting: false)
            do {
                let (list, json) = try await self.readPanelList()
                guard list.users?.users.contains(where: { $0.hostID == hostID }) == true else {
                    throw ScannerError.commandFailed("Update user: the scanner does not list this user; add it first", nil)
                }
                guard let selection = list.users?.select else {
                    throw ScannerError.unexpectedReply("Update user: the profile list names no chosen user")
                }
                let chosen = selection.id == hostID
                guard SSNR.differs(list, hostID: hostID, userID: user.identity.userID, userName: user.identity.name,
                                   colorID: user.identity.colorID, profiles: chosen ? user.profiles : nil) else {
                    await self.letGoOfPanel(user)
                    return .unchanged
                }
                try await self.writePanelProfiles(user, current: json, selection: selection, updatingUser: true,
                                                  writingOurs: chosen)
            } catch {
                await letGoOfPanel(user)
                throw error
            }
            await letGoOfPanel(user)
            return .updated
        }
    }

    /// Takes `Configuration.panelUser`'s user, and its tiles, off the touch panel over USB: the
    /// panel taken as ScanSnap Home takes it, the scanner's list written back without them, then the panel let go
    /// (as `IX1500Scanner.removeUser()` does over Wi-Fi). Refused while the user is the chosen one; choose another user
    /// on the panel first. Quit ScanSnap Home first, and leave the panel's settings screen closed. Checked on an iX1500
    /// from a Mac (firmware AB00, 2026-12-08): the user no longer listed, the chosen user and its tiles unchanged.
    public func removePanelUser() async throws -> IX1500Scanner.RemoveUserResult {
        let user = try requirePanelUser()
        return try await exclusively {
            try await self.wake()
            try await self.requireTouchPanel("removing a panel user")
            let hostID = SSNR.hostIDText(mac: user.identity.mac)
            try await self.takePanel(user, reconnecting: false)
            do {
                let (list, json) = try await self.readPanelList()
                guard list.users?.users.contains(where: { $0.hostID == hostID }) == true else {
                    await self.letGoOfPanel(user)
                    return .notOnPanel
                }
                guard list.users?.select?.id != hostID else {
                    throw ScannerError.commandFailed(
                        "Remove user: the user is chosen on the panel; choose another first", nil)
                }
                guard let without = SSNR.profileList(json, removingHostID: hostID, userID: user.identity.userID) else {
                    throw ScannerError.unexpectedReply("Remove user: not the expected JSON")
                }
                try await self.writePanelList(without)
                let (after, _) = try await self.readPanelList()
                guard after.users?.users.contains(where: { $0.hostID == hostID }) != true else {
                    throw ScannerError.commandFailed("Remove user: the scanner took the write but still lists the user", nil)
                }
            } catch {
                await letGoOfPanel(user)
                throw error
            }
            await letGoOfPanel(user)
            return .removed
        }
    }

    private func configurePanelScan(_ model: ScanSnapModel) {
        duplexJPEG = Self.takesDuplexJPEG(model)
        picksAhead = model.picksNextSheetEarly
        panelModel = model
        cropsOnScanner = configuration.cropsToPaper && model.cropsToPaperOverUSB
        cropsWidthOnDevice = cropsOnScanner && model == .iX1500
    }

    /// The AB00 USB ready handshake enables the existing computer tile. Never announce a host,
    /// reconnect as another user or write profiles on this path, even if the user changes.
    private func runExistingTileStandby(_ tile: SSNR.Profile,
                                        _ events: AsyncThrowingStream<StandbyEvent, Error>.Continuation) async throws {
        guard configuration.panelUser == nil,
              configuration.model == nil || configuration.model == .iX1500,
              channel.connectedModel == nil || channel.connectedModel == .iX1500 else {
            throw ScannerError.unsupportedModel("Existing tile requires iX1500 USB with panelUser unset")
        }
        let inquiry = try await command("INQUIRY", FujitsuUSB.Command.inquiry, inputLength: 0x60)
        guard let product = VENS.Inquiry(data: inquiry)?.product,
              ScanSnapModel.matching(inquiryProduct: product) == .iX1500 else {
            throw ScannerError.unsupportedModel("Existing tile requires iX1500 USB")
        }
        let initial = try await panelStatus()
        guard initial.count == 48, SSNR.PanelState(status: initial) == .idle,
              let host = SSNR.chosenHostID(status: initial), host.contains(where: { $0 != 0 }) else {
            throw ScannerError.unexpectedReply("USB panel busy or no computer selected")
        }
        let list = try await readPanelList().0
        let hostID = host.map { String(format: "%02x", $0) }.joined()
        guard list.users?.select?.id == hostID, list.users?.select?.kind == 1,
              list.users?.users.contains(where: { $0.hostID == hostID }) == true,
              !tile.id.isEmpty, !tile.userID.isEmpty, list.profiles.contains(tile) else {
            throw ScannerError.unexpectedReply("The selected computer does not list this tile")
        }
        _ = try await checkedTileStatus(host)
        try Task.checkCancellation()
        guard !stopRequested else { return }
        // Finish the connect exchange even if the consumer cancels, so a successful reservation
        // always gets its matching release. A refusal grants no permission to change panel mode.
        let connection = try await Task { try await self.panelCall(.usbConnect) }.value
        guard connection.status == 0 else {
            throw ScannerError.unexpectedReply("USB panel connection refused")
        }
        var started = false
        var failure: (any Error)?
        do {
            try Task.checkCancellation()
            if stopRequested { throw CancellationError() }
            try await panelMode(.ready)
            guard try await readPanelList().0 == list else {
                throw ScannerError.unexpectedReply("USB panel changed while connecting")
            }
            if try await waitForTile(tile, host: host, events) {
                configurePanelScan(.iX1500)
                started = true
                try await panelMode(.scanning)
                try Task.checkCancellation()
                if !stopRequested { try await buttonScan(longPage: false, events) }
            }
        } catch {
            failure = error
        }
        // Cleanup must survive consumer cancellation. No host announcement means no 0410.
        let endJob = started
        let cleanupError = await Task { () -> (any Error)? in
            var errorOnEnd: (any Error)?
            if endJob {
                do { try await self.panelMode(.jobEnded) } catch { errorOnEnd = error }
            }
            do { try await self.panelMode(.leaving) } catch { return error }
            return errorOnEnd
        }.value
        if let error = failure ?? cleanupError { throw error }
    }

    private func checkedTileStatus(_ host: [UInt8]) async throws -> [UInt8] {
        let status = try await panelStatus()
        guard status.count == 48, SSNR.PanelState(status: status) == .idle, SSNR.chosenHostID(status: status) == host else {
            throw ScannerError.unexpectedReply("USB panel busy or selection changed")
        }
        return status
    }

    private func waitForTile(_ tile: SSNR.Profile, host: [UInt8],
                             _ events: AsyncThrowingStream<StandbyEvent, Error>.Continuation) async throws -> Bool {
        var armed = false
        while !stopRequested {
            try Task.checkCancellation()
            let status = try await checkedTileStatus(host)
            if !armed, status[4] == 0 {
                armed = true
                events.yield(.standingBy)
            } else if armed, status[4] == 1 || status[4] == 0x21 {
                guard status[4] == 1 else { throw ScannerError.unexpectedReply("Existing tile needs a short tap") }
                events.yield(.button(.pressed))
                guard VENS.hopperHasPaper(status) == true else { throw ScannerError.noSheet }
                let reply = try await panelCall(.panelProfile)
                guard reply.status == 0, let json = reply.json,
                      let tiles = try? JSONDecoder().decode(SSNR.ProfileList.self, from: Data(json)).profiles,
                      tiles.count == 1, let tapped = tiles.first, tapped.id == tile.id, tapped.userID == tile.userID else {
                    throw ScannerError.unexpectedReply("USB tap did not match the selected tile")
                }
                events.yield(.tile(tapped))
                guard VENS.hopperHasPaper(try await checkedTileStatus(host)) == true else { throw ScannerError.noSheet }
                try Task.checkCancellation()
                return !stopRequested
            }
            try await Task.sleep(for: configuration.buttonPollInterval)
        }
        return false
    }

    /// Stands by as `user` on a touch-panel scanner until cancelled or a command fails; lets go of the panel either
    /// way. Only ends by throwing.
    private func runPanelStandby(_ user: PanelUser, model: ScanSnapModel, scanOnButton: Bool, oneBatch: Bool,
                                 _ continuation: AsyncThrowingStream<StandbyEvent, Error>.Continuation) async throws {
        try checkPanelColors(user)
        let status = try await panelStatus()
        guard status.count == 0x30, SSNR.PanelState(status: status) == .idle else {
            throw ScannerError.unexpectedReply("USB panel busy or unavailable")
        }
        try Task.checkCancellation()
        configurePanelScan(model)
        let hostID = SSNR.hostID(mac: user.identity.mac)
        do {
            try await connectPanel(user, reconnecting: false, continuation)
            continuation.yield(.standingBy)
            lastStatus = []
            var chosen: Bool?
            // Byte 4 as last read: a tap or hold is a change to `01` or `21`, never a value left from before.
            var lastButton: UInt8?
            var failures = 0
            while true {
                try Task.checkCancellation()
                let status: [UInt8]
                do {
                    status = try await panelStatus()
                    failures = 0
                } catch where !(error is CancellationError) && !Task.isCancelled {
                    failures += 1
                    guard failures < 3 else { throw error }
                    continuation.yield(.recovered(error))
                    _ = await channel.flush()
                    try await wake()
                    lastStatus = []
                    continue
                }
                let head = Array(status.prefix(8))
                if head != lastStatus {
                    lastStatus = head
                    continuation.yield(.hardwareStatus(head))
                }
                // The status names the chosen user; choosing this one makes the scanner wait for its host to write
                // the tiles (Home noticed within 2 s and wrote them, 2026-12-07).
                if let chosenID = SSNR.chosenHostID(status: status), chosenID.contains(where: { $0 != 0 }) {
                    let ours = chosenID == hostID
                    if ours != chosen {
                        let first = chosen == nil
                        chosen = ours
                        continuation.yield(.panelUserChosen(ours))
                        if ours && !first {
                            try await connectPanel(user, reconnecting: true, continuation)
                            continue
                        }
                    }
                }
                let button = status.count > 4 ? status[4] : 0
                defer { lastButton = button }
                guard let previous = lastButton, button != previous, button == 0x01 || button == 0x21 else {
                    try await Task.sleep(for: configuration.buttonPollInterval)
                    continue
                }
                let held = button == 0x21
                continuation.yield(.button(held ? .held : .pressed))
                let reply = try await panelCall(.panelProfile)
                let profile = reply.json.flatMap { try? JSONDecoder().decode(SSNR.ProfileList.self, from: Data($0)) }?
                    .profiles.first
                continuation.yield(.tile(profile))
                guard scanOnButton, profile?.userID == user.identity.userID else { continue }
                // Home sent these around each scan; what they do is not known, so a refusal does not stop the scan.
                try? await panelMode(.scanning)
                let appSettings = configuration
                if configuration.followsPanelSettings, let settings = profile?.scanSettings {
                    configuration = configuration.following(settings)
                }
                defer { configuration = appSettings }
                try await buttonScan(longPage: held, continuation)
                try? await panelMode(.jobEnded)
                if oneBatch { break }
            }
        } catch {
            // Cancelled by now, which could cancel the commands too: let go in a task of its own.
            await Task { await self.letGoOfPanel(user) }.value
            throw error
        }
        await Task { await self.letGoOfPanel(user) }.value
    }

    /// Takes the panel as `user` and writes its tiles if it is the chosen user and the scanner lacks them. Throws if
    /// the scanner does not list the user.
    private func connectPanel(_ user: PanelUser, reconnecting: Bool,
                              _ continuation: AsyncThrowingStream<StandbyEvent, Error>.Continuation) async throws {
        let hostID = SSNR.hostIDText(mac: user.identity.mac)
        try await takePanel(user, reconnecting: reconnecting)
        let (list, json) = try await readPanelList()
        guard list.users?.users.contains(where: { $0.hostID == hostID }) == true else {
            throw ScannerError.commandFailed("The scanner does not list this panel user; add it first (addPanelUser)", nil)
        }
        guard let selection = list.users?.select, selection.id == hostID,
              SSNR.differs(list, hostID: hostID, userID: user.identity.userID, userName: user.identity.name,
                           colorID: user.identity.colorID, profiles: user.profiles) else { return }
        try await writePanelProfiles(user, current: json, selection: selection, writingOurs: true)
        continuation.yield(.profilesWritten)
    }

    /// ScanSnap Home's way in over USB: `usbConnect` and page `2C` `06` the first time, `usbReconnect` after the panel
    /// came back to its user, then the announce (`0x0210`). The `06` once answered 3/80/31 for Home, so its failure
    /// is let pass.
    private func takePanel(_ user: PanelUser, reconnecting: Bool) async throws {
        _ = try await panelCall(reconnecting ? .usbReconnect : .usbConnect)
        if !reconnecting { try? await panelMode(.ready) }
        _ = try await panelCall(.announce, announceJSON(user))
    }

    /// ScanSnap Home's way out: the announce's JSON as `leave` (`0x0410`), then page `2C` `07`. Failures are let pass.
    private func letGoOfPanel(_ user: PanelUser) async {
        _ = try? await panelCall(.leave, announceJSON(user))
        try? await panelMode(.leaving)
    }

    /// The scanner's list with `user` merged in, written as Home writes it over USB: page `2C` `07` and `16`, the
    /// list, `17` and `06`. With `writingOurs` the user's tiles replace its old ones; without, only the user is added.
    /// `updatingUser` (default `writingOurs`) also writes the user's name and colour over the ones the scanner holds.
    private func writePanelProfiles(_ user: PanelUser, current: [UInt8], selection: SSNR.ProfileList.Selection,
                                    updatingUser: Bool? = nil, writingOurs: Bool) async throws {
        let ours = SSNR.profileWriteJSON(userName: user.identity.name, userID: user.identity.userID,
                                         hostID: SSNR.hostIDText(mac: user.identity.mac), colorID: user.identity.colorID,
                                         hostAddress: "", selection: selection, profiles: user.profiles)
        guard let merged = SSNR.mergedProfileList(current, adding: ours, userID: user.identity.userID,
                                                  updatingUser: updatingUser ?? writingOurs,
                                                  replacingProfiles: writingOurs) else {
            throw ScannerError.unexpectedReply("Profiles: not the expected JSON")
        }
        try await writePanelList(merged)
    }

    /// A whole profile list written as Home writes it over USB: page `2C` `07` and `16`, the list, `17` and `06`.
    private func writePanelList(_ list: [UInt8]) async throws {
        try await panelMode(.leaving)
        try await panelMode(.writing)
        let reply: SSNR.USBPanel.Reply
        do {
            reply = try await panelCall(.writeProfiles, list)
        } catch {
            try? await panelMode(.written)
            try? await panelMode(.ready)
            throw error
        }
        try await panelMode(.written)
        try? await panelMode(.ready)
        if reply.isRefused { throw ScannerError.commandFailed("Profiles: the scanner refused the write", nil) }
    }

    /// The `readProfiles` call: the list, and its JSON as the scanner sent it (to write back).
    private func readPanelList() async throws -> (SSNR.ProfileList, [UInt8]) {
        let reply = try await panelCall(.readProfiles)
        guard !reply.isRefused, let json = reply.json else {
            throw ScannerError.unexpectedReply("Read profiles: " + (reply.isRefused ? "refused" : "no profile list"))
        }
        do {
            return (try JSONDecoder().decode(SSNR.ProfileList.self, from: Data(json)), json)
        } catch {
            throw ScannerError.unexpectedReply("Read profiles: not a profile list (\(error))")
        }
    }

    /// One panel call over USB (`SSNR.USBPanel`): begin, the request, the reply's length, the reply, end. The end step
    /// is sent even when an earlier one fails.
    private func panelCall(_ call: SSNR.JSONCall, _ json: [UInt8] = []) async throws -> SSNR.USBPanel.Reply {
        typealias Panel = SSNR.USBPanel
        let name = "SETUP PROF INFO " + String(format: "%04x", call.rawValue)
        let body = Panel.requestBody(call, json: json)
        guard body.count <= Panel.maximumBodyLength else {
            throw ScannerError.commandFailed("\(name): \(body.count) bytes is too long for one call", nil)
        }
        let answer: [UInt8]
        let length: Int
        do {
            _ = try await diagnostic(name + " begin", Panel.sendData(.begin, length: body.count),
                                     replyLength: Panel.answerLength)
            _ = try await diagnostic(name, Panel.sendData(.request, length: body.count, body: body),
                                     replyLength: Panel.answerLength)
            let lengthAnswer = try await diagnostic(name + " reply length", Panel.sendData(.replyLength, length: 0),
                                                    replyLength: Panel.answerLength)
            guard let replyLength = Panel.replyLength(lengthAnswer), replyLength >= 16,
                  replyLength + Panel.replyPadding <= 0xFFFF else {
                throw ScannerError.unexpectedReply("\(name): reply length")
            }
            length = replyLength
            answer = try await diagnostic(name + " reply", Panel.sendData(.reply, length: length + 8),
                                          replyLength: length + Panel.replyPadding)
        } catch {
            _ = try? await diagnostic(name + " end", Panel.sendData(.end, length: 0), replyLength: Panel.answerLength)
            throw error
        }
        _ = try await diagnostic(name + " end", Panel.sendData(.end, length: 0), replyLength: Panel.answerLength)
        let reply: Panel.Reply
        do {
            reply = try Panel.Reply(answer: answer, length: length)
        } catch {
            throw ScannerError.protocolError(error)
        }
        guard reply.call == call.rawValue else {
            throw ScannerError.unexpectedReply("\(name): the reply is for " + String(format: "%04x", reply.call))
        }
        return reply
    }

    /// MODE SELECT page `2C` with `mode`.
    private func panelMode(_ mode: FujitsuUSB.PanelMode) async throws {
        let page = FujitsuUSB.panelModePage(mode)
        try await command("MODE SELECT 2C " + String(format: "%02x", mode.rawValue),
                          FujitsuUSB.Command.modeSelect(length: page.count), output: page)
    }

    /// The 48-byte hardware status ScanSnap Home reads from the iX1500, with the chosen user at 32-39.
    private func panelStatus() async throws -> [UInt8] {
        try await command("hardware status", SSNR.hardwareStatus, inputLength: 0x30)
    }

    private func announceJSON(_ user: PanelUser) -> [UInt8] {
        // Home's announce over USB had an empty host address.
        SSNR.announceJSON(hostAddress: "", userID: user.identity.userID, hostPort: user.identity.hostPort)
    }

    private func requirePanelUser() throws -> PanelUser {
        guard let user = configuration.panelUser else {
            throw ScannerError.commandFailed("No panel user: set Configuration.panelUser", nil)
        }
        try checkPanelColors(user)
        return user
    }

    /// As `IX1500Scanner`: refuse colours the scanner would not take before writing anything.
    private func checkPanelColors(_ user: PanelUser) throws {
        let colors = [user.identity.colorID] + user.profiles.compactMap(\.colorID)
        if let bad = colors.first(where: { !SSNR.userColorIDs.contains($0) }) {
            throw ScannerError.commandFailed("Colour \(bad) is not one the scanner takes "
                                             + "(\(SSNR.userColorIDs.lowerBound) to \(SSNR.userColorIDs.upperBound))", nil)
        }
    }

    /// Refuse panel commands unless the scanner uses the iX1500 panel protocol.
    private func requireTouchPanel(_ what: String) async throws {
        guard let model = try await usbModel(), model.supportsUSBPanel else {
            throw ScannerError.unsupportedModel("\(what) needs iX1500-compatible USB panel control")
        }
    }

    /// Runs `body` with the scanner held as a scan holds it, so no scan, read or setup session interleaves with it
    /// (a setup command can wait about 13 s on a busy scanner); `ScannerError.alreadyScanning` if one is running.
    private func exclusively<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        guard !scanning else { throw ScannerError.alreadyScanning }
        scanning = true
        defer { becomeIdle() }
        return try await body()
    }

    private func becomeIdle() {
        scanning = false
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// TEST UNIT READY until it answers: the first transfer after the scanner wakes can fail once.
    private func wake() async throws {
        var lastError: (any Error)?
        for attempt in 1...5 {
            do {
                let result = try await channel.run(FujitsuUSB.Command.testUnitReady, output: [], inputLength: 0,
                                                   timeout: .seconds(2))
                if result.status.isGood { return }
                _ = try? await requestSense()
                lastError = ScannerError.unexpectedStatus("TEST UNIT READY", UInt32(result.status.scsiStatus))
            } catch {
                lastError = error
            }
            if attempt < 5 { try await Task.sleep(for: .milliseconds(500)) }
        }
        throw lastError ?? ScannerError.noAnswer
    }

    /// If the scanner is waiting to scan for ScanSnap Cloud (purple Scan button), ends the wait as ScanSnap Home
    /// does on finding it: `END WAITING SCAN`, then the four MODE SELECT pages that actually end it. Otherwise
    /// every feed would answer 3/80/33.
    private func endCloudWaiting(on model: ScanSnapModel?) async throws {
        // No evidence that byte 16 signals an iX100 Cloud wait on the new Ricoh duplex scanners.
        guard model != .iX2400, model != .iX2500 else { return }
        let status = try await hardwareStatus()
        guard FujitsuUSB.isWaitingToScan(hardwareStatus: status) else { return }
        let data = FujitsuUSB.endWaitingScan
        try await command("END WAITING SCAN", FujitsuUSB.Command.sendDiagnostic(length: data.count), output: data)
        for page in FujitsuUSB.cloudWaitModePages {
            try await command("MODE SELECT", FujitsuUSB.Command.modeSelect(length: page.count), output: page)
        }
        endedCloudWait = true
        report(.endedCloudWaiting)
    }

    /// Puts the scanner back to waiting for ScanSnap Cloud if this scan ended the wait and the configuration asks
    /// for it. After the job has ended; with a short timeout, since the scan's outcome no longer depends on it.
    private func resumeCloudWaiting() async {
        guard endedCloudWait else { return }
        endedCloudWait = false
        guard configuration.resumesCloudWaiting else { return }
        let page = FujitsuUSB.resumeCloudWaitModePage
        let result = try? await channel.run(FujitsuUSB.Command.modeSelect(length: page.count), output: page,
                                            inputLength: 0, timeout: .seconds(3))
        if result?.status.isGood == true { report(.resumedCloudWaiting) }
    }

    /// The scanner's model: from the configuration, else from INQUIRY's product name; nil for a name this package
    /// does not know. Throws `ScannerError.unsupportedModel` for a known model it does not drive over USB, rather than
    /// send it another model's sequence.
    private func usbModel() async throws -> ScanSnapModel? {
        let model: ScanSnapModel?
        if let given = configuration.model {
            model = given
        } else {
            let inquiry = try await command("INQUIRY", FujitsuUSB.Command.inquiry, inputLength: 0x60)
            model = ScanSnapModel.matching(inquiryProduct: VENS.Inquiry(data: inquiry)?.product ?? "")
        }
        guard let model else { return nil }
        guard model.supportsUSB else {
            throw ScannerError.unsupportedModel("\(model) is not supported over USB: its USB commands are not known")
        }
        warnIfUntested(model)
        return model
    }

    /// Reports `Progress.untestedModel` and logs a warning, once, for a model not yet checked on hardware.
    private func warnIfUntested(_ model: ScanSnapModel) {
        guard let warning = model.untestedWarning, !warnedUntested else { return }
        warnedUntested = true
        Self.log.warning("\(warning, privacy: .public)")
        report(.untestedModel(model))
    }

    /// Whether `model` takes the iX500's duplex JPEG sequence (`ScanSnapModel.USBSequence.duplexJPEG`); an unknown
    /// model gets the iX100's.
    private static func takesDuplexJPEG(_ model: ScanSnapModel?) -> Bool {
        model?.usbSequence == .duplexJPEG
    }

    /// Throws `ScannerError.unsupportedModel` for `what`, a setup write over USB, on a model it was not checked on: the
    /// iX1500 (its reads were checked, no write) and every model not yet checked on hardware.
    private func refuseSetupWrite(_ what: String) async throws {
        guard let model = try await usbModel(), model == .iX1500 || !model.isCheckedOnHardware else { return }
        throw ScannerError.unsupportedModel("\(model.name): \(what) is not yet checked over USB")
    }

    /// Polls the paper sensor until a sheet is loaded (true) or the time passes (false). On the iX500, until the
    /// feeder holds paper (hardware status byte 3 bit 7 clear), since it has no loading step.
    private func waitForSheet(timeout: Duration) async throws -> Bool {
        report(.waitingForSheet)
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while true {
            let status = try await hardwareStatus()
            let head = Array(status.prefix(8))
            if head != lastStatus {
                lastStatus = head
                report(.hardwareStatus(head))
            }
            // A stop asked for while waiting wins over a sheet that is loaded at the same moment.
            if stopRequested { return false }
            // The iX1500 sets byte 2 bit 7 for a sheet it has already picked from the feeder, which then reads empty
            // (2026-12-06, on an iPad: `00 00 80 80` while reading the second of three sheets). So does the iX500, at
            // least with the crop page (2026-12-13, twice): the same reading after the second of three sheets, and the
            // job ended with the third pushed out unscanned. Without the crop page three sheets came through.
            let picked = (picksAhead || duplexJPEG) && status.count > 2 && status[2] & 0x80 != 0
            let ready = duplexJPEG || s1500Sequence ? VENS.hopperHasPaper(status) == true || picked
                : status.count > 2 && status[2] & 0x80 != 0
            if ready {
                report(.sheetLoaded)
                return true
            }
            if clock.now >= deadline { return false }
            try await Task.sleep(for: configuration.pollInterval)
        }
    }

    /// Sets the scanner up, feeds the loaded sheet and reads its image. Nil for a sheet with no image.
    private func scanSheet(index: Int) async throws -> Page? {
        jobStarted = true
        try await command("select feeder", FujitsuUSB.Command.selectFeeder)
        let preRead = window.preReadData
        try await command("pre-read setup", FujitsuUSB.Command.sendDiagnostic(length: preRead.count), output: preRead)
        for page in FujitsuUSB.Window.modePages {
            try await command("MODE SELECT", FujitsuUSB.Command.modeSelect(length: page.count), output: page)
        }
        let windowData = window.windowData
        try await command("SET WINDOW", FujitsuUSB.Command.setWindow(length: windowData.count), output: windowData)
        let gamma = FujitsuUSB.Window.linearGamma
        try await command("SEND gamma", FujitsuUSB.Command.sendGamma(length: gamma.count), output: gamma)
        try await lampOn()
        report(.reading(page: index))
        try await command("feed", FujitsuUSB.Command.feed, timeout: configuration.readTimeout)
        try await command("SCAN", FujitsuUSB.Command.scan, output: [0])
        let sizeData = try await command("READ pixel size", FujitsuUSB.Command.readPixelSize, inputLength: 0x20)
        guard let size = FujitsuUSB.PixelSize(data: sizeData), size.width > 0 else {
            throw ScannerError.commandFailed("READ pixel size", nil)
        }
        let bytesPerLine = size.width * window.composition.bytesPerPixel
        let image = try await readImage(bytesPerLine: bytesPerLine, maximumLines: max(size.lines, window.maximumLines))
        let lines = image.count / bytesPerLine
        guard lines > 0 else {
            blankPagesSkipped += 1
            report(.blankSheetSkipped)
            return nil
        }
        report(.pageRead(page: index, lines: lines))
        let samples = FujitsuUSB.pixelsFromSamples(Array(image.prefix(lines * bytesPerLine)))
        func gray() -> [UInt8] { window.composition == .gray ? samples : PixelConversion.gray(fromRGB: samples) }
        let (format, pixels): (PixelFormat, [UInt8]) = switch configuration.colorMode {
        case .color: (.rgb8, samples)
        case .gray: (.gray8, gray())
        case .blackAndWhite(let threshold):
            (.blackAndWhite1, PixelConversion.blackAndWhite(fromGray: gray(), width: size.width, threshold: threshold))
        }
        return Page(index: index, width: size.width, height: lines, resolution: configuration.resolution, format: format,
                    data: Data(pixels))
    }

    /// Lamp on, retried while the scanner says it is not ready yet (sense key 2) or busy.
    private func lampOn() async throws {
        for attempt in 1...20 {
            do {
                try await command("lamp on", FujitsuUSB.Command.lampOn)
                return
            } catch let error as ScannerError {
                let notReady = switch error {
                case .commandFailed(_, let sense): sense?.key == 2
                case .unexpectedStatus(_, let status): status == UInt32(FujitsuUSB.StatusPacket.busy)
                default: false
                }
                guard notReady, attempt < 20 else { throw error }
                try await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// Image reads of whole lines until the scanner reports the end of the page (CHECK CONDITION with end of
    /// medium; with incorrect length, the information field is how many of the bytes asked for were not real).
    private func readImage(bytesPerLine: Int, maximumLines: Int) async throws -> [UInt8] {
        let length = max(1, 0x40000 / bytesPerLine) * bytesPerLine
        let limit = (maximumLines + 1) * bytesPerLine
        var image: [UInt8] = []
        var waits = 0
        while image.count < limit {
            try Task.checkCancellation()
            let result = try await channel.run(FujitsuUSB.Command.readImage(length: length), output: [],
                                               inputLength: length, timeout: configuration.readTimeout)
            if result.status.isGood {
                image += result.data
                continue
            }
            guard result.status.isCheckCondition else {
                throw ScannerError.unexpectedStatus("READ", UInt32(result.status.scsiStatus))
            }
            guard let sense = try await requestSense() else { throw ScannerError.commandFailed("READ", nil) }
            if sense.key == 3, sense.additionalCode == 0x80, sense.additionalQualifier == 0x13, waits < 300 {
                // No data yet (from Scan's driver): wait and read again.
                waits += 1
                try await Task.sleep(for: .milliseconds(100))
                continue
            }
            if sense.endOfMedium {
                var data = result.data
                if sense.incorrectLength {
                    data = Array(data.prefix(max(0, length - Int(sense.information))))
                }
                image += data
                return image
            }
            throw sense.paperProblem != nil ? ScannerError.paper(sense) : ScannerError.commandFailed("READ", sense)
        }
        return image
    }

    /// Ends the job. A clean end feeds once more (answered 3/80/03, no paper) and clears buffering; with paper
    /// left (the iX500's feeder, or a sheet loaded in the iX100), and after an error or cancellation, the scanner
    /// is halted and the scan cancelled instead; on the iX1500 the sheets that drags in are then discharged
    /// (`dischargeDraggedSheets`), and its panel told the job is over. All with short timeouts, since a stuck scanner would otherwise hold each command for
    /// the full timeout.
    private func finish(cleanly: Bool) async {
        guard jobStarted else { return }
        jobStarted = false
        report(.finishing)
        let short = Duration.seconds(3)
        var paperLeft = false
        let statusCommand = s1500Sequence ? FujitsuUSB.S1500.hardwareStatus : FujitsuUSB.Command.hardwareStatus
        if cleanly, let status = try? await channel.run(statusCommand, output: [],
                                                         inputLength: s1500Sequence ? FujitsuUSB.S1500.hardwareStatusLength : 0x20,
                                                         timeout: short) {
            // A sheet the iX1500 has picked counts as paper left: the ending feed would pull it through unscanned.
            paperLeft = sheetPicked(status.data)
                || (duplexJPEG || s1500Sequence ? VENS.hopperHasPaper(status.data) == true
                    : VENS.iX100SheetReady(status.data) == true)
        }
        // A sheet put in between this read and the ending feed would still be half fed: one round trip's window.
        let endedByFeed = jobEndedByFeed
        jobEndedByFeed = false
        if cleanly && !paperLeft {
            if !endedByFeed {
                _ = try? await channel.run(FujitsuUSB.Command.feed, output: [], inputLength: 0, timeout: short)
                _ = try? await requestSense()
            }
        } else {
            // After an error, or when a scan stops with paper left: the feed that normally ends the job would pull
            // the next sheet in. On the iX500 leaving the job open let the next scan jam a sheet the scanner had
            // started to pick (2026-11-30). Halt, then cancel, as Scan's iX500 cancel does. On the iX100 this
            // leaves a loaded sheet where it was, and the next scan reads it (checked 2026-11-30, firmware 0V00;
            // sending nothing that moves paper did the same).
            _ = try? await channel.run(FujitsuUSB.Command.halt, output: [], inputLength: 0, timeout: short)
            _ = try? await channel.run(FujitsuUSB.Command.cancel, output: [], inputLength: 0, timeout: short)
            // Scan's S1500 driver sends nothing after the cancel.
            if s1500Sequence { return }
            if picksAhead { await dischargeDraggedSheets(timeout: short) }
            // The iX1500's panel stayed on its scanning screen (a spinner and the sheet count) after a job ended this
            // way, until a later scan ended cleanly; MODE SELECT page `2C` `05`, which ScanSnap Home sends once a job
            // is over, cleared it at once (firmware AB00, 2026-12-10).
            if panelModel != nil {
                let page = FujitsuUSB.panelModePage(.jobEnded)
                _ = try? await channel.run(FujitsuUSB.Command.modeSelect(length: page.count), output: page, inputLength: 0,
                                           timeout: short)
            }
        }
        if let ricohWindow {
            let page = ricohWindow.batchPage(start: false)
            _ = try? await channel.run(FujitsuUSB.Command.modeSelect(length: page.count), output: page,
                                       inputLength: 0, timeout: short)
        }
        // ScanSnap Home sends the iX500 no buffering page at the end.
        guard !duplexJPEG else { return }
        let end = FujitsuUSB.Window.endPage
        _ = try? await channel.run(FujitsuUSB.Command.modeSelect(length: end.count), output: end, inputLength: 0,
                                   timeout: short)
    }

    /// Hardware status byte 2 bit 7 on a scanner that picks ahead: a sheet has left the feeder for the paper path
    /// (`waitForSheet`).
    private func sheetPicked(_ status: [UInt8]) -> Bool {
        picksAhead && status.count > 2 && status[2] & 0x80 != 0
    }

    /// The iX1500 (firmware AB00, 2026-12-09): halt and cancel eject the sheet it had picked, but drag the next one
    /// part-way in (byte 2 bit 7 set, the panel showing a jam), and so does every sheet ejected after it. OBJECT
    /// POSITION load then discharge ejects that sheet (about 0.9 s) and drags in the next, so this repeats until byte 2
    /// clears: every sheet left in the feeder comes out unscanned. Discharge alone did nothing to a dragged sheet.
    private func dischargeDraggedSheets(timeout: Duration) async {
        for _ in 0..<Self.maximumSheetsDischarged {
            guard let status = try? await channel.run(FujitsuUSB.Command.hardwareStatus, output: [], inputLength: 0x20,
                                                      timeout: timeout),
                  sheetPicked(status.data) else { return }
            guard let load = try? await channel.run(FujitsuUSB.Command.feed, output: [], inputLength: 0,
                                                    timeout: timeout),
                  load.status.isGood,
                  let discharge = try? await channel.run(FujitsuUSB.Command.discharge, output: [], inputLength: 0,
                                                         timeout: timeout),
                  discharge.status.isGood else {
                _ = try? await requestSense()
                return
            }
        }
    }

    /// More than the iX1500's feeder holds (50 sheets), so a scanner that never clears byte 2 is not asked forever.
    static let maximumSheetsDischarged = 60

    // MARK: The iX500: both sides, JPEG

    /// Scans sheets while the feeder holds paper, as ScanSnap Home does: the setup once, then for each sheet SET
    /// WINDOW, a feed, SCAN for both sides, and reads of both sides until each ends.
    private func scanDuplexSheets(firstSheetTimeout: Duration, nextSheetTimeout: Duration, longPage: Bool,
                                  _ yield: (Page) -> Void) async throws {
        if ricohWindow != nil && longPage { throw ScannerError.unsupportedModel("Ricoh USB long page") }
        let window = FujitsuUSB.DuplexJPEGWindow(resolution: configuration.resolution, longPage: longPage,
                                                 cropsToPaper: cropsOnScanner)
        var sheet = 0, index = 0
        while !stopRequested, sheet < configuration.maximumSheets ?? .max {
            let timeout = sheet == 0 ? firstSheetTimeout : nextSheetTimeout
            // On a scanner that picks ahead, a feeder that stays empty is not yet the end: feed once more, and
            // 3/80/03 means nothing was picked (the iX500's Wi-Fi rule; the iX1500 over USB pushed a picked third
            // sheet out unscanned with the feed that ended the job, 2026-12-06).
            var lastFeed = false
            if try await !waitForSheet(timeout: timeout) {
                if sheet == 0 && !stopRequested { throw ScannerError.noSheet }
                guard picksAhead, !stopRequested else { break }
                lastFeed = true
            }
            if sheet == 0, panelModel == .iX1500, channel.connectedModel == nil || channel.connectedModel == .iX1500 {
                let display = FujitsuUSB.iX1500BatchDisplayPage
                try await command("restart sheet display", FujitsuUSB.Command.modeSelect(length: display.count),
                                  output: display)
                try Task.checkCancellation()
                if stopRequested { break }
            }
            jobStarted = true
            if sheet == 0 {
                // Home skips pre-read and the separate JPEG tables on both Ricoh duplex models.
                if let ricohWindow {
                    let page = ricohWindow.batchPage(start: true)
                    try await command("start batch", FujitsuUSB.Command.modeSelect(length: page.count), output: page)
                    try await command("select feeder", FujitsuUSB.RicohWindow.selectFeeder)
                } else {
                    let preRead = window.preReadData
                    try await command("pre-read setup", FujitsuUSB.Command.sendDiagnostic(length: preRead.count), output: preRead)
                }
                try await command("TEST UNIT READY", FujitsuUSB.Command.testUnitReady)
                for page in ricohWindow?.modePages ?? window.modePagesToSend {
                    try await command("MODE SELECT", FujitsuUSB.Command.modeSelect(length: page.count), output: page)
                }
            }
            let windowData = ricohWindow?.windowData ?? window.windowData
            try await command("SET WINDOW", FujitsuUSB.Command.setWindow(length: windowData.count), output: windowData)
            if sheet == 0 {
                let gamma = ricohWindow?.gamma ?? FujitsuUSB.Window.linearGamma
                try await command("SEND gamma", FujitsuUSB.Command.sendGamma(length: gamma.count), output: gamma)
                if ricohWindow == nil {
                    let tables = window.jpegTablesData
                    try await command("SEND JPEG tables", FujitsuUSB.Command.sendJPEGTables(length: tables.count), output: tables)
                }
            }
            report(.reading(page: index))
            do {
                try await command("feed", FujitsuUSB.Command.feed, timeout: configuration.readTimeout)
            } catch ScannerError.paper(let sense) where sense.paperProblem == .feederEmpty {
                // The sheet was taken away after the sensor saw it, or (`lastFeed`) none was picked: the job's end.
                if sheet == 0 { throw ScannerError.paper(sense) }
                jobEndedByFeed = lastFeed
                break
            }
            try await command("SCAN", FujitsuUSB.Command.scanBothSides, output: FujitsuUSB.Side.allCases.map(\.rawValue))
            let sides = try await readBothSides()
            let sizeData = try await command("READ page size", FujitsuUSB.Command.readPageSize, inputLength: 0x10)
            guard let size = FujitsuUSB.PageSize(data: sizeData) else {
                // Without it each JPEG would claim the window's length and decode padded with grey.
                throw ScannerError.commandFailed("READ page size", nil)
            }
            for side in FujitsuUSB.Side.allCases where side == .front || configuration.includeBacks {
                guard let page = try makePage(sides[side] ?? [], size: size, side: side, sheet: sheet, index: index) else {
                    blankPagesSkipped += 1
                    report(.blankSheetSkipped)
                    continue
                }
                report(.pageRead(page: index, lines: page.height))
                yield(page)
                index += 1
            }
            sheet += 1
        }
    }

    /// Reads both sides' JPEG data, taking turns, until each has ended. A side with nothing ready answers 3/80/13;
    /// the end of a side is CHECK CONDITION with end of medium and incorrect length, the information field giving
    /// how many of the bytes asked for are not image (all of them on later reads), as Home's capture shows.
    private func readBothSides() async throws -> [FujitsuUSB.Side: [UInt8]] {
        let length = 0x10000
        var data: [FujitsuUSB.Side: [UInt8]] = [:]
        var ended: Set<FujitsuUSB.Side> = []
        let clock = ContinuousClock()
        var lastData = clock.now
        while ended.count < FujitsuUSB.Side.allCases.count {
            try Task.checkCancellation()
            var progressed = false
            for side in FujitsuUSB.Side.allCases where !ended.contains(side) {
                let result = try await channel.run(FujitsuUSB.Command.readImage(side: side, length: length), output: [],
                                                   inputLength: length, timeout: configuration.readTimeout)
                if result.status.isGood {
                    data[side, default: []] += result.data
                    // An empty answer is no progress, so a scanner that keeps sending nothing reaches the timeout.
                    if !result.data.isEmpty { progressed = true }
                    continue
                }
                guard result.status.isCheckCondition else {
                    throw ScannerError.unexpectedStatus("READ", UInt32(result.status.scsiStatus))
                }
                guard let sense = try await requestSense() else { throw ScannerError.commandFailed("READ", nil) }
                if sense.key == 3, sense.additionalCode == 0x80, sense.additionalQualifier == 0x13 { continue }
                guard sense.endOfMedium else {
                    throw sense.paperProblem != nil ? ScannerError.paper(sense) : ScannerError.commandFailed("READ", sense)
                }
                let real = sense.incorrectLength ? max(0, length - Int(sense.information)) : result.data.count
                data[side, default: []] += result.data.prefix(real)
                ended.insert(side)
                progressed = true
            }
            if progressed {
                lastData = clock.now
            } else {
                if clock.now - lastData > configuration.readTimeout { throw ScannerError.timedOut("READ") }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        return data
    }

    /// A page from one side's JPEG, its height set to the sheet's real length; nil for a side with no image.
    private func makePage(_ jpeg: [UInt8], size: FujitsuUSB.PageSize?, side: FujitsuUSB.Side, sheet: Int,
                          index: Int) throws -> Page? {
        guard !jpeg.isEmpty else { return nil }
        var file = jpeg
        if let lines = size?.lines, lines > 0, let fixed = FujitsuUSB.settingJPEGHeight(jpeg, to: lines) { file = fixed }
        guard let (width, height) = FujitsuUSB.jpegSize(file), width > 0, height > 0 else {
            throw ScannerError.commandFailed("READ (not a JPEG)", nil)
        }
        let resolution = ricohWindow?.resolution ?? configuration.resolution
        func page(_ format: PixelFormat, _ bytes: [UInt8], width: Int = width) -> Page {
            Page(index: index, width: width, height: height, resolution: resolution, format: format, data: Data(bytes),
                 side: side, sheet: sheet)
        }
        switch configuration.colorMode {
        case .color:
            return page(.jpeg, file)
        case .gray:
            guard let gray = JPEGDecoding.gray(file, width: width, height: height) else {
                throw ScannerError.commandFailed("decoding the JPEG", nil)
            }
            return page(.gray8, gray)
        case .blackAndWhite(let threshold):
            guard let gray = JPEGDecoding.gray(file, width: width, height: height) else {
                throw ScannerError.commandFailed("decoding the JPEG", nil)
            }
            if cropsWidthOnDevice, resolution == 600,
               let columns = PaperEdges.columns(gray: gray, width: width, height: height, resolution: resolution),
               columns.count < width {
                let cut = PaperEdges.cropped(gray: gray, width: width, columns: columns)
                return page(.blackAndWhite1, PixelConversion.blackAndWhite(fromGray: cut, width: columns.count,
                                                                           threshold: threshold), width: columns.count)
            }
            return page(.blackAndWhite1, PixelConversion.blackAndWhite(fromGray: gray, width: width, threshold: threshold))
        }
    }

    // MARK: The S1500, S510 and S500: raw colour or grey, the sides in turns

    /// Scans sheets while the feeder holds paper, as Scan's S1500 driver does (`FujitsuUSB.S1500`): the setup once
    /// (feeder, mode pages, the window for each side, the gamma table, the lamp), then for each sheet a feed, a wait
    /// until ready, SCAN for the sides, each side's pixel size, and reads of the sides in turns until each ends. Only
    /// the front when `includeBacks` is false.
    private func scanS1500Sheets(firstSheetTimeout: Duration, nextSheetTimeout: Duration,
                                 _ yield: (Page) -> Void) async throws {
        let sides: [FujitsuUSB.Side] = configuration.includeBacks ? [.front, .back] : [.front]
        let grayFromScanner = configuration.colorMode != .color && configuration.grayFromScanner
        let window = FujitsuUSB.Window(resolution: configuration.resolution,
                                       composition: grayFromScanner ? .gray : .color)
        var layout = FujitsuUSB.S1500.ColorLayout.rgbPixels
        var sheet = 0, index = 0
        while !stopRequested, sheet < configuration.maximumSheets ?? .max {
            let timeout = sheet == 0 ? firstSheetTimeout : nextSheetTimeout
            if try await !waitForSheet(timeout: timeout) {
                if sheet == 0 && !stopRequested { throw ScannerError.noSheet }
                break
            }
            jobStarted = true
            if sheet == 0 {
                try await command("select feeder", FujitsuUSB.Command.selectFeeder)
                for page in FujitsuUSB.S1500.modePages {
                    do {
                        try await command("MODE SELECT", FujitsuUSB.Command.modeSelect(length: page.count), output: page)
                    } catch ScannerError.commandFailed where FujitsuUSB.S1500.optionalModePages.contains(page[4]) {
                        // The S510M refused the buffering page (Scan's S510 profile); SANE goes on too.
                    }
                }
                layout = try await setS1500Window(window, sides: sides)
                let gamma = FujitsuUSB.S1500.gamma
                try await command("SEND gamma", FujitsuUSB.Command.sendGamma(length: gamma.count), output: gamma)
                try await lampOn()
            }
            report(.reading(page: index))
            do {
                try await command("feed", FujitsuUSB.Command.feed, timeout: configuration.readTimeout)
            } catch ScannerError.paper(let sense) where sense.paperProblem == .feederEmpty {
                // The sheet was taken away after the sensor saw it: the job's end.
                if sheet == 0 { throw ScannerError.paper(sense) }
                jobEndedByFeed = true
                break
            }
            try await waitUntilReady()
            let scan = FujitsuUSB.S1500.scan(sides)
            try await command("SCAN", scan.cdb, output: scan.data)
            var sizes: [FujitsuUSB.Side: FujitsuUSB.PixelSize] = [:]
            for side in sides {
                let data = try await command("READ pixel size", FujitsuUSB.S1500.readPixelSize(side: side),
                                             inputLength: 0x20)
                guard let size = FujitsuUSB.PixelSize(data: data), size.width > 0 else {
                    throw ScannerError.commandFailed("READ pixel size", nil)
                }
                sizes[side] = size
            }
            let images = try await readS1500Sides(sizes, bytesPerPixel: window.composition.bytesPerPixel,
                                                  maximumLines: window.maximumLines)
            for side in sides {
                let width = sizes[side]?.width ?? 0
                guard let page = makeS1500Page(images[side] ?? [], width: width, composition: window.composition,
                                               layout: layout, side: side, sheet: sheet, index: index) else {
                    blankPagesSkipped += 1
                    report(.blankSheetSkipped)
                    continue
                }
                report(.pageRead(page: index, lines: page.height))
                yield(page)
                index += 1
            }
            sheet += 1
        }
    }

    /// SET WINDOW for `sides`. For colour, tries each layout (`FujitsuUSB.S1500.ColorLayout`) until the scanner takes
    /// one, as SANE does, starting with the one it took before; returns it. The S1500 takes the first, RGB pixels.
    private func setS1500Window(_ window: FujitsuUSB.Window,
                                sides: [FujitsuUSB.Side]) async throws -> FujitsuUSB.S1500.ColorLayout {
        guard window.composition == .color else {
            let data = FujitsuUSB.S1500.windowData(window, sides: sides)
            try await command("SET WINDOW", FujitsuUSB.Command.setWindow(length: data.count), output: data)
            return .rgbPixels
        }
        let known = s1500Layout.map { [$0] } ?? []
        let layouts = known + FujitsuUSB.S1500.ColorLayout.allCases.filter { !known.contains($0) }
        var lastError: (any Error)?
        for layout in layouts {
            let data = FujitsuUSB.S1500.windowData(window, sides: sides, layout: layout)
            do {
                try await command("SET WINDOW", FujitsuUSB.Command.setWindow(length: data.count), output: data)
                s1500Layout = layout
                return layout
            } catch ScannerError.commandFailed(let name, let sense) where sense?.key == 5 {
                // Illegal request: this layout is not one the scanner takes.
                lastError = ScannerError.commandFailed(name, sense)
            }
        }
        throw lastError ?? ScannerError.commandFailed("SET WINDOW", nil)
    }

    /// TEST UNIT READY after a feed until the scanner is ready (not "not ready" or busy), as Scan's S1500 driver and
    /// SANE wait before SCAN.
    private func waitUntilReady() async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + configuration.readTimeout
        while true {
            let result = try await channel.run(FujitsuUSB.Command.testUnitReady, output: [], inputLength: 0,
                                               timeout: configuration.commandTimeout)
            if result.status.isGood { return }
            var notReady = result.status.scsiStatus == FujitsuUSB.StatusPacket.busy
            if result.status.isCheckCondition {
                let sense = try await requestSense()
                if let sense, sense.paperProblem != nil { throw ScannerError.paper(sense) }
                notReady = sense?.key == 2
                if !notReady { throw ScannerError.commandFailed("TEST UNIT READY", sense) }
            }
            guard notReady, clock.now < deadline else {
                throw ScannerError.unexpectedStatus("TEST UNIT READY", UInt32(result.status.scsiStatus))
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Reads the sides' image data in turns, until each has ended: before a side's first read the read-image control
    /// for it, then reads of whole lines up to 32 KiB, as Scan's driver does. A side ends once its pixel size's lines
    /// are read (the window's `maximumLines` when it gives none), or earlier with CHECK CONDITION and end of medium (with incorrect length, the information field is
    /// how many bytes asked for were not image); one with nothing ready answers 3/80/13.
    private func readS1500Sides(_ sizes: [FujitsuUSB.Side: FujitsuUSB.PixelSize], bytesPerPixel: Int,
                                maximumLines: Int) async throws -> [FujitsuUSB.Side: [UInt8]] {
        let sides = FujitsuUSB.Side.allCases.filter { sizes[$0] != nil }
        var data: [FujitsuUSB.Side: [UInt8]] = [:]
        var ended: Set<FujitsuUSB.Side> = []
        var started: Set<FujitsuUSB.Side> = []
        let clock = ContinuousClock()
        var lastData = clock.now
        while ended.count < sides.count {
            try Task.checkCancellation()
            var progressed = false
            for side in sides where !ended.contains(side) {
                let bytesPerLine = (sizes[side]?.width ?? 0) * bytesPerPixel
                let lines = sizes[side]?.lines ?? 0
                let total = bytesPerLine * (lines > 0 ? lines : maximumLines)
                let remaining = total - data[side, default: []].count
                guard remaining > 0 else {
                    ended.insert(side)
                    continue
                }
                let length = FujitsuUSB.S1500.readLength(bytesPerLine: bytesPerLine, remaining: remaining)
                if !started.contains(side) {
                    try await command("read image control",
                                      FujitsuUSB.S1500.readImageControl(side: side, length: length))
                    started.insert(side)
                }
                let result = try await channel.run(FujitsuUSB.Command.readImage(side: side, length: length), output: [],
                                                   inputLength: length, timeout: configuration.readTimeout)
                if result.status.isGood {
                    data[side, default: []] += result.data
                    if !result.data.isEmpty { progressed = true }
                    if data[side, default: []].count >= total { ended.insert(side) }
                    continue
                }
                guard result.status.isCheckCondition else {
                    throw ScannerError.unexpectedStatus("READ", UInt32(result.status.scsiStatus))
                }
                guard let sense = try await requestSense() else { throw ScannerError.commandFailed("READ", nil) }
                if sense.key == 3, sense.additionalCode == 0x80, sense.additionalQualifier == 0x13 { continue }
                guard sense.endOfMedium else {
                    throw sense.paperProblem != nil ? ScannerError.paper(sense) : ScannerError.commandFailed("READ", sense)
                }
                let real = sense.incorrectLength ? max(0, length - Int(sense.information)) : result.data.count
                data[side, default: []] += result.data.prefix(real)
                ended.insert(side)
                progressed = true
            }
            if progressed {
                lastData = clock.now
            } else {
                if clock.now - lastData > configuration.readTimeout { throw ScannerError.timedOut("READ") }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        return data
    }

    /// A page from one side's samples (whole lines of `width` pixels, inverted, colour in `layout`); nil for a side
    /// with no image.
    private func makeS1500Page(_ image: [UInt8], width: Int, composition: FujitsuUSB.Composition,
                               layout: FujitsuUSB.S1500.ColorLayout, side: FujitsuUSB.Side, sheet: Int,
                               index: Int) -> Page? {
        let bytesPerLine = width * composition.bytesPerPixel
        guard bytesPerLine > 0 else { return nil }
        let lines = image.count / bytesPerLine
        guard lines > 0 else { return nil }
        var samples = FujitsuUSB.pixelsFromSamples(Array(image.prefix(lines * bytesPerLine)))
        if composition == .color { samples = layout.rgbPixels(samples, width: width) }
        func gray() -> [UInt8] { composition == .gray ? samples : PixelConversion.gray(fromRGB: samples) }
        let (format, pixels): (PixelFormat, [UInt8]) = switch configuration.colorMode {
        case .color: (.rgb8, samples)
        case .gray: (.gray8, gray())
        case .blackAndWhite(let threshold):
            (.blackAndWhite1, PixelConversion.blackAndWhite(fromGray: gray(), width: width, threshold: threshold))
        }
        return Page(index: index, width: width, height: lines, resolution: configuration.resolution, format: format,
                    data: Data(pixels), side: side, sheet: sheet)
    }

    // MARK: Commands

    /// The hardware status: 12 bytes from an S1500-family scanner (`s1500`, by default the scan's model), 32 from
    /// the others.
    private func hardwareStatus(s1500: Bool? = nil) async throws -> [UInt8] {
        if s1500 ?? s1500Sequence {
            return try await command("hardware status", FujitsuUSB.S1500.hardwareStatus,
                                     inputLength: FujitsuUSB.S1500.hardwareStatusLength)
        }
        return try await command("hardware status", FujitsuUSB.Command.hardwareStatus, inputLength: 0x20)
    }

    /// Runs one command. CHECK CONDITION becomes `ScannerError.paper` or `.commandFailed` with the sense data.
    @discardableResult
    private func command(_ name: String, _ cdb: [UInt8], output: [UInt8] = [], inputLength: Int = 0,
                         timeout: Duration? = nil) async throws -> [UInt8] {
        let result = try await channel.run(cdb, output: output, inputLength: inputLength,
                                           timeout: timeout ?? configuration.commandTimeout)
        if result.status.isGood { return result.data }
        guard result.status.isCheckCondition else {
            throw ScannerError.unexpectedStatus(name, UInt32(result.status.scsiStatus))
        }
        let sense = try? await requestSense()
        if let sense, sense.paperProblem != nil { throw ScannerError.paper(sense) }
        throw ScannerError.commandFailed(name, sense)
    }

    private func requestSense() async throws -> SCSISense? {
        let result = try await channel.run(FujitsuUSB.Command.requestSense, output: [], inputLength: 0x12,
                                           timeout: configuration.commandTimeout)
        return SCSISense(result.data)
    }

    private func report(_ progress: Progress) {
        configuration.onProgress?(progress)
    }
}

extension USBScanner.Configuration {
    /// This configuration changed to follow a touch-panel tile's settings (`followsPanelSettings`): its colour mode
    /// (black and white keeps this configuration's threshold), its quality's resolution, rounded down to one USB takes
    /// (150, 200, 300 or 600: Better in black and white, 400 dpi, gives 300), and one side or both. Automatic values,
    /// and values this package does not know, keep this configuration's.
    public func following(_ settings: SSNR.ScanSettings) -> Self {
        var followed = self
        switch settings.colorMode {
        case .color: followed.colorMode = .color
        case .gray: followed.colorMode = .gray
        case .blackAndWhite:
            if case .blackAndWhite = colorMode {} else { followed.colorMode = .blackAndWhite() }
        case .automatic, nil: break
        }
        let blackAndWhite = if case .blackAndWhite = followed.colorMode { true } else { false }
        if let resolution = settings.quality?.resolution(blackAndWhite: blackAndWhite) {
            followed.resolution = [600, 300, 200, 150].first { $0 <= resolution } ?? 150
        }
        if let sides = settings.sides { followed.includeBacks = sides == .both }
        return followed
    }
}

private extension ScanSnapModel {
    /// Sharing a scan controller does not establish compatibility with the panel's user and profile commands.
    var supportsUSBPanel: Bool { buttonCapabilities(over: .usb).savedPanelUser != .unsupported }
}
