import Foundation
import Testing
import ScanSnipProtocol
import ScanSnipScanner
@testable import ScanSnipUSB

@Suite struct IX500USBScannerTests {
    /// The simulator shows a sheet as loaded at the first poll, so a sheet is never missed and only the wait that
    /// ends a scan has to run out (`endOfScanWait`); a scan of an empty feeder passes `firstSheetTimeout:
    /// emptyFeederWait`.
    private func configuration(_ resolution: Int = 150, firstSheetTimeout: Duration = patience) -> USBScanner.Configuration {
        var configuration = USBScanner.Configuration(resolution: resolution)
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

    @Test func eachSideOfEachSheetIsAJPEGPageWithTheSheetsHeight() async throws {
        let device = SimulatedIX500(sheets: [300, 120], noisy: true)
        let pages = try await pages(USBScanner(channel: device, configuration: configuration()))
        #expect(pages.map(\.index) == [0, 1, 2, 3])
        #expect(pages.map(\.sheet) == [0, 0, 1, 1])
        #expect(pages.map(\.side) == [.front, .back, .front, .back])
        #expect(pages.allSatisfy { $0.format == .jpeg && $0.width == 1304 && $0.resolution == 150 })
        #expect(pages.map(\.height) == [300, 300, 120, 120])
        // The scanner sent each JPEG with the window's length (2227 lines); the pages have the sheet's again, and
        // are otherwise byte for byte what it sent.
        let expected = await device.expectedJPEGs
        #expect(pages.map { [UInt8]($0.data) } == expected.flatMap { [$0[.front]!, $0[.back]!] })
        // A noisy 300-line side is several 64 KiB reads.
        #expect(expected[0][.front]!.count > 3 * 0x10000)
    }

    /// The order of Home's commands; their bytes are checked in `FujitsuUSBiX500Tests`. One difference: Home sends
    /// a gamma curve, this package a straight line.
    @Test func theSequenceFollowsHomes() async throws {
        let device = SimulatedIX500(sheets: [10, 10])
        var configuration = configuration()
        configuration.cropsToPaper = false  // Home's own pages; the cropping ones are tested below
        _ = try await pages(USBScanner(channel: device, configuration: configuration))
        let window = FujitsuUSB.DuplexJPEGWindow(resolution: 150)
        // Pre-read, six MODE SELECT pages, SET WINDOW, gamma and JPEG tables once; SET WINDOW again for the second
        // sheet; nothing after the end (no buffering page, unlike the iX100).
        let setup = [window.preReadData] + FujitsuUSB.DuplexJPEGWindow.modePages
            + [window.windowData, FujitsuUSB.Window.linearGamma, window.jpegTablesData, window.windowData]
        #expect(await device.dataOut == setup)
        let opcodes = await device.opcodes
        let firstFeed = try #require(opcodes.firstIndex(of: 0x31))
        #expect(Array(opcodes[(firstFeed - 11)...(firstFeed + 1)])
            == [0x1D, 0x00, 0x15, 0x15, 0x15, 0x15, 0x15, 0x15, 0x24, 0x2A, 0x2A, 0x31, 0x1B])
        // No feeder select or lamp (F1 00, F1 05), which Home does not send the iX500.
        #expect(!opcodes.contains(0xF1))
        let cdbs = await device.cdbs
        #expect(cdbs.contains(FujitsuUSB.Command.scanBothSides))
        #expect(cdbs.contains(FujitsuUSB.Command.readImage(side: .back, length: 0x10000)))
        // The end: a feed with the feeder empty (3/80/03) and its sense.
        #expect(Array(opcodes.suffix(2)) == [0x31, 0x03])
        #expect(cdbs.filter { $0 == FujitsuUSB.Command.feed }.count == 3)
    }

    @Test func backsCanBeDropped() async throws {
        let device = SimulatedIX500(sheets: [10, 10])
        var configuration = configuration()
        configuration.includeBacks = false
        let pages = try await pages(USBScanner(channel: device, configuration: configuration))
        #expect(pages.map(\.side) == [.front, .front] && pages.map(\.index) == [0, 1] && pages.map(\.sheet) == [0, 1])
    }

    @Test func grayAndBlackAndWhiteAreMadeFromTheJPEG() async throws {
        var gray = configuration()
        gray.colorMode = .gray
        let grayPages = try await pages(USBScanner(channel: SimulatedIX500(sheets: [8], frontGray: 200, backGray: 60),
                                                   configuration: gray))
        #expect(grayPages.map(\.format) == [.gray8, .gray8] && grayPages.allSatisfy { $0.data.count == 1304 * 8 })
        // JPEG keeps a uniform grey within a step or two.
        #expect(grayPages[0].data.allSatisfy { abs(Int($0) - 200) <= 2 }
            && grayPages[1].data.allSatisfy { abs(Int($0) - 60) <= 2 })

        var blackAndWhite = configuration()
        blackAndWhite.colorMode = .blackAndWhite(threshold: 128)
        let bits = try await pages(USBScanner(channel: SimulatedIX500(sheets: [8]), configuration: blackAndWhite))
        // 1304 pixels are 163 bytes a line: the light front all white (0), the dark back all black.
        #expect(bits.map(\.format) == [.blackAndWhite1, .blackAndWhite1] && bits.allSatisfy { $0.data.count == 163 * 8 })
        #expect(bits[0].data.allSatisfy { $0 == 0 } && bits[1].data.allSatisfy { $0 == 0xFF })
    }

    @Test func stoppingWithPaperLeftHaltsInsteadOfFeeding() async throws {
        let device = SimulatedIX500(sheets: [10, 10, 10])
        var configuration = configuration()
        configuration.maximumSheets = 1
        let pages = try await pages(USBScanner(channel: device, configuration: configuration))
        #expect(pages.count == 2)
        // One feed for the sheet, none to end the job (it would pull the next sheet in): halt, then cancel. On
        // hardware the halt threw out the sheet the scanner had started to pick, unscanned.
        let cdbs = await device.cdbs
        #expect(cdbs.filter { $0 == FujitsuUSB.Command.feed }.count == 1)
        #expect(Array(cdbs.suffix(2)) == [FujitsuUSB.Command.halt, FujitsuUSB.Command.cancel])
        #expect(!cdbs.contains(FujitsuUSB.Command.discharge))
        #expect(await device.ejected == 1)
        // No touch panel: no page 2C.
        #expect(await device.panelModes.isEmpty)
    }

    @Test func theModelCanBeGivenInsteadOfAsked() async throws {
        let device = SimulatedIX500(sheets: [10])
        var configuration = configuration()
        configuration.model = .iX500
        let pages = try await pages(USBScanner(channel: device, configuration: configuration))
        #expect(pages.count == 2)
        #expect(await !device.opcodes.contains(0x12))
    }

    @Test func aShortPageSizeIsAnError() async throws {
        let device = SimulatedIX500(sheets: [10])
        await device.setFaults(shortPageSize: true)
        await #expect(throws: ScannerError.commandFailed("READ page size", nil)) {
            _ = try await pages(USBScanner(channel: device, configuration: configuration()))
        }
        // Ended as after any error: halt, then cancel.
        #expect(Array(await device.cdbs.suffix(2)) == [FujitsuUSB.Command.halt, FujitsuUSB.Command.cancel])
    }

    @Test func readsThatNeverBringDataTimeOut() async throws {
        let device = SimulatedIX500(sheets: [10])
        await device.setFaults(emptyReads: true)
        var configuration = configuration()
        configuration.readTimeout = .milliseconds(200)  // a wait that has to run out: the reads never bring data
        await #expect(throws: ScannerError.timedOut("READ")) {
            _ = try await pages(USBScanner(channel: device, configuration: configuration))
        }
    }

    @Test func noSheetEndsWithAnError() async throws {
        await #expect(throws: ScannerError.noSheet) {
            _ = try await pages(USBScanner(channel: SimulatedIX500(sheets: []), configuration: configuration(firstSheetTimeout: emptyFeederWait)))
        }
    }
}

/// The iX1500 over USB scanned with the iX500's sequence unchanged (firmware AB00, 2026-12-06): both sides of each sheet,
/// in order, each cut to its sheet by the page size.
extension IX500USBScannerTests {
    @Test(arguments: [ScanSnapModel.iX1500, .iX1600, .iX500, .iX2500, .iX2400])
    func restartsDisplayedSheetNumberOnlyOnIX1500(_ model: ScanSnapModel) async throws {
        let device = SimulatedIX500(sheets: [20, 10], product: "ScanSnap " + model.name)
        var config = configuration()
        config.model = model
        let scanner = USBScanner(channel: device, configuration: config)
        _ = try await pages(scanner)
        let output = await device.dataOut
        let display: [UInt8] = [0, 0, 0, 0, 0x2F, 6, 1, 0, 0, 0, 0, 0]
        #expect(output.filter { $0 == display }.count == (model == .iX1500 ? 1 : 0))
        if model == .iX1500 { #expect(output.first == display) }
    }

    @Test func anIX1500FoundByInquiryTakesTheIX500sSequence() async throws {
        let device = SimulatedIX500(sheets: [300, 120], product: "ScanSnap iX1500", revision: "AB00")
        var configuration = USBScanner.Configuration(resolution: 150)
        configuration.firstSheetTimeout = patience   // the iX100's sequence would wait for a sheet it never sees
        configuration.nextSheetTimeout = endOfScanWait
        configuration.pollInterval = .milliseconds(1)
        var pages: [USBScanner.Page] = []
        for try await page in await USBScanner(channel: device, configuration: configuration).scan() { pages.append(page) }
        #expect(pages.map(\.side) == [.front, .back, .front, .back])
        #expect(pages.map(\.height) == [300, 300, 120, 120])
        #expect(pages.allSatisfy { $0.format == .jpeg && $0.width == 1304 })
        let expected = await device.expectedJPEGs
        #expect(pages.map { [UInt8]($0.data) } == expected.flatMap { [$0[.front]!, $0[.back]!] })
        #expect(await device.opcodes.contains(0x12))
    }

    @Test func anIX1500GivenAsTheModelTakesTheIX500sSequence() async throws {
        let device = SimulatedIX500(sheets: [10], product: "ScanSnap iX1500", revision: "AB00")
        var configuration = USBScanner.Configuration(resolution: 150)
        configuration.model = .iX1500
        configuration.firstSheetTimeout = patience
        configuration.nextSheetTimeout = endOfScanWait
        configuration.pollInterval = .milliseconds(1)
        var pages: [USBScanner.Page] = []
        for try await page in await USBScanner(channel: device, configuration: configuration).scan() { pages.append(page) }
        #expect(pages.map(\.side) == [.front, .back])
        #expect(await !device.opcodes.contains(0x12))
    }
}

/// The iX1500 (2026-12-09) and the iX500 (2026-12-13) crop each side to the paper over USB when page `3C` asks for it;
/// a model not checked is sent Home's pages.
extension IX500USBScannerTests {
    private func modePagesSent(product: String, model: ScanSnapModel?, crops: Bool? = nil) async throws -> [[UInt8]] {
        let device = SimulatedIX500(sheets: [10], product: product, revision: "AB00")
        var configuration = configuration()
        configuration.model = model
        if let crops { configuration.cropsToPaper = crops }
        _ = try await pages(USBScanner(channel: device, configuration: configuration))
        return await device.dataOut.filter { $0.count >= 6 && $0[0..<4] == [0, 0, 0, 0] && (0x34...0x3C).contains($0[4]) }
    }

    @Test func anIX1500CropsByDefault() async throws {
        #expect(USBScanner.Configuration().cropsToPaper)
        #expect(try await modePagesSent(product: "ScanSnap iX1500", model: .iX1500) == FujitsuUSB.DuplexJPEGWindow.croppingModePages)
        #expect(try await modePagesSent(product: "ScanSnap iX1500", model: nil) == FujitsuUSB.DuplexJPEGWindow.croppingModePages)
    }

    @Test func cropsToPaperOffSendsHomesPages() async throws {
        #expect(try await modePagesSent(product: "ScanSnap iX1500", model: .iX1500, crops: false)
            == FujitsuUSB.DuplexJPEGWindow.modePages)
    }

    @Test func anIX500CropsByDefaultToo() async throws {
        #expect(try await modePagesSent(product: "ScanSnap iX500", model: .iX500) == FujitsuUSB.DuplexJPEGWindow.croppingModePages)
        #expect(try await modePagesSent(product: "ScanSnap iX500", model: nil) == FujitsuUSB.DuplexJPEGWindow.croppingModePages)
        #expect(try await modePagesSent(product: "ScanSnap iX500", model: .iX500, crops: false)
            == FujitsuUSB.DuplexJPEGWindow.modePages)
    }

    @Test func anUncheckedModelIsSentHomesPages() async throws {
        #expect(try await modePagesSent(product: "ScanSnap iX500", model: .iX500EE) == FujitsuUSB.DuplexJPEGWindow.modePages)
    }
}

/// The iX1500 picks the next sheet while reading one, so its feeder reads empty with a sheet still to scan: on an iPad
/// (2026-12-06) the third of three sheets was pushed out unscanned by the feed that ended the job.
extension IX500USBScannerTests {
    private func iX1500Pages(showsPickedSheet: Bool) async throws -> ([USBScanner.Page], SimulatedIX500) {
        let device = SimulatedIX500(sheets: [30, 20, 10], product: "ScanSnap iX1500", revision: "AB00")
        await device.setPicking(nextSheet: true, showsPickedSheet: showsPickedSheet)
        let pages = try await pages(USBScanner(channel: device, configuration: configuration()))
        return (pages, device)
    }

    @Test func anIX1500SheetPickedEarlyIsScannedWhenItShows() async throws {
        let (pages, device) = try await iX1500Pages(showsPickedSheet: true)
        #expect(pages.map(\.height) == [30, 30, 20, 20, 10, 10])
        // Three sheets and the feed that ends the job, answered 3/80/03; nothing ejected.
        #expect(await device.cdbs.filter { $0 == FujitsuUSB.Command.feed }.count == 4)
        #expect(await device.ejected == 0)
    }

    /// The iX500 over USB with the crop page (2026-12-13, firmware 0U00): after the second of three sheets the status
    /// read `00 00 80 80` and the job ended with the third sheet pushed out unscanned, twice. Without the crop page all
    /// three came through.
    @Test func anIX500SheetPickedEarlyIsScanned() async throws {
        let device = SimulatedIX500(sheets: [30, 20, 10], product: "ScanSnap iX500", revision: "0U00")
        await device.setPicking(nextSheet: true, showsPickedSheet: true)
        let pages = try await pages(USBScanner(channel: device, configuration: configuration()))
        #expect(pages.map(\.height) == [30, 30, 20, 20, 10, 10])
        #expect(await device.ejected == 0)
        // The iX500's job still ends as Home's does: the one feed that answers 3/80/03, no feed beyond it.
        #expect(await device.cdbs.filter { $0 == FujitsuUSB.Command.feed }.count == 4)
    }

    @Test func anIX1500SheetPickedEarlyIsScannedByOneMoreFeed() async throws {
        let (pages, device) = try await iX1500Pages(showsPickedSheet: false)
        #expect(pages.map(\.height) == [30, 30, 20, 20, 10, 10])
        // The third sheet came with the feed after the wait; one more ended the job (3/80/03, then its sense), and the
        // end sent only a status read after it, no other feed.
        let opcodes = await device.opcodes
        #expect(await device.cdbs.filter { $0 == FujitsuUSB.Command.feed }.count == 4)
        #expect(Array(opcodes.suffix(3)) == [0x31, 0x03, 0xC2])
    }

    /// `maximumSheets` 1 on an iX1500 (firmware AB00, 2026-12-09): after the first sheet the status read `00 00 80 00`,
    /// the second sheet picked. Halt and cancel ejected it but dragged the third part-way in; load then discharge
    /// ejected that one and dragged in the fourth, and so on.
    private func iX1500StoppedAfterOneSheet(_ sheets: [Int]) async throws -> ([USBScanner.Page], SimulatedIX500) {
        let device = SimulatedIX500(sheets: sheets, product: "ScanSnap iX1500", revision: "AB00")
        await device.setPicking(nextSheet: true, showsPickedSheet: true)
        var configuration = configuration()
        configuration.maximumSheets = 1
        let pages = try await pages(USBScanner(channel: device, configuration: configuration))
        return (pages, device)
    }

    private static let loadAndDischarge = [FujitsuUSB.Command.hardwareStatus, FujitsuUSB.Command.feed,
                                           FujitsuUSB.Command.discharge]

    /// The iX1500's panel told the job is over (MODE SELECT page `2C` `05`), the last command of an early end.
    private static let jobEnded = FujitsuUSB.Command.modeSelect(length: FujitsuUSB.panelModePage(.jobEnded).count)

    /// The commands after the cancel that ends the job; none without a cancel.
    private func afterCancel(_ device: SimulatedIX500) async -> [[UInt8]] {
        let cdbs = await device.cdbs
        guard let cancel = cdbs.lastIndex(of: FujitsuUSB.Command.cancel) else { return [] }
        return Array(cdbs[(cancel + 1)...])
    }

    @Test func anIX1500StoppedEarlyEjectsEverySheetLeft() async throws {
        let (pages, device) = try await iX1500StoppedAfterOneSheet([30, 20, 10, 10, 10])
        #expect(pages.map(\.height) == [30, 30])
        // Halt and cancel eject the second; each load and discharge ejects one more; a status read finds none left.
        let cdbs = await device.cdbs
        #expect(cdbs.filter { $0 == FujitsuUSB.Command.halt }.count == 1)
        #expect(await afterCancel(device) == Array(repeating: Self.loadAndDischarge, count: 3).flatMap { $0 }
                + [FujitsuUSB.Command.hardwareStatus, Self.jobEnded])
        #expect(await !device.jammed)
        #expect(await device.ejected == 4)
        #expect(await device.sheetsLeft == 0)
        // Its panel otherwise stayed on the scanning screen (2026-12-10).
        #expect(await device.panelModes == [0x05])
    }

    @Test func anIX1500StoppedEarlyWithThreeSheets() async throws {
        let (pages, device) = try await iX1500StoppedAfterOneSheet([30, 20, 10])
        #expect(pages.count == 2)
        #expect(await afterCancel(device) == Self.loadAndDischarge + [FujitsuUSB.Command.hardwareStatus, Self.jobEnded])
        #expect(await !device.jammed)
        #expect(await device.sheetsLeft == 0)
    }

    @Test func anIX1500StoppedEarlyEjectsAPickedLastSheet() async throws {
        // The feeder reads empty with the second sheet picked: no feed to end the job, which would pull it through;
        // halt and cancel eject it with nothing behind it to drag in.
        let (pages, device) = try await iX1500StoppedAfterOneSheet([30, 20])
        #expect(pages.count == 2)
        #expect(await device.cdbs.filter { $0 == FujitsuUSB.Command.feed }.count == 1)
        #expect(await afterCancel(device) == [FujitsuUSB.Command.hardwareStatus, Self.jobEnded])
        #expect(await !device.jammed)
        #expect(await device.ejected == 1)
    }

    @Test(arguments: [ScanSnapModel.iX1500, .iX2400, .iX2500])
    func earlyPickingModelsCancelAndEjectAfterAnError(model: ScanSnapModel) async throws {
        let device = SimulatedIX500(sheets: [30, 20, 10], product: model.description, revision: "AB00")
        await device.setPicking(nextSheet: true, showsPickedSheet: true)
        await device.setFaults(shortPageSize: true)
        await #expect(throws: ScannerError.commandFailed("READ page size", nil)) {
            _ = try await pages(USBScanner(channel: device, configuration: configuration()))
        }
        let panel = model == .iX1500 ? [Self.jobEnded] : [[0x15, 0x10, 0, 0, 24, 0]]
        #expect(await afterCancel(device) == Self.loadAndDischarge + [FujitsuUSB.Command.hardwareStatus] + panel)
        #expect(await device.panelModes == (model == .iX1500 ? [0x05] : [0x04, 0x05]))
        #expect(await !device.jammed)
        #expect(await device.sheetsLeft == 0)
    }

    @Test func anIX1500WithNothingPickedSendsNoDischarge() async throws {
        let (pages, device) = try await iX1500StoppedAfterOneSheet([30])
        #expect(pages.count == 2)
        #expect(await !device.cdbs.contains(FujitsuUSB.Command.discharge))
        // A clean end: the last feed answered "no paper", and the panel left the scanning screen by itself.
        #expect(await device.panelModes.isEmpty)
    }
}

/// Models not yet checked on hardware are scanned with the sequence of the checked model they resemble, with a warning
/// reported once; setup writes and a touch panel's Scan button are refused on them.
extension IX500USBScannerTests {
    private final class Reports: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [USBScanner.Progress] = []
        func append(_ item: USBScanner.Progress) { lock.withLock { items.append(item) } }
        var all: [USBScanner.Progress] { lock.withLock { items } }
    }

    private func reporting(_ reports: Reports, model: ScanSnapModel? = nil) -> USBScanner.Configuration {
        var configuration = configuration()
        configuration.model = model
        configuration.onProgress = { reports.append($0) }
        return configuration
    }

    @Test(arguments: [ScanSnapModel.iX1600, .iX2400, .iX2500])
    func inquirySelectsDuplexJPEGAndWarnsOnce(model: ScanSnapModel) async throws {
        let device = SimulatedIX500(sheets: [300, 120], product: model.description, revision: "0A00")
        let reports = Reports()
        let scanner = USBScanner(channel: device, configuration: reporting(reports))
        let pages = try await pages(scanner)
        #expect(pages.map(\.side) == [.front, .back, .front, .back])
        #expect(pages.map(\.height) == [300, 300, 120, 120])
        #expect(reports.all.filter { $0 == .untestedModel(model) }.count == 1)
        // A second scan on the same scanner warns no more.
        _ = try? await self.pages(scanner)
        #expect(reports.all.filter { $0 == .untestedModel(model) }.count == 1)
    }

    @Test(arguments: [ScanSnapModel.iX2400, .iX2500])
    func ricohUsesExtendedWindowsAndNoPreReadOrJPEGTables(model: ScanSnapModel) async throws {
        let device = SimulatedIX500(sheets: [100], product: model.description, revision: "0V00")
        let result = try await pages(USBScanner(channel: device, configuration: configuration(150)))
        let outputs = await device.dataOut
        #expect(result.map(\.resolution) == [300, 300])
        #expect(outputs.first == [0, 0, 0, 0, 44, 18, 4] + [UInt8](repeating: 0, count: 17))
        #expect(outputs.last == [0, 0, 0, 0, 44, 18, 5] + [UInt8](repeating: 0, count: 17))
        #expect(await device.cdbs.contains([0xF1, 0, 0, 0, 1, 0, 0, 0, 0, 0]))
        #expect(!outputs.contains { $0.starts(with: "SET PRE READMODE".utf8) })
        #expect(!outputs.contains { $0.count == 138 })
        let block = try #require(outputs.first { $0.count == 200 })
        #expect(block[7] == 96 && block[8] == 0 && block[104] == 128)
        #expect(Array(block[10..<14]) == [1, 44, 1, 44])
        #expect(Array(block[22..<30]) == [0, 0, 0x28, 0x80, 0, 0, 0x44, 0x10])
        #expect(block[40] == 0x82 && block[41] == 4)
        #expect(Array(block[72..<76]) == [0xC1, 0x80, 1, 5])
        #expect(Array(block[86..<94]) == Array(block[22..<30]))
        #expect(Array(block[9..<104]) == Array(block[105..<200]))
        let gamma = try #require(outputs.first { $0.count == 266 })
        #expect(gamma[10] == 0 && gamma[11] == 12 && gamma[265] == 255)
    }

    @Test func ricohKeeps600DPIAndChangesTheFeedMode() async throws {
        let device = SimulatedIX500(sheets: [100], product: "ScanSnap iX2500", revision: "0V00")
        let result = try await pages(USBScanner(channel: device, configuration: configuration(600)))
        let outputs = await device.dataOut
        let block = try #require(outputs.first { $0.count == 200 })
        #expect(Array(block[10..<14]) == [2, 88, 2, 88])
        let mode = try #require(outputs.first { $0.count == 22 && $0[4] == 0x2B })
        #expect(Array(mode[6...8]) == [0x80, 0xC0, 0x80])
        #expect(result.map(\.resolution) == [600, 600])
    }

    @Test func aCheckedModelGivesNoWarning() async throws {
        let device = SimulatedIX500(sheets: [10], product: "ScanSnap iX1500", revision: "AB00")
        let reports = Reports()
        _ = try await pages(USBScanner(channel: device, configuration: reporting(reports)))
        #expect(!reports.all.contains { if case .untestedModel = $0 { true } else { false } })
    }

    @Test func anUnknownIX500VariantIsTakenForTheIX500EE() async throws {
        let device = SimulatedIX500(sheets: [10], product: "ScanSnap iX500EE", revision: "0U00")
        let reports = Reports()
        let pages = try await pages(USBScanner(channel: device, configuration: reporting(reports)))
        #expect(pages.map(\.side) == [.front, .back])
        #expect(reports.all.contains(.untestedModel(.iX500EE)))
    }

    @Test(arguments: [ScanSnapModel.iX1400, .iX2400, .iX2500])
    func setupWritesAreRefusedOnAnUntestedModel(model: ScanSnapModel) async throws {
        let device = SimulatedIX500(sheets: [])
        let scanner = USBScanner(channel: device, configuration: reporting(Reports(), model: model))
        await #expect(throws: ScannerError.self) { _ = try await scanner.rename(to: "Front-desk") }
        // Refused before the setup session starts: no SEND DIAGNOSTIC.
        #expect(await !device.opcodes.contains(0x1D))
    }

    @Test(arguments: [ScanSnapModel.iX1600, .iX2500])
    func aTouchPanelModelsScanButtonIsRefusedOverUSB(model: ScanSnapModel) async throws {
        let device = SimulatedIX500(sheets: [])
        let scanner = USBScanner(channel: device, configuration: reporting(Reports(), model: model))
        await #expect(throws: ScannerError.self) {
            for try await _ in await scanner.standby(scanOnButton: true) {}
        }
    }
}
