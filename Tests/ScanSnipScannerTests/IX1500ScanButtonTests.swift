import Foundation
import Testing
@testable import ScanSnipScanner
@testable import ScanSnipTesting
import ScanSnipProtocol

/// `IX1500Scanner` in `.scanButton` mode, as the ScanSnap iOS app connects (captured 2026-12-06): a mode-1
/// registration with the name and no host ID, no JSON call at all, a scan on the Scan notice, and a release on leaving.
@Suite struct IX1500ScanButtonTests {
    static let identity = IX1500Scanner.Identity(mac: [0x02, 0x53, 0x53, 0, 0, 2], userID: String(repeating: "B", count: 32),
                                                 hostPort: 55275, name: "ScanSnip phone")

    static func scanNotice(counter: UInt8) -> [UInt8] { FakeIX1500.scanNotice(counter: counter) }

    func client(_ scanner: FakeIX1500) -> IX1500Scanner {
        var configuration = IX1500Scanner.Configuration(identity: Self.identity, profiles: [])
        configuration.mode = .scanButton
        configuration.statusInterval = .milliseconds(10)
        return IX1500Scanner(transport: scanner, configuration: configuration)
    }

    @Test func registersInModeOneWithItsNameAndNoHostID() async throws {
        // Another user is chosen on the panel: the mode-1 registration does not wait for the panel.
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [1, 2, 3, 4, 5, 6, 7, 8]), profileList: nil)
        let client = client(scanner)
        // The stream lives only in this task: once it returns, the stream ends and the client leaves.
        let connected = Task { () -> Bool in
            for try await event in await client.standby() { if case .connected = event { return true } }
            return false
        }
        #expect(try await connected.value)

        let register = SSNR.ControlCommand.register.rawValue
        #expect(scanner.controlCommands.first == register)
        let body = try #require(scanner.controlBodies.first)
        #expect(body.count == 352)
        #expect(Array(body[4..<8]) == [0, 0, 0, 1])
        #expect(Array(body[18..<20]) == [0xD7, 0xEB])
        #expect(Array(body[76..<84]) == [UInt8](repeating: 0, count: 8))
        #expect(Array(body[96..<110]) == Array("ScanSnip phone".utf8))
        #expect(body[110] == 0)

        // Leaving (the stream ended, as when its consumer stops) releases (0x12); nothing in between was a JSON call.
        await client.waitUntilIdle()
        #expect(scanner.controlCommands.last == SSNR.ControlCommand.cancel.rawValue)
        #expect(!scanner.controlCommands.contains(SSNR.ControlCommand.json.rawValue))
    }

    @Test func scansOnTheNoticeWithoutAskingForATile() async throws {
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil,
                                 notices: [Self.scanNotice(counter: 4), Self.scanNotice(counter: 4)])
        let client = client(scanner)
        let watch = Task { () -> [String] in
        var seen: [String] = []
        for try await event in await client.standby() {
            switch event {
            case .scanButton(let profile): seen.append(profile == nil ? "button" : "button with a profile")
            case .scanStarted(let profile, _, _): seen.append(profile == nil ? "started" : "started with a profile")
            // The fake answers reads with no image, so the job ends with an error and standing by goes on.
            case .scanEnded: seen.append("ended")
            default: continue
            }
            if seen.last == "ended" { break }
        }
        return seen
        }
        let seen = try await watch.value
        await client.waitUntilIdle()
        // One scan for the notice and its repeat; the job began with D5 and was ended with D6.
        #expect(seen == ["button", "started", "ended"])
        #expect(scanner.cdbOpcodes.contains(0xD5))
        // StartJob with byte 3 set, as the iOS app sends it, so the panel counts this scan's sheets from 1.
        #expect(scanner.cdbs.first { $0.first == 0xD5 }.map { Array($0.prefix(6)) } == [0xD5, 0, 0, 1, 8, 8])
        #expect(scanner.cdbOpcodes.contains(0xD6))
        #expect(!scanner.controlCommands.contains(SSNR.ControlCommand.json.rawValue))
    }

    /// Scans on one Scan notice and returns the events up to the scan's end, then stops standing by.
    func scanOnce(_ scanner: FakeIX1500, _ client: IX1500Scanner) async throws -> (pages: [WiFiScanner.Page], ended: (any Error)?) {
        let watch = Task { () -> ([WiFiScanner.Page], (any Error)?) in
            var pages: [WiFiScanner.Page] = []
            for try await event in await client.standby() {
                switch event {
                case .page(let page): pages.append(page)
                case .scanEnded(let error): return (pages, error)
                default: continue
                }
            }
            return (pages, ScannerError.connectionClosed("standing by ended"))
        }
        let result = try await watch.value
        await client.waitUntilIdle()
        return result
    }

    @Test func aStackScansEverySheetUntilTheFeederIsEmpty() async throws {
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil,
                                 notices: [Self.scanNotice(counter: 1)], sheets: 3)
        let (pages, ended) = try await scanOnce(scanner, client(scanner))
        #expect(ended == nil)
        #expect(pages.map(\.sheet) == [0, 0, 1, 1, 2, 2])
        #expect(pages.map(\.side) == [.front, .back, .front, .back, .front, .back])
        #expect(pages.allSatisfy { $0.data == Data(FakeIX1500.jpeg) })
        #expect(scanner.sheetsFed == 3)
        #expect(scanner.cdbOpcodes.last == 0xD6)
    }

    /// A baseline JPEG's start: start of image, then a start-of-frame segment with this height and width.
    static func jpeg(width: Int, height: Int) -> [UInt8] {
        [0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x11, 0x08, UInt8(height >> 8), UInt8(height & 0xFF), UInt8(width >> 8),
         UInt8(width & 0xFF), 0x03, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1, 0xFF, 0xD9]
    }

    /// The image information: window width and lines, then the sheet's width and lines (big-endian u32s), padded to 0x20.
    static func imageInfo(windowLines: Int, lines: Int) -> [UInt8] {
        VENS.bigEndian(UInt32(2608)) + VENS.bigEndian(UInt32(windowLines)) + VENS.bigEndian(UInt32(2608))
            + VENS.bigEndian(UInt32(lines)) + [UInt8](repeating: 0, count: 16)
    }

    /// A long page comes as a JPEG of the whole 863 mm window (10192 lines at 300 dpi) with grey below the sheet; the
    /// image information gives the sheet's 8880 lines, and both sides are cut to them (receipt, 2026-12-06).
    @Test func aLongPageIsCutToTheSheetsLength() async throws {
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil,
                                 notices: [Self.scanNotice(counter: 1)], sheets: 1,
                                 image: Self.jpeg(width: 2608, height: 10192),
                                 imageInfo: Self.imageInfo(windowLines: 10192, lines: 8880))
        let (pages, ended) = try await scanOnce(scanner, client(scanner))
        #expect(ended == nil)
        #expect(pages.count == 2)
        #expect(pages.allSatisfy { FujitsuUSB.jpegSize([UInt8]($0.data))?.height == 8880 })
        #expect(pages.allSatisfy { FujitsuUSB.jpegSize([UInt8]($0.data))?.width == 2608 })
    }

    /// The first status after the Scan notice, byte 4: `21` when Scan was held on a tile, `01` for a press (2026-12-06).
    /// A hold scans a long page even when the settings ask for the automatic size, and says so.
    @Test(arguments: [(UInt8(0x21), true), (0x20, true), (0x01, false)])
    func aHeldScanAsksForALongPage(buttonByte: UInt8, held: Bool) async throws {
        var status = IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8))
        status[4] = buttonByte
        let scanner = FakeIX1500(status: status, profileList: nil, notices: [Self.scanNotice(counter: 1)], sheets: 1)
        var configuration = IX1500Scanner.Configuration(identity: Self.identity, profiles: [])
        configuration.mode = .scanButton
        configuration.statusInterval = .milliseconds(10)
        configuration.parameters.pageSize = .automatic
        let client = IX1500Scanner(transport: scanner, configuration: configuration)
        // Up to the scan's end, so the whole job (and its D4) was sent.
        let watch = Task { () -> [Bool]? in
            var flags: [Bool]?
            for try await event in await client.standby() {
                if case .scanStarted(_, let longPage, let wasHeld) = event { flags = [longPage, wasHeld] }
                if case .scanEnded = event { return flags }
            }
            return nil
        }
        #expect(try await watch.value == [held, held])
        await client.waitUntilIdle()
        var expected = configuration.parameters
        if held { expected.pageSize = .longPage }
        #expect(scanner.dataOut[0xD4] == SSNR.parameterBlock(expected))
    }

    /// With the default long-page settings a press is a long-page job too, but not held (as `WiFiScanner` reports it).
    @Test func aPressWithTheDefaultSettingsIsALongPageNotHeld() async throws {
        var status = IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8))
        status[4] = 0x01
        let scanner = FakeIX1500(status: status, profileList: nil, notices: [Self.scanNotice(counter: 1)], sheets: 1)
        var configuration = IX1500Scanner.Configuration(identity: Self.identity, profiles: [])
        configuration.mode = .scanButton
        configuration.statusInterval = .milliseconds(10)
        let client = IX1500Scanner(transport: scanner, configuration: configuration)
        let watch = Task { () -> [Bool]? in
            var flags: [Bool]?
            for try await event in await client.standby() {
                if case .scanStarted(_, let longPage, let wasHeld) = event { flags = [longPage, wasHeld] }
                if case .scanEnded = event { return flags }
            }
            return nil
        }
        #expect(try await watch.value == [true, false])
        await client.waitUntilIdle()
    }

    /// A standby with its hold settings and a status byte 4 for the button; the flags and the `D4` the scan sent.
    func holdScan(buttonByte: UInt8, onHold: VENS.ScanParameters?,
                  press: VENS.ScanParameters) async throws -> (flags: [Bool]?, d4: [UInt8]?) {
        var status = IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8))
        status[4] = buttonByte
        let scanner = FakeIX1500(status: status, profileList: nil, notices: [Self.scanNotice(counter: 1)], sheets: 1)
        var configuration = IX1500Scanner.Configuration(identity: Self.identity, profiles: [])
        configuration.mode = .scanButton
        configuration.statusInterval = .milliseconds(10)
        configuration.parameters = press
        let client = IX1500Scanner(transport: scanner, configuration: configuration)
        let watch = Task { () -> [Bool]? in
            var flags: [Bool]?
            for try await event in await client.standby(onHold: onHold) {
                if case .scanStarted(_, let longPage, let wasHeld) = event { flags = [longPage, wasHeld] }
                if case .scanEnded = event { return flags }
            }
            return nil
        }
        let flags = try await watch.value
        await client.waitUntilIdle()
        return (flags, scanner.dataOut[0xD4])
    }

    /// `onHold` is the job for a hold, sent as given (here the automatic size, not made a long page).
    @Test func onHoldChoosesTheJobForAHold() async throws {
        let hold = VENS.ScanParameters(resolution: 600, pageSize: .automatic)
        let press = VENS.ScanParameters(resolution: 150, pageSize: .longPage)
        let result = try await holdScan(buttonByte: 0x21, onHold: hold, press: press)
        #expect(result.flags == [false, true])
        #expect(result.d4 == SSNR.parameterBlock(hold))
    }

    /// At 600 dpi (2026-12-11): a press with the default long page is sent the automatic size, uncropped, and said
    /// not to be a long page; a hold scans a long page at 300 dpi; a long-page `onHold` at 600 dpi is made automatic.
    @Test func at600dpiNoLongPageAndNoCropping() async throws {
        let press = VENS.ScanParameters(resolution: 600, pageSize: .longPage)
        var sent = press
        sent.pageSize = .automatic
        sent.cropsToPaper = false
        let pressed = try await holdScan(buttonByte: 0x01, onHold: nil, press: press)
        #expect(pressed.flags == [false, false])
        #expect(pressed.d4 == SSNR.homeParameterBlock(sent))

        let held = try await holdScan(buttonByte: 0x21, onHold: nil, press: press)
        #expect(held.flags == [true, true])
        #expect(held.d4 == SSNR.croppingParameterBlock(.init(resolution: 300, pageSize: .longPage)))

        let given = try await holdScan(buttonByte: 0x21, onHold: press, press: press)
        #expect(given.flags == [false, true])
        #expect(given.d4 == SSNR.homeParameterBlock(sent))
    }

    /// A little-endian TIFF header with nothing after it: the fake's stand-in for the scanner's G4 TIFF.
    static let tiff: [UInt8] = [0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00]

    /// Black and white (600 dpi): no `E9`, the black-and-white `D4`, both sides read, and each side a TIFF as it came,
    /// not cut by the image information's lines.
    @Test func blackAndWhiteSendsNoE9AndGivesTIFFs() async throws {
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil,
                                 notices: [Self.scanNotice(counter: 1)], sheets: 2, image: Self.tiff,
                                 imageInfo: Self.imageInfo(windowLines: 5000, lines: 10))
        var configuration = IX1500Scanner.Configuration(identity: Self.identity, profiles: [])
        configuration.mode = .scanButton
        configuration.statusInterval = .milliseconds(10)
        configuration.parameters = VENS.ScanParameters(resolution: 600, pageSize: .automatic, colorMode: .blackAndWhite)
        let (pages, ended) = try await scanOnce(scanner, IX1500Scanner(transport: scanner, configuration: configuration))
        #expect(ended == nil)
        #expect(!scanner.cdbOpcodes.contains(0xE9))
        #expect(scanner.dataOut[0xD4] == SSNR.blackAndWhiteParameterBlock(configuration.parameters))
        #expect(pages.map(\.side) == [.front, .back, .front, .back])
        #expect(pages.allSatisfy { $0.format == .tiff && $0.data == Data(Self.tiff) })
    }

    /// A hold in black and white at 600 dpi keeps 600 dpi (a 300 dpi window) and asks for a long page; colour at 600
    /// drops to 300 dpi for a hold.
    @Test func aBlackAndWhiteHoldKeepsItsResolution() async throws {
        let press = VENS.ScanParameters(resolution: 600, pageSize: .automatic, colorMode: .blackAndWhite)
        let held = try await holdScan(buttonByte: 0x21, onHold: nil, press: press)
        #expect(held.flags == [true, true])
        #expect(held.d4 == SSNR.blackAndWhiteParameterBlock(.init(resolution: 600, pageSize: .longPage,
                                                                  colorMode: .blackAndWhite)))
    }

    /// The iX500 does not make black and white: `WiFiScanner` refuses it, colour goes on as before.
    @Test func theIX500RefusesBlackAndWhite() {
        let refusal = WiFiScanner.iX500Refusal(.init(resolution: 600, colorMode: .blackAndWhite))
        #expect(refusal?.contains("black and white") == true)
        #expect(WiFiScanner.iX500Refusal(.init(resolution: 600)) == nil)
        #expect(WiFiScanner.iX500Refusal(.init(resolution: 400)) != nil)
    }

    /// A press still scans `Configuration.parameters` when `onHold` is given.
    @Test func onHoldLeavesAPressAlone() async throws {
        let hold = VENS.ScanParameters(resolution: 600, pageSize: .automatic)
        let press = VENS.ScanParameters(resolution: 150, pageSize: .longPage)
        let result = try await holdScan(buttonByte: 0x01, onHold: hold, press: press)
        #expect(result.flags == [true, false])
        #expect(result.d4 == SSNR.parameterBlock(press))
    }

    /// Hold settings the scanner cannot take end the stream before anything is sent.
    @Test func invalidOnHoldSettingsAreRefused() async throws {
        var hold = VENS.ScanParameters(resolution: 600)
        hold.removesBlankPages = true
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8)),
                                 profileList: nil, notices: [], sheets: 0)
        let client = client(scanner)
        await #expect(throws: ScannerError.self) {
            for try await _ in await client.standby(onHold: hold) {}
        }
    }

    /// Every scan asks for a long page: the automatic size jams on a longer sheet, and a hold is not seen.
    @Test func scansAskForALongPageByDefault() {
        #expect(IX1500Scanner.Configuration(identity: Self.identity, profiles: []).parameters.pageSize == .longPage)
    }

    /// A short sheet's JPEG already has its own height: it is left as it came, and never made longer.
    @Test func aJPEGIsNeverLengthened() {
        let short = Self.jpeg(width: 2608, height: 1928)
        #expect(IX1500Scanner.cutting(short, to: 1928) == short)
        #expect(IX1500Scanner.cutting(short, to: 10192) == short)
        #expect(IX1500Scanner.cutting(short, to: 0) == short)
        #expect(IX1500Scanner.cutting(FakeIX1500.jpeg, to: 100) == FakeIX1500.jpeg)  // no frame header
    }

    /// Stopping while the first sheet is read: that sheet's two sides still come back, no other sheet is fed, and the
    /// job ends normally.
    @Test func stopAfterCurrentSheetFinishesTheSheetInHand() async throws {
        let box = LockedBox<IX1500Scanner?>(nil)
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil,
                                 notices: [Self.scanNotice(counter: 1)], sheets: 3,
                                 onFrontRead: { index in if index == 0 { await box.value?.stopAfterCurrentSheet() } })
        let client = client(scanner)
        box.value = client
        let (pages, ended) = try await scanOnce(scanner, client)
        #expect(ended == nil)
        #expect(pages.map(\.sheet) == [0, 0])
        #expect(pages.map(\.side) == [.front, .back])
        #expect(scanner.sheetsFed == 1)
        #expect(scanner.cdbOpcodes.filter { $0 == 0xE0 }.count == 1)
        #expect(scanner.cdbOpcodes.last == 0xD6)
    }

    @Test func stopWithNoScanRunningDoesNothing() async throws {
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil,
                                 notices: [Self.scanNotice(counter: 1)], sheets: 2)
        let client = client(scanner)
        await client.stopAfterCurrentSheet()  // before any scan: must not stop the next one
        let (pages, _) = try await scanOnce(scanner, client)
        #expect(pages.count == 4)
    }

    /// One unanswered status read (seen once from an iPhone) costs a new connection, not standing by.
    @Test func anUnansweredStatusReadIsRetriedOnANewConnection() async throws {
        // A notice that is not Scan first, so the first status read is standing by's poll, then the press.
        var other = Self.scanNotice(counter: 1)
        other[11] = 0x30
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil,
                                 notices: [other, Self.scanNotice(counter: 2)], sheets: 1, statusRepliesToDrop: 1, statusReadsBeforeDrop: 2)
        let (pages, ended) = try await scanOnce(scanner, client(scanner))
        #expect(ended == nil)
        #expect(pages.count == 2)
    }

    /// Two in a row end standing by, with an error that names the command.
    @Test func twoUnansweredStatusReadsEndStandingByNamingTheCommand() async throws {
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil,
                                 statusRepliesToDrop: 2, statusReadsBeforeDrop: 2)
        let client = client(scanner)
        let watch = Task { () -> (any Error)? in
            do {
                for try await _ in await client.standby() {}
                return nil
            } catch {
                return error
            }
        }
        let error = await watch.value
        await client.waitUntilIdle()
        guard case ScannerError.timedOut(let what)? = error else {
            Issue.record("expected a timeout, got \(String(describing: error))")
            return
        }
        #expect(what.hasSuffix("to C2"))
        #expect(scanner.controlCommands.last == SSNR.ControlCommand.cancel.rawValue)  // still released
    }
}

extension IX1500ScanButtonTests {
    @Test func onlySelectedPeerCanStartOneBatch() async throws {
        let fake = FakeIX1500(status: FakeIX1500.status(chosen: Self.identity.mac + [0, 0]), profileList: nil,
                              notices: [7, 7, 7, 8].map(Self.scanNotice), sheets: 1,
                              noticeSenders: [[192, 0, 2, 21]])
        let client = client(fake)
        var counters: [UInt8] = []
        var pages = 0
        var ended = 0
        for try await event in await client.standby(oneBatch: true) {
            switch event {
            case .notice(let notice): counters.append(notice.counter)
            case .page: pages += 1
            case .scanEnded: ended += 1
            default: break
            }
        }
        await client.waitUntilIdle()
        #expect(counters == [7])
        #expect(fake.pendingNoticeCount == 2)
        #expect(pages == 2 && ended == 1)
        #expect(fake.controlCommands == [0x11, 0x30, 0x12])
        #expect(fake.profileWrites.isEmpty)
        #expect(!fake.isMobileRegistered)
    }

    /// Another host connected (`e0`) or pairing (`e1`), a Scan-button client (`c0`), or the panel's user list open
    /// (`d0`): standing by, in either mode, reports `.waitingForPanel` once and keeps checking, and never registers.
    @Test(arguments: [UInt8(0xC0), 0xE0, 0xE1, 0xD0])
    func busyPanelNeverRegisters(_ state: UInt8) async throws {
        var status = FakeIX1500.status(chosen: Array(repeating: 0, count: 8))
        status[16] = state
        let fake = FakeIX1500(status: status, profileList: nil)
        var configuration = IX1500Scanner.Configuration(identity: .generate(name: "Desk", colorID: 4), profiles: [])
        configuration.retryInterval = .milliseconds(10)
        var buttonConfiguration = configuration
        buttonConfiguration.mode = .scanButton
        for scanner in [IX1500Scanner(transport: fake, configuration: buttonConfiguration),
                        IX1500Scanner(transport: fake, configuration: configuration)] {
            let before = fake.cdbOpcodes.count
            var waits = 0
            let task = Task {
                for try await event in await scanner.standby() { if case .waitingForPanel = event { waits += 1 } }
                return waits
            }
            // Several checks of the panel, 10 ms apart, before giving up.
            try #require(await eventually { fake.cdbOpcodes.count - before >= 6 })
            task.cancel()
            #expect(try await task.value == 1)
            await scanner.waitUntilIdle()
        }
        #expect(fake.controlCommands.isEmpty)
    }

    /// The typed error names the state the panel showed.
    @Test(arguments: [UInt8(0xC0), 0xE0, 0xE1, 0xD0])
    func aScanOnABusyPanelThrowsItsState(_ state: UInt8) async {
        var status = FakeIX1500.status(chosen: Array(repeating: 0, count: 8))
        status[16] = state
        let fake = FakeIX1500(status: status, profileList: nil)
        await #expect(throws: ScannerError.panelBusy(SSNR.PanelState(status: status))) {
            try await IX1500Scanner(transport: fake).scan { _ in }
        }
        #expect(fake.controlCommands.isEmpty)
    }

    @Test func cancellationAfterRegisterReleasesBeforeReacquisition() async throws {
        let fake = FakeIX1500(status: FakeIX1500.status(chosen: Array(repeating: 0, count: 8)), profileList: nil)
        fake.onRegister = { try await Task.sleep(for: .milliseconds(300)) }
        let scanner = client(fake)
        let task = Task { for try await _ in await scanner.standby() {} }
        try #require(await eventually { fake.isMobileRegistered })
        task.cancel()
        _ = await task.result
        await scanner.waitUntilIdle()
        #expect(fake.controlCommands == [0x11, 0x12])
        #expect(!fake.isMobileRegistered)
        for try await event in await scanner.standby() { if case .connected = event { break } }
        await scanner.waitUntilIdle()
        #expect(fake.controlCommands == [0x11, 0x12, 0x11, 0x30, 0x12])
    }
}

extension IX1500ScanButtonTests {
    @Test func repeatedPressAfterAnotherNoticeIsIgnored() async throws {
        var other = Self.scanNotice(counter: 2)
        other[11] = 0x30
        let press = Self.scanNotice(counter: 1)
        let fake = FakeIX1500(status: FakeIX1500.status(chosen: Array(repeating: 0, count: 8)), profileList: nil,
                              notices: [press, other, press, Self.scanNotice(counter: 3)], sheets: 1)
        let scanner = client(fake)
        var counters: [UInt8] = []
        for try await event in await scanner.standby() {
            if case .notice(let notice) = event { counters.append(notice.counter) }
            if counters.last == 3 { break }
        }
        await scanner.waitUntilIdle()
        #expect(counters == [1, 2, 3])
    }
}

extension IX1500ScanButtonTests {
    @Test func delayedPressAfterTakeoverCannotFeedOrReleaseAnotherHost() async throws {
        let fake = FakeIX1500(status: FakeIX1500.status(chosen: Array(repeating: 0, count: 8)), profileList: nil,
                              notices: [Self.scanNotice(counter: 9)], sheets: 1)
        fake.loseReservationOnNotice()
        let scanner = client(fake)
        await #expect(throws: ScannerError.unexpectedReply("Mobile panel reservation lost")) {
            for try await _ in await scanner.standby(oneBatch: true) {}
        }
        await scanner.waitUntilIdle()
        #expect(fake.sheetsFed == 0)
        #expect(!fake.cdbOpcodes.contains(0xD5))
        #expect(fake.controlCommands == [0x11, 0x30])
    }
}
