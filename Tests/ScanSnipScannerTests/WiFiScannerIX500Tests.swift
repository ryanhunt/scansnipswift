import Foundation
import Testing
import ScanSnipProtocol
@testable import ScanSnipScanner
@testable import ScanSnipTesting

/// The iX500's Wi-Fi job against `SimulatedScanner` in its iX500 mode, which follows ScanSnack's notes (not yet
/// checked on hardware).
@Suite struct WiFiScannerIX500Tests {
    private let front1: [UInt8] = [0xFF, 0xD8, 1, 1, 0xFF, 0xD9]
    private let back1: [UInt8] = [0xFF, 0xD8, 2, 2, 2, 0xFF, 0xD9]
    private let front2: [UInt8] = [0xFF, 0xD8, 3, 0xFF, 0xD9]
    private let back2: [UInt8] = [0xFF, 0xD8, 4, 4, 4, 4, 0xFF, 0xD9]

    private func iX500(_ sheets: [(front: [UInt8], back: [UInt8])]) async -> SimulatedScanner {
        let scanner = SimulatedScanner()
        await scanner.setModel("ScanSnap iX500")
        await scanner.setDuplexSheets(sheets)
        return scanner
    }

    /// Generous waits, as in `WiFiScannerTests`; an empty feeder passes `emptyFeederWait`. The simulator shows every
    /// sheet at the first poll, so a sheet is never missed and the wait after the last, which has to run out to end
    /// a scan, is `endOfScanWait`.
    private func client(_ scanner: SimulatedScanner,
                        firstSheetTimeout: Duration = patience) async throws -> WiFiScanner {
        let transport = SimulatedTransport(scanner: scanner)
        let found = try await ScannerDiscovery.find(using: transport, timeout: patience, interval: .milliseconds(50))
        var configuration = WiFiScanner.Configuration(clientMAC: [0x02, 0x11, 0x22, 0x33, 0x44, 0x55])
        configuration.commandTimeout = .seconds(3)
        configuration.readTimeout = .seconds(3)
        configuration.firstSheetTimeout = firstSheetTimeout
        configuration.nextSheetTimeout = endOfScanWait
        configuration.pollInterval = .milliseconds(5)
        configuration.heartbeatInterval = .milliseconds(20)
        return WiFiScanner(transport: transport, scanner: found, configuration: configuration)
    }

    private func collect(_ stream: AsyncThrowingStream<WiFiScanner.Page, Error>) async throws -> [WiFiScanner.Page] {
        var pages: [WiFiScanner.Page] = []
        for try await page in stream { pages.append(page) }
        return pages
    }

    /// The iX500 picks the next sheet while it reads one, so the last sheet can leave the feeder sensor before the
    /// sheet before it is read (iX500 over Wi-Fi, 2026-12-04: the job ended with the third sheet left half picked).
    @Test func aSheetAlreadyPickedIsStillScanned() async throws {
        let scanner = await iX500([(front1, back1), (front2, back2)])
        await scanner.setSheetsPickedAhead(1)
        let client = try await client(scanner)
        let pages = try await collect(await client.scan(VENS.ScanParameters(resolution: 300)))
        await client.waitUntilIdle()
        #expect(pages.map { [UInt8]($0.data) } == [front1, back1, front2, back2])
        #expect(await scanner.duplexReads == ["F0", "B1", "F2", "B3"])
    }

    @Test func oneButtonBatchKeepsSheetsPickedBetweenPolls() async throws {
        let scanner = await iX500([(front1, back1), (front2, back2), (front1, back2)])
        await scanner.pickRemainingAfterStatus()
        let client = try await client(scanner)
        var pages: [WiFiScanner.Page] = []
        var ends = 0
        for try await event in await client.standby(scanOnButton: .iX500(.init(resolution: 300)),
                                                    noticePort: 0, oneBatch: true) {
            switch event {
            case .listening: await scanner.sendNotice(1)
            case .page(let page): pages.append(page)
            case .scanEnded(let error):
                #expect(error == nil)
                ends += 1
            default: break
            }
        }
        await client.waitUntilIdle()
        #expect(ends == 1)
        #expect(pages.map(\.sheet) == [0, 0, 1, 1, 2, 2])
        #expect(await scanner.duplexReads == ["F0", "B1", "F2", "B3", "F4", "B5"])
        #expect(await scanner.events.suffix(2) == ["D6", "release"])
    }

    @Test func bothSidesOfEachSheetComeInOneJob() async throws {
        let scanner = await iX500([(front1, back1), (front2, back2)])
        let client = try await client(scanner)
        let pages = try await collect(await client.scan(VENS.ScanParameters(resolution: 300)))
        await client.waitUntilIdle()
        #expect(pages.map { [UInt8]($0.data) } == [front1, back1, front2, back2])
        #expect(pages.map(\.side) == [.front, .back, .front, .back])
        #expect(pages.map(\.sheet) == [0, 0, 1, 1] && pages.map(\.index) == [0, 1, 2, 3])
        #expect(pages.allSatisfy { $0.format == .jpeg })
        // Image indexes count sides through the job: front 2n, back 2n + 1.
        #expect(await scanner.duplexReads == ["F0", "B1", "F2", "B3"])
        let events = await scanner.events
        // One job: D5, D8, the 32-byte window and 80-byte parameters, then a feed per sheet and one that finds
        // the feeder empty, image information after each sheet.
        #expect(events.filter { $0 == "D5" }.count == 1)
        let start = try #require(events.firstIndex(of: "D5"))
        #expect(Array(events[start...(start + 3)]) == ["D5", "D8", "E9(32)", "D4(80)"])
        #expect(events.filter { $0 == "E0" }.count == 3)
        #expect(events.contains("info#1") && events.contains("info#3"))
        // The end of the job goes on a new connection, never the job's own (which would not be answered), and
        // is answered there; then the release.
        #expect(await scanner.unansweredEndJobs == 0)
        #expect(Array(events.suffix(2)) == ["D6", "release"])
        #expect(await !scanner.jobOpen)
    }

    @Test func backsCanBeDropped() async throws {
        let scanner = await iX500([(front1, back1), (front2, back2)])
        let client = try await client(scanner)
        let pages = try await collect(await client.scan(VENS.ScanParameters(resolution: 150), includeBacks: false))
        #expect(pages.map { [UInt8]($0.data) } == [front1, front2] && pages.map(\.sheet) == [0, 1])
        // Both sides are still read.
        #expect(await scanner.duplexReads == ["F0", "B1", "F2", "B3"])
    }

    @Test func anEmptyFeederIsNoSheetAndOpensNoJob() async throws {
        let scanner = await iX500([])
        let client = try await client(scanner, firstSheetTimeout: emptyFeederWait)
        await #expect(throws: ScannerError.noSheet) {
            _ = try await collect(await client.scan(VENS.ScanParameters()))
        }
        await client.waitUntilIdle()
        #expect(await !scanner.events.contains("D5"))
        #expect(await scanner.events.last == "release")
    }

    @Test func eachModelGetsOnlyItsOwnSequence() async throws {
        let ix500 = try await client(await iX500([(front1, back1)]))
        await #expect(throws: ScannerError.unsupportedModel("ScanSnap iX500")) {
            _ = try await collect(await ix500.scan(VENS.IX100ScanParameters()))
        }
        let ix100 = try await client(SimulatedScanner(sheets: [front1]))
        await #expect(throws: ScannerError.unsupportedModel("ScanSnap iX100")) {
            _ = try await collect(await ix100.scan(VENS.ScanParameters()))
        }
    }

    @Test func aNewJobStartsBeforeTheImageIndexWraps() async throws {
        let sheets = (0...VENS.maximumSheetsPerJob).map { _ in (front: front1, back: back1) }
        let scanner = await iX500(sheets)
        let client = try await client(scanner)
        let pages = try await collect(await client.scan(VENS.ScanParameters()))
        await client.waitUntilIdle()
        #expect(pages.count == 2 * (VENS.maximumSheetsPerJob + 1))
        // 120 sheets in the first job (indexes up to 239), then the 121st starts again at 0 in a new one.
        let reads = await scanner.duplexReads
        #expect(reads[2 * VENS.maximumSheetsPerJob - 1] == "B239" && reads.suffix(2) == ["F0", "B1"])
        let events = await scanner.events
        #expect(events.filter { $0 == "D5" }.count == 2 && events.filter { $0 == "D6" }.count == 2)
        let unanswered = await scanner.unansweredEndJobs
        #expect(events.last == "release" && unanswered == 0)
    }

    @Test func aJobThatCannotBeEndedIsNotRestartedOrReleased() async throws {
        let sheets = (0...VENS.maximumSheetsPerJob).map { _ in (front: front1, back: back1) }
        let scanner = await iX500(sheets)
        await scanner.setFailEndJob(true)
        let client = try await client(scanner)
        await #expect(throws: ScannerError.commandFailed("EndJob", nil)) {
            _ = try await collect(await client.scan(VENS.ScanParameters()))
        }
        await client.waitUntilIdle()
        let events = await scanner.events
        #expect(events.filter { $0 == "D5" }.count == 1)
        // Released mid-job, the scanner would be stuck: it is left to lapse instead.
        let open = await scanner.jobOpen
        #expect(!events.contains("release") && open)
    }

    @Test func interruptedBackReadDoesNotDeliverHalfASheet() async throws {
        let scanner = await iX500([(front1, back1), (front2, back2)])
        let client = try await client(scanner)
        await scanner.setFailReadOfPage(1)
        do {
            for try await _ in await client.scan(VENS.ScanParameters()) {
                Issue.record("Delivered a page from an incomplete pair")
            }
            Issue.record("Expected a read failure")
        } catch {
            #expect(error as? ScannerError == .connectionClosed("closed by the scanner"))
        }
        await client.waitUntilIdle()
        #expect(await scanner.events.suffix(3) == ["28#1", "D6", "release"])
        #expect(await scanner.registeredMAC == nil)
        await scanner.setFailReadOfPage(nil)
        let retry = try await collect(client.scan(VENS.ScanParameters()))
        #expect(retry.map(\.data) == [Data(front2), Data(back2)])
        await client.waitUntilIdle()
    }

    @Test func stoppingAfterASheetEndsTheJobAndReleases() async throws {
        let scanner = await iX500([(front1, back1)])
        let client = try await client(scanner)
        var pages: [WiFiScanner.Page] = []
        for try await page in await client.scan(VENS.ScanParameters()) {
            pages.append(page)
            await client.stopAfterCurrentSheet()
            // More paper arrives only after the stop: it must not be fed.
            await scanner.setDuplexSheets([(front2, back2)])
        }
        await client.waitUntilIdle()
        #expect(pages.map(\.sheet) == [0, 0])
        #expect(await scanner.duplexReads == ["F0", "B1"])
        #expect(Array(await scanner.events.suffix(2)) == ["D6", "release"])
        #expect(await !scanner.jobOpen)
    }

    @Test func aJamEndsTheJobAndReleases() async throws {
        let scanner = await iX500([(front1, back1)])
        await scanner.setJamOnFeed(true)
        let client = try await client(scanner)
        await #expect {
            _ = try await collect(await client.scan(VENS.ScanParameters()))
        } throws: { error in
            guard case ScannerError.paper(let sense) = error else { return false }
            return sense.paperProblem == .jam
        }
        await client.waitUntilIdle()
        #expect(Array(await scanner.events.suffix(2)) == ["D6", "release"])
    }

    @Test func anUnsupportedResolutionIsAnErrorNotACrash() async throws {
        let scanner = await iX500([(front1, back1)])
        var parameters = VENS.ScanParameters()
        parameters.resolution = 400
        await #expect(throws: ScannerError.self) {
            _ = try await collect(await client(scanner).scan(parameters))
        }
        #expect(await scanner.events.isEmpty)
    }

    @Test func powerOffIsReadAndSetAsHomeDoes() async throws {
        let scanner = await iX500([])
        let wifi = try await client(scanner)
        #expect(try await wifi.readPowerOff().choice == .fourHours)
        let change = try await wifi.setPowerOff(.never)
        #expect(change.before.bytes == [0x10, 0x1E, 0, 0])
        #expect(change.after.bytes == [0xA0, 0x1E, 0, 0])
        #expect(await scanner.powerOff == [0xA0, 0x1E, 0, 0])
        #expect(await scanner.events == ["register", "status", "E6 read", "release",
                                         "register", "status", "E6 read", "E6 write", "E6 read", "release"])
    }

    @Test func infoIsReadFromAnIX500() async throws {
        let scanner = await iX500([])
        let info = try await client(scanner).readInfo()
        #expect(info.inquiry?.product == "ScanSnap iX500")
        #expect(info.counters?.pages == 206)
    }

    /// A baseline JPEG's start: start of image, then a start-of-frame segment with this height and width.
    private static func jpeg(width: Int, height: Int) -> [UInt8] {
        [0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x11, 0x08, UInt8(height >> 8), UInt8(height & 0xFF), UInt8(width >> 8),
         UInt8(width & 0xFF), 0x03, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1, 0xFF, 0xD9]
    }

    /// The information read after a 2768-line slip at 600 dpi, as the iX500 answered it (2026-12-12): the window is
    /// 0x1468 = 5224 wide and 0x2268 = 8808 long, the sheet 5224 by 0x0AD0 = 2768.
    private static let info600: [UInt8] = [0, 0, 0x14, 0x68, 0, 0, 0x22, 0x68, 0, 0, 0x14, 0x68, 0, 0, 0x0A, 0xD0,
                                           0, 0, 0x02, 0x58, 0x02, 0x58, 0, 0, 0x14, 0x68, 0, 0, 0x0A, 0xD4, 0, 0]

    /// At 600 dpi the JPEGs have the whole window's height; both sides are cut to the sheet's lines.
    @Test func aWindowLongJPEGIsCutToTheSheetsLines() async throws {
        let window = Self.jpeg(width: 5224, height: 8808)
        let scanner = await iX500([(window, window), (window, window)])
        await scanner.setDuplexImageInfo(Self.info600)
        let client = try await client(scanner)
        let pages = try await collect(await client.scan(VENS.ScanParameters(resolution: 600)))
        await client.waitUntilIdle()
        #expect(pages.count == 4)
        #expect(pages.allSatisfy { FujitsuUSB.jpegSize([UInt8]($0.data))! == (width: 5224, height: 2768) })
    }

    /// At 300 dpi the JPEG already has the sheet's height (1424 lines there): it comes as it was read.
    @Test func aJPEGAlreadyTheSheetsLengthIsLeftAlone() async throws {
        let sheet = Self.jpeg(width: 2608, height: 1424)
        let scanner = await iX500([(sheet, sheet)])
        await scanner.setDuplexImageInfo([0, 0, 0x0A, 0x30, 0, 0, 0x11, 0x30, 0, 0, 0x0A, 0x30, 0, 0, 0x05, 0x90]
                                         + [UInt8](repeating: 0, count: 16))
        let client = try await client(scanner)
        let pages = try await collect(await client.scan(VENS.ScanParameters(resolution: 300)))
        await client.waitUntilIdle()
        #expect(pages.map { [UInt8]($0.data) } == [sheet, sheet])
    }

    /// An information read of zeros (as the simulator gives by default) cuts nothing.
    @Test func noLinesInTheInformationCutsNothing() async throws {
        let window = Self.jpeg(width: 5224, height: 8808)
        let scanner = await iX500([(window, window)])
        let client = try await client(scanner)
        let pages = try await collect(await client.scan(VENS.ScanParameters(resolution: 600)))
        await client.waitUntilIdle()
        #expect(pages.map { [UInt8]($0.data) } == [window, window])
    }

    /// A long page at 600 dpi jammed the iX500 (2026-12-13): it is refused before anything is sent.
    @Test func aLongPageAt600DpiIsRefused() async throws {
        let scanner = await iX500([(front1, back1)])
        let client = try await client(scanner)
        await #expect(throws: ScannerError.self) {
            _ = try await collect(await client.scan(VENS.ScanParameters(resolution: 600, pageSize: .longPage)))
        }
        #expect(await scanner.events.isEmpty)
        // 300 dpi is not.
        let pages = try await collect(await client.scan(VENS.ScanParameters(resolution: 300, pageSize: .longPage)))
        #expect(pages.count == 2)
    }

    /// The iX500 is sent the cropping block at the automatic size, and as a long page below 600 dpi; Home's block
    /// otherwise (byte 5 is 1 for the cropping block, byte 9 `C8` against Home's `80`).
    @Test func theCroppingBlockGoesAtTheAutomaticSize() async throws {
        var sent: [(UInt8, UInt8)] = []
        let settings: [VENS.ScanParameters] = [
            .init(resolution: 300), .init(resolution: 300, cropsToPaper: false), .init(resolution: 150),
            .init(resolution: 600), .init(resolution: 300, pageSize: .a4), .init(resolution: 200),
            .init(resolution: 300, pageSize: .longPage),
        ]
        for parameters in settings {
            let scanner = await iX500([(front1, back1)])
            let client = try await client(scanner)
            _ = try await collect(await client.scan(parameters))
            await client.waitUntilIdle()
            let d4 = await scanner.lastParameters
            sent.append((d4[5], d4[9]))
        }
        // 300; 300 off; 150; 600; 300 A4; 200; 300 long (a long page at 600 dpi is refused, below)
        #expect(sent.map(\.0) == [1, 0, 1, 1, 0, 1, 1])
        #expect(sent.map(\.1) == [0xC8, 0x80, 0xC8, 0xC8, 0x80, 0xC8, 0xC8])
    }
}
