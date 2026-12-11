import Foundation
import Testing
import ScanSnipProtocol
import ScanSnipScanner
@testable import ScanSnipUSB

@Suite struct USBScannerTests {
    /// Waits for a sheet the simulator is about to load are `patience`; a scan of an empty feeder passes
    /// `firstSheetTimeout: emptyFeederWait`. The wait after the last sheet runs out, so it is `endOfScanWait`.
    private func configuration(firstSheetTimeout: Duration = patience) -> USBScanner.Configuration {
        var configuration = USBScanner.Configuration(resolution: 150)
        configuration.firstSheetTimeout = firstSheetTimeout
        configuration.nextSheetTimeout = endOfScanWait
        configuration.pollInterval = .milliseconds(1)
        return configuration
    }

    private func pages(_ scanner: USBScanner) async throws -> [USBScanner.Page] {
        var pages: [USBScanner.Page] = []
        for try await page in await scanner.scan() { pages.append(page) }
        return pages
    }

    @Test func scansASheetUpright() async throws {
        // 70 lines: one full read of 68 lines, then a padded last read with end of medium.
        let device = SimulatedUSBScanner(sheets: [70])
        let pages = try await pages(USBScanner(channel: device, configuration: configuration()))
        #expect(pages.count == 1)
        let page = try #require(pages.first)
        #expect(page.width == 1274 && page.height == 70 && page.resolution == 150 && page.format == .rgb8)
        #expect(Array(page.data) == (await device.uprightPages)[0])
    }

    @Test func grayAndBlackAndWhitePagesComeFromTheScannersGray() async throws {
        var gray = configuration()
        gray.colorMode = .gray
        let grayDevice = SimulatedUSBScanner(sheets: [4])
        let grayPage = try #require(try await pages(USBScanner(channel: grayDevice, configuration: gray)).first)
        #expect(await grayDevice.composition == 2)
        #expect(grayPage.format == .gray8 && grayPage.width == 1274 && grayPage.data.count == 1274 * 4)
        #expect(Array(grayPage.data) == (await grayDevice.uprightPages)[0])

        var blackAndWhite = configuration()
        blackAndWhite.colorMode = .blackAndWhite(threshold: 100)
        let device = SimulatedUSBScanner(sheets: [4])
        let page = try #require(try await pages(USBScanner(channel: device, configuration: blackAndWhite)).first)
        #expect(await device.composition == 2)
        #expect(page.format == .blackAndWhite1 && page.data.count == 160 * 4)
        #expect(Array(page.data) == PixelConversion.blackAndWhite(fromGray: (await device.uprightPages)[0], width: 1274,
                                                                   threshold: 100))
    }

    @Test func colourPagesStayColour() async throws {
        let device = SimulatedUSBScanner(sheets: [4])
        _ = try await pages(USBScanner(channel: device, configuration: configuration()))
        #expect(await device.composition == 5)
    }

    @Test func grayAndBlackAndWhitePagesCanBeMadeFromColour() async throws {
        var gray = configuration()
        gray.colorMode = .gray
        gray.grayFromScanner = false
        let grayDevice = SimulatedUSBScanner(sheets: [4])
        let grayPage = try #require(try await pages(USBScanner(channel: grayDevice, configuration: gray)).first)
        #expect(grayPage.format == .gray8 && grayPage.data.count == 1274 * 4)
        #expect(Array(grayPage.data) == PixelConversion.gray(fromRGB: (await grayDevice.uprightPages)[0]))

        var blackAndWhite = configuration()
        blackAndWhite.colorMode = .blackAndWhite(threshold: 100)
        blackAndWhite.grayFromScanner = false
        let device = SimulatedUSBScanner(sheets: [4])
        let page = try #require(try await pages(USBScanner(channel: device, configuration: blackAndWhite)).first)
        #expect(await device.composition == 5)
        // 1274 pixels need 160 bytes a line (159.25 rounded up).
        #expect(page.format == .blackAndWhite1 && page.data.count == 160 * 4)
        let expected = PixelConversion.blackAndWhite(fromGray: PixelConversion.gray(fromRGB: (await device.uprightPages)[0]),
                                                     width: 1274, threshold: 100)
        #expect(Array(page.data) == expected)
    }

    @Test func runsTheSetupBeforeFeedingAndEndsTheJob() async throws {
        let device = SimulatedUSBScanner(sheets: [10])
        _ = try await pages(USBScanner(channel: device, configuration: configuration()))
        let opcodes = await device.opcodes
        // After the sheet is loaded: feeder, pre-read, four MODE SELECTs, SET WINDOW, gamma, lamp, feed, SCAN.
        let feed = try #require(opcodes.firstIndex(of: 0x31))
        #expect(Array(opcodes[(feed - 9)...feed]) == [0xF1, 0x1D, 0x15, 0x15, 0x15, 0x15, 0x24, 0x2A, 0xF1, 0x31])
        #expect(opcodes[feed + 1] == 0x1B)
        // The end: another feed (no paper, 3/80/03), its sense, and MODE SELECT clearing the buffer.
        #expect(Array(opcodes.suffix(3)) == [0x31, 0x03, 0x15])
    }

    @Test func scansSeveralSheets() async throws {
        let device = SimulatedUSBScanner(sheets: [5, 8])
        // The second sheet loads after a few polls, however long they take, so the wait for it is `patience`; the
        // scan is stopped once both pages are in, not left to run out the wait.
        var configuration = configuration()
        configuration.nextSheetTimeout = patience
        let scanner = USBScanner(channel: device, configuration: configuration)
        var pages: [USBScanner.Page] = []
        for try await page in await scanner.scan() {
            pages.append(page)
            if pages.count == 2 { await scanner.stopAfterCurrentSheet() }
        }
        #expect(pages.map(\.index) == [0, 1])
        #expect(pages.map(\.height) == [5, 8])
    }

    @Test func cloudWaitingIsEndedBeforeScanning() async throws {
        let device = SimulatedUSBScanner(sheets: [10])
        await device.setCloudMode(true)
        let progress = ProgressLog()
        var configuration = configuration()
        configuration.onProgress = { progress.append($0) }
        let pages = try await pages(USBScanner(channel: device, configuration: configuration))
        #expect(pages.count == 1)
        // As ScanSnap Home sends it, before the setup's own commands: END WAITING SCAN, then MODE SELECT page 2C
        // four times, the byte after the page header 5, 0, 1 and 6.
        let ending: [[UInt8]] = [Array("END WAITING SCAN".utf8)] + [5, 0, 1, 6].map { [0, 0, 0, 0, 0x2C, 6, $0, 0, 0, 0, 0, 0] }
        #expect(Array(await device.dataOut.prefix(5)) == ending)
        // The scan's own setup and end, then page 2C with 7 to put the scanner back to waiting, as Home does on
        // quitting.
        let resume: [UInt8] = [0, 0, 0, 0, 0x2C, 6, 7, 0, 0, 0, 0, 0]
        let rest = await device.dataOut.dropFirst(5)
        #expect(rest.last == resume)
        #expect(rest.dropLast().allSatisfy { $0 != ending[0] && $0.count > 4 && $0[4] != 0x2C })
        #expect(await device.opcodes.last == 0x15)
        #expect(await device.cloudMode)
        #expect(progress.events.contains(.endedCloudWaiting))
        #expect(progress.events.last == .resumedCloudWaiting)
    }

    @Test func theCloudWaitCanBeLeftEnded() async throws {
        let device = SimulatedUSBScanner(sheets: [10])
        await device.setCloudMode(true)
        var configuration = configuration()
        configuration.resumesCloudWaiting = false
        _ = try await pages(USBScanner(channel: device, configuration: configuration))
        #expect(await device.dataOut.allSatisfy { $0.count < 7 || $0[4] != 0x2C || $0[6] != 7 })
        #expect(await !device.cloudMode)
    }

    @Test func noCloudWaitingSendsNothingExtra() async throws {
        let device = SimulatedUSBScanner(sheets: [10])
        _ = try await pages(USBScanner(channel: device, configuration: configuration()))
        #expect(await device.dataOut.allSatisfy { $0 != Array("END WAITING SCAN".utf8) && $0[4] != 0x2C })
    }

    @Test func cloudModeThatStaysOnIsReportedAndTheScannerHalted() async throws {
        let device = SimulatedUSBScanner(sheets: [10])
        await device.setCloudMode(true, canEnd: false)
        await #expect {
            _ = try await pages(USBScanner(channel: device, configuration: configuration()))
        } throws: { error in
            guard case ScannerError.paper(let sense) = error else { return false }
            return sense.paperProblem == .heldByCloudOrMobile
        }
        // Halt (31 04) and cancel (F1 04), then MODE SELECT ending the job, then page 2C with 7: the wait was
        // ended (if not for long), so it is resumed after a failed scan too.
        #expect(Array(await device.opcodes.suffix(4)) == [0x31, 0xF1, 0x15, 0x15])
        #expect(await device.dataOut.last == [0, 0, 0, 0, 0x2C, 6, 7, 0, 0, 0, 0, 0])
    }

    @Test func aStopWhileWaitingWinsOverASheetLoadedInTheSamePoll() async throws {
        let device = SimulatedUSBScanner(sheets: [5])
        var configuration = configuration()
        configuration.nextSheetTimeout = patience  // the stop, not the timeout, has to end the wait
        let scanner = USBScanner(channel: device, configuration: configuration)
        var pages: [USBScanner.Page] = []
        for try await page in await scanner.scan() {
            pages.append(page)
            guard pages.count == 1 else { continue }
            // Hold the scanner's next poll for a sheet; ask for the stop and load a sheet before it is answered.
            await device.holdNextStatus()
            #expect(try await eventually { await device.isHoldingStatus })
            await scanner.stopAfterCurrentSheet()
            await device.loadSheet(lines: 8)
            await device.releaseStatus()
        }
        await scanner.waitUntilIdle()
        #expect(pages.map(\.height) == [5])
        // One SCAN, for the first sheet.
        #expect(await device.opcodes.filter { $0 == 0x1B }.count == 1)
    }

    @Test func anIX100StopLeavesALoadedSheetForTheNextScan() async throws {
        let device = SimulatedUSBScanner(sheets: [5])
        var configuration = configuration()
        configuration.nextSheetTimeout = patience  // the stop, not the timeout, has to end the wait
        let scanner = USBScanner(channel: device, configuration: configuration)
        var pages: [USBScanner.Page] = []
        for try await page in await scanner.scan() {
            pages.append(page)
            guard pages.count == 1 else { continue }
            // The stop is asked while the next poll is held, and a sheet is loaded before the scan ends.
            await device.holdNextStatus()
            #expect(try await eventually { await device.isHoldingStatus })
            await scanner.stopAfterCurrentSheet()
            await device.loadSheet(lines: 8)
            await device.releaseStatus()
        }
        await scanner.waitUntilIdle()
        #expect(pages.map(\.height) == [5])
        // After the first sheet's SCAN the job ended with halt and cancel, not the feed that would take the loaded
        // sheet in. The sheet is still loaded, and the next scan reads it.
        let commands = await device.commands
        let afterScan = commands[(commands.lastIndex(of: FujitsuUSB.Command.scan) ?? 0)...]
        #expect(!afterScan.contains(FujitsuUSB.Command.feed))
        #expect(afterScan.filter { $0 == FujitsuUSB.Command.halt || $0 == FujitsuUSB.Command.cancel }
                == [FujitsuUSB.Command.halt, FujitsuUSB.Command.cancel])
        #expect(await device.sheetsLeft == 1)
        let next = try await self.pages(USBScanner(channel: device, configuration: self.configuration()))
        #expect(next.map(\.height) == [8])
    }

    @Test func noSheetEndsWithAnError() async throws {
        let device = SimulatedUSBScanner(sheets: [])
        await #expect(throws: ScannerError.noSheet) {
            _ = try await pages(USBScanner(channel: device, configuration: configuration(firstSheetTimeout: emptyFeederWait)))
        }
        // Nothing was set up, so nothing is halted: TEST UNIT READY, INQUIRY (for the model), hardware status.
        #expect(await device.opcodes.allSatisfy { $0 == 0x00 || $0 == 0x12 || $0 == 0xC2 })
    }

    @Test func aMissedFirstTransferIsRetried() async throws {
        let device = SimulatedUSBScanner(sheets: [3], failuresBeforeAnswering: 1)
        let pages = try await pages(USBScanner(channel: device, configuration: configuration()))
        #expect(pages.count == 1)
    }

    @Test func readInfo() async throws {
        let info = try await USBScanner(channel: SimulatedUSBScanner(sheets: []), configuration: configuration()).readInfo()
        #expect(info.hardwareStatus.count == 0x20)
        #expect(!info.isWaitingToScan)
        let limits = try #require(info.limits)
        #expect(limits.resolutions == 50...600 && limits.supportsGray && !limits.hasDuplex)
        let device = SimulatedUSBScanner(sheets: [])
        await device.setCloudMode(true)
        #expect(try await USBScanner(channel: device, configuration: configuration()).readInfo().isWaitingToScan)
    }

    /// The iX500 and iX1500 are asked `READ COUNT` (16 bytes, as ScanSnap Home sends it) and give their page counts;
    /// other models, and a scanner not yet known, are not asked.
    @Test(arguments: [(ScanSnapModel.iX500, true), (.iX1500, true), (.iX100, false), (nil, false)])
    func readInfoReadsThePageCountOnlyWhereHomeDoes(model: ScanSnapModel?, asked: Bool) async throws {
        let device = SimulatedUSBScanner(sheets: [])
        var configuration = configuration()
        configuration.model = model
        let info = try await USBScanner(channel: device, configuration: configuration).readInfo()
        let request = Array("READ COUNT      ".utf8)
        #expect(await device.dataOut.contains(request) == asked)
        #expect(info.pageCount == (asked ? FujitsuUSB.PageCount(data: SimulatedUSBScanner.pageCountReply) : nil))
        #expect(info.pageCount?.total == (asked ? 3419 : nil))
    }
}

/// Progress events collected from the scanner's actor.
final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [USBScanner.Progress] = []

    func append(_ event: USBScanner.Progress) { lock.withLock { stored.append(event) } }
    var events: [USBScanner.Progress] { lock.withLock { stored } }
}
