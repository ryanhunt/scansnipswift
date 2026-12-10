import Foundation
import Testing
import ScanSnipProtocol
import ScanSnipScanner
@testable import ScanSnipUSB

/// The S1500 sequence against `SimulatedS1500`; its bytes are checked in `FujitsuUSBS1500Tests`. Not checked on
/// hardware.
@Suite struct S1500USBScannerTests {
    private func configuration(_ resolution: Int = 150, model: ScanSnapModel? = nil,
                               firstSheetTimeout: Duration = patience) -> USBScanner.Configuration {
        var configuration = USBScanner.Configuration(resolution: resolution)
        configuration.model = model
        configuration.firstSheetTimeout = firstSheetTimeout
        configuration.nextSheetTimeout = endOfScanWait
        configuration.pollInterval = .milliseconds(1)
        return configuration
    }

    private func pages(_ device: SimulatedS1500,
                       _ configuration: USBScanner.Configuration) async throws -> [USBScanner.Page] {
        var pages: [USBScanner.Page] = []
        for try await page in await USBScanner(channel: device, configuration: configuration).scan() {
            pages.append(page)
        }
        return pages
    }

    /// 1274 pixels at 150 dpi (8.5 in, even), as `FujitsuUSB.Window`.
    private let width = 1274

    @Test func eachSideOfEachSheetIsARawRGBPage() async throws {
        let device = SimulatedS1500(sheets: [.init(30), .init(12)])
        let pages = try await pages(device, configuration())
        #expect(pages.map(\.index) == [0, 1, 2, 3])
        #expect(pages.map(\.sheet) == [0, 0, 1, 1])
        #expect(pages.map(\.side) == [.front, .back, .front, .back])
        #expect(pages.map(\.height) == [30, 30, 12, 12])
        #expect(pages.allSatisfy { $0.format == .rgb8 && $0.width == width && $0.resolution == 150 })
        // Samples inverted back, R G B per pixel.
        #expect([UInt8](pages[0].data) == (0..<(width * 30)).flatMap { _ in SimulatedS1500.frontRGB })
        #expect([UInt8](pages[3].data) == (0..<(width * 12)).flatMap { _ in SimulatedS1500.backRGB })
    }

    /// The order of the transcript `s1500-duplex-color-300-autocrop`, around this package's waits for paper.
    @Test func theSequenceFollowsScansTranscript() async throws {
        let device = SimulatedS1500(sheets: [.init(10), .init(10)])
        _ = try await pages(device, configuration(300))
        let window = FujitsuUSB.Window(resolution: 300)
        let setWindow = FujitsuUSB.S1500.windowData(window, sides: [.front, .back])
        // Mode pages, the window and the gamma once, then the end page.
        #expect(await device.dataOut == FujitsuUSB.S1500.modePages + [setWindow, FujitsuUSB.S1500.gamma,
                                                                     FujitsuUSB.Window.endPage])
        let cdbs = await device.cdbs
        let setup = try #require(cdbs.firstIndex(of: FujitsuUSB.Command.selectFeeder))
        // Feeder, four pages, SET WINDOW, gamma, lamp, feed, not ready then ready, SCAN, both pixel sizes, then the
        // front's read control and read, the back's, and reads in turns.
        let bytes = 30600
        let expected: [[UInt8]] = [FujitsuUSB.Command.selectFeeder]
            + Array(repeating: FujitsuUSB.Command.modeSelect(length: 12), count: 2)
            + [FujitsuUSB.Command.modeSelect(length: 14), FujitsuUSB.Command.modeSelect(length: 12),
               FujitsuUSB.Command.setWindow(length: 0x88), FujitsuUSB.Command.sendGamma(length: 0x040A),
               FujitsuUSB.Command.lampOn, FujitsuUSB.Command.feed, FujitsuUSB.Command.testUnitReady,
               FujitsuUSB.Command.requestSense, FujitsuUSB.Command.testUnitReady,
               FujitsuUSB.S1500.scan([.front, .back]).cdb,
               FujitsuUSB.S1500.readPixelSize(side: .front), FujitsuUSB.S1500.readPixelSize(side: .back),
               FujitsuUSB.S1500.readImageControl(side: .front, length: bytes),
               FujitsuUSB.Command.readImage(side: .front, length: bytes),
               FujitsuUSB.S1500.readImageControl(side: .back, length: bytes),
               FujitsuUSB.Command.readImage(side: .back, length: bytes),
               FujitsuUSB.Command.readImage(side: .front, length: bytes),
               FujitsuUSB.Command.readImage(side: .back, length: bytes),
               // 10 lines of 7650 bytes: 4, 4, then the 2 left.
               FujitsuUSB.Command.readImage(side: .front, length: 15300),
               FujitsuUSB.Command.readImage(side: .back, length: 15300)]
        #expect(Array(cdbs[setup..<(setup + expected.count)]) == expected)
        // The second sheet: no setup again, and the read control again for each side.
        #expect(cdbs.filter { $0 == FujitsuUSB.Command.selectFeeder }.count == 1)
        #expect(cdbs.filter { $0[0] == 0xF1 && $0[1] == 0x10 }.count == 4)
        // The end: a feed with the feeder empty (3/80/03), its sense, the end page; no halt or cancel.
        #expect(Array(cdbs.suffix(3)) == [FujitsuUSB.Command.feed, FujitsuUSB.Command.requestSense,
                                         FujitsuUSB.Command.modeSelect(length: 12)])
        #expect(!cdbs.contains(FujitsuUSB.Command.halt) && !cdbs.contains(FujitsuUSB.Command.cancel))
        // Every hardware status asks for the 12 bytes these models send.
        #expect(await device.statusLengths.allSatisfy { $0 == 12 })
        #expect(cdbs.filter { $0[0] == 0xC2 }.allSatisfy { $0 == FujitsuUSB.S1500.hardwareStatus })
    }

    @Test func theModelComesFromInquiry() async throws {
        let device = SimulatedS1500(sheets: [.init(4)])
        var configuration = configuration()
        let lock = NSLock()
        nonisolated(unsafe) var untested: [ScanSnapModel] = []
        configuration.onProgress = { progress in
            if case .untestedModel(let model) = progress { lock.lock(); untested.append(model); lock.unlock() }
        }
        let pages = try await pages(device, configuration)
        #expect(pages.count == 2 && pages.allSatisfy { $0.format == .rgb8 })
        #expect(lock.withLock { untested } == [.s1500])
    }

    @Test func frontOnlyAsksForOneWindow() async throws {
        let device = SimulatedS1500(sheets: [.init(6), .init(6)])
        var configuration = configuration()
        configuration.includeBacks = false
        let pages = try await pages(device, configuration)
        #expect(pages.map(\.side) == [.front, .front] && pages.map(\.sheet) == [0, 1] && pages.map(\.index) == [0, 1])
        let window = try #require(await device.windows.first)
        #expect(window.count == 8 + 64 && window[8] == 0)
        let cdbs = await device.cdbs
        #expect(cdbs.contains(FujitsuUSB.S1500.scan([.front]).cdb))
        #expect(!cdbs.contains(FujitsuUSB.S1500.readPixelSize(side: .back)))
        #expect(!cdbs.contains { $0[0] == 0x28 && $0[5] == 0x80 })
    }

    @Test func grayComesFromTheScanner() async throws {
        let device = SimulatedS1500(sheets: [.init(5)])
        var configuration = configuration()
        configuration.colorMode = .gray
        let pages = try await pages(device, configuration)
        #expect(pages.map(\.format) == [.gray8, .gray8])
        #expect(pages.allSatisfy { $0.data.count == width * 5 })
        // The simulator's grey of (10, 20, 30): (2990 + 11740 + 3420) / 1000 = 18.
        #expect(Set(pages[0].data) == [18])
        let window = try #require(await device.windows.first)
        #expect(window[8 + 0x19] == 2)
    }

    @Test func blackAndWhiteFromColorWhenAsked() async throws {
        let device = SimulatedS1500(sheets: [.init(4)])
        var configuration = configuration()
        configuration.colorMode = .blackAndWhite(threshold: 128)
        configuration.grayFromScanner = false
        let pages = try await pages(device, configuration)
        #expect(pages.map(\.format) == [.blackAndWhite1, .blackAndWhite1])
        let window = try #require(await device.windows.first)
        #expect(window[8 + 0x19] == 5)
    }

    /// Automatic page length: the pixel size names more lines than the sheet had; the side ends with end of medium.
    @Test func aSideThatEndsEarlyHasItsRealLength() async throws {
        let device = SimulatedS1500(sheets: [.init(40, realLines: 9)])
        let pages = try await pages(device, configuration())
        #expect(pages.map(\.height) == [9, 9])
        #expect([UInt8](pages[0].data) == (0..<(width * 9)).flatMap { _ in SimulatedS1500.frontRGB })
    }

    /// The S510 as Scan's profile drives it: the colour layouts tried in turn until one is taken (here the third,
    /// planes); the buffering page refused and the scan going on.
    @Test func anS510FindsItsColorLayout() async throws {
        let device = SimulatedS1500(sheets: [.init(3)], product: "ScanSnap S510", acceptedOrders: [[0, 0]],
                                    refusesBufferingPage: true)
        let scanner = USBScanner(channel: device, configuration: configuration())
        var pages: [USBScanner.Page] = []
        for try await page in await scanner.scan() { pages.append(page) }
        #expect(pages.count == 2)
        #expect([UInt8](pages[1].data) == (0..<(width * 3)).flatMap { _ in SimulatedS1500.backRGB })
        #expect(await device.windows.map { [$0[8 + 0x2A], $0[8 + 0x2B]] } == [[1, 0], [1, 5], [0, 0]])
    }

    @Test func anEmptyFeederFeedsNothing() async throws {
        let device = SimulatedS1500(sheets: [])
        await #expect(throws: ScannerError.self) {
            _ = try await pages(device, configuration(firstSheetTimeout: emptyFeederWait))
        }
        let cdbs = await device.cdbs
        #expect(!cdbs.contains(FujitsuUSB.Command.feed) && !cdbs.contains(FujitsuUSB.Command.lampOn))
    }
}
