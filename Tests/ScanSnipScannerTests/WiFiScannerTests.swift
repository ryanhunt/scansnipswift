import Foundation
import Testing
import ScanSnipProtocol
@testable import ScanSnipScanner
@testable import ScanSnipTesting

private let mac: [UInt8] = [0x02, 0x11, 0x22, 0x33, 0x44, 0x55]
private let jpeg: [UInt8] = [0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9]
private let otherJPEG: [UInt8] = [0xFF, 0xD8, 4, 5, 6, 7, 0xFF, 0xD9]

/// Waits that end as soon as the simulator answers are generous (`patience`), so a loaded CI runner does not run
/// them out. The wait after the last sheet has to run out to end a scan, so it is short (`endOfScanWait`): fine for
/// one sheet, but a scan of several passes `nextSheetTimeout: patience` and is stopped by the test (`collect(_:of:)`).
/// A scan of an empty feeder passes `firstSheetTimeout: emptyFeederWait`.
private func configuration(password: String? = nil, firstSheetTimeout: Duration = patience,
                           nextSheetTimeout: Duration = endOfScanWait,
                           onProgress: (@Sendable (WiFiScanner.Progress) -> Void)? = nil) -> WiFiScanner.Configuration {
    var configuration = WiFiScanner.Configuration(clientMAC: mac, password: password)
    configuration.onProgress = onProgress
    configuration.commandTimeout = .seconds(3)
    configuration.readTimeout = .seconds(3)
    configuration.firstSheetTimeout = firstSheetTimeout
    configuration.nextSheetTimeout = nextSheetTimeout
    configuration.pollInterval = .milliseconds(5)
    configuration.heartbeatInterval = .milliseconds(20)
    return configuration
}

private func client(_ scanner: SimulatedScanner, password: String? = nil,
                    firstSheetTimeout: Duration = patience,
                    nextSheetTimeout: Duration = endOfScanWait) async throws -> WiFiScanner {
    let transport = SimulatedTransport(scanner: scanner)
    let found = try await ScannerDiscovery.find(using: transport, timeout: patience, interval: .milliseconds(50))
    let configuration = configuration(password: password, firstSheetTimeout: firstSheetTimeout,
                                      nextSheetTimeout: nextSheetTimeout)
    return WiFiScanner(transport: transport, scanner: found, configuration: configuration)
}

private func collect(_ stream: AsyncThrowingStream<WiFiScanner.Page, Error>) async throws -> [WiFiScanner.Page] {
    var pages: [WiFiScanner.Page] = []
    for try await page in stream { pages.append(page) }
    return pages
}

/// Collects the pages of a scan of several sheets, stopping it once `count` pages are in. The client's wait for
/// each next sheet is `patience`, so it cannot miss one the simulator is slow to show, and the stop, not that wait
/// running out, ends the scan after the last.
private func collect(_ wifi: WiFiScanner, of stream: AsyncThrowingStream<WiFiScanner.Page, Error>,
                     stoppingAfter count: Int) async throws -> [WiFiScanner.Page] {
    var pages: [WiFiScanner.Page] = []
    for try await page in stream {
        pages.append(page)
        if pages.count == count { await wifi.stopAfterCurrentSheet() }
    }
    return pages
}

/// Waits until the scanner has been released (the clean-up runs after the stream ends).
private func waitForRelease(_ scanner: SimulatedScanner) async throws {
    let released = try await eventually {
        let (holder, last) = (await scanner.registeredMAC, await scanner.events.last)
        return holder == nil && last == "release"
    }
    if !released { Issue.record("the scanner was not released") }
}

/// Waits until the client has sent the page read the simulator holds back.
private func waitForRead(_ scanner: SimulatedScanner) async throws {
    #expect(try await eventually { await scanner.events.last == "28#0" })
}

@Suite struct DiscoveryTests {
    @Test func findsTheScannerAndTheLocalAddress() async throws {
        let found = try await ScannerDiscovery.find(using: SimulatedTransport(scanner: SimulatedScanner()),
                                                    timeout: patience, interval: .milliseconds(50))
        #expect(found.model == .iX100)
        #expect(found.localIPv4 == [192, 0, 2, 10])
        #expect(found.announcement.factoryPassword == "2345")
    }
}

@Suite struct WiFiScannerTests {
    @Test func twoSlipsSideBySideComeBackAsTwoPagesOfOneJob() async throws {
        // As the iOS app does (capture, 2026-12-01): after image 0 the status still reads loaded, so start the
        // next image and read index 1 in the same job, then end it. Ending the job at once dropped the slip.
        let scanner = SimulatedScanner(sheets: [jpeg])
        await scanner.setSlipBeside(sheet: 0, otherJPEG)
        let wifi = try await client(scanner)
        let pages = try await collect(wifi.scan())
        #expect(pages.map(\.data) == [Data(jpeg), Data(otherJPEG)])
        #expect(pages.map(\.index) == [0, 1])
        #expect(pages.map(\.sheet) == [0, 1])
        await wifi.waitUntilIdle()
        let events = await scanner.events
        #expect(events.filter { $0 == "D5" }.count == 1)
        #expect(events.drop { $0 != "E0" }.prefix(7) == ["E0", "28#0", "03", "E0", "28#1", "03", "D6"])
        #expect(await scanner.wrongImageIndexReads == 0)
    }

    @Test func aSlipBesideTheLastSheetIsReadAfterAStop() async throws {
        // It has already gone through the scanner, so a stop asked for during the first read keeps it.
        let scanner = SimulatedScanner(sheets: [jpeg])
        await scanner.setSlipBeside(sheet: 0, otherJPEG)
        await scanner.setLateReads(true)
        let wifi = try await client(scanner)
        let consumer = Task { try await collect(wifi.scan()) }
        try await waitForRead(scanner)
        await wifi.stopAfterCurrentSheet()
        await scanner.setLateReads(false)
        await scanner.releaseLateReply()
        let pages = try await consumer.value
        #expect(pages.map(\.data) == [Data(jpeg), Data(otherJPEG)])
        await wifi.waitUntilIdle()
        #expect(await scanner.events.suffix(2) == ["D6", "release"])
    }

    @Test func stoppingAfterTheCurrentSheetKeepsItsPage() async throws {
        // Asked while page 1 is being read (the read is held back), the scan finishes that page, takes no
        // further sheet, and ends without an error.
        let scanner = SimulatedScanner(sheets: [jpeg, otherJPEG])
        await scanner.setLateReads(true)
        let wifi = try await client(scanner)
        let consumer = Task { try await collect(wifi.scan()) }
        try await waitForRead(scanner)
        await wifi.stopAfterCurrentSheet()
        await scanner.setLateReads(false)
        await scanner.releaseLateReply()
        let pages = try await consumer.value
        #expect(pages.map(\.data) == [Data(jpeg)])
        await wifi.waitUntilIdle()
        #expect(await scanner.events.filter { $0 == "E0" }.count == 1)
        #expect(await scanner.events.suffix(2) == ["D6", "release"])
    }

    @Test func stoppingWhileWaitingForTheFirstSheetEndsQuietly() async throws {
        let scanner = SimulatedScanner()
        var configuration = configuration()
        configuration.firstSheetTimeout = .seconds(30)  // the stop, not this, has to end the wait
        let transport = SimulatedTransport(scanner: scanner)
        let found = try await ScannerDiscovery.find(using: transport, timeout: patience, interval: .milliseconds(50))
        let wifi = WiFiScanner(transport: transport, scanner: found, configuration: configuration)
        let consumer = Task { try await collect(wifi.scan()) }
        // Once the client has polled for a sheet it is waiting; ask for the stop then. A scan that ignored the stop
        // would wait the 30 s out and throw noSheet.
        #expect(try await eventually { await scanner.statusPolls >= 2 })
        await wifi.stopAfterCurrentSheet()
        // The scan ends and releases at once, long before the 30 s wait would (`patience` is 10 s).
        #expect(try await eventually { await scanner.events.last == "release" })
        let pages = try await consumer.value  // no noSheet error
        #expect(pages.isEmpty)
        await wifi.waitUntilIdle()
        #expect(await scanner.events.last == "release")
    }

    @Test func aStopWhileWaitingWinsOverASheetLoadedInTheSamePoll() async throws {
        let scanner = SimulatedScanner(sheets: [jpeg])
        var configuration = configuration()
        configuration.nextSheetTimeout = patience  // the stop, not the timeout, has to end the wait
        let transport = SimulatedTransport(scanner: scanner)
        let found = try await ScannerDiscovery.find(using: transport, timeout: patience, interval: .milliseconds(50))
        let wifi = WiFiScanner(transport: transport, scanner: found, configuration: configuration)
        var pages: [WiFiScanner.Page] = []
        for try await page in await wifi.scan() {
            pages.append(page)
            guard pages.count == 1 else { continue }
            // Wait for the job to end first: the poll right after an image, for a slip fed beside it, comes before `D6`.
            #expect(try await eventually { await scanner.events.contains("D6") })
            // Hold the client's next poll for a sheet; ask for the stop and load a sheet before it is answered.
            await scanner.holdNextStatus()
            #expect(try await eventually { await scanner.isHoldingStatus })
            await wifi.stopAfterCurrentSheet()
            await scanner.loadSheet(otherJPEG)
            await scanner.releaseStatus()
        }
        #expect(pages.map(\.data) == [Data(jpeg)])
        await wifi.waitUntilIdle()
        #expect(await scanner.events.filter { $0 == "E0" }.count == 1)
        #expect(await scanner.sheets == [otherJPEG])
        #expect(await scanner.events.last == "release")
    }

    @Test func readInfoReportsBatteryProductAndCounters() async throws {
        let scanner = SimulatedScanner()
        await scanner.setBattery(6)
        let wifi = try await client(scanner, firstSheetTimeout: emptyFeederWait)
        let info = try await wifi.readInfo()
        #expect(info.status == VENS.ControlStatus(word: 3, batteryPercent: 6, batteryLow: true, batteryFlags: 0xC0))
        #expect(info.inquiry?.product == "ScanSnap iX100" && info.inquiry?.revision == "0V00")
        #expect(info.counters?.pages == 206)
        #expect(await scanner.events == ["register", "status", "INQUIRY", "D9", "release"])
        #expect(await wifi.lastStatus?.batteryPercent == 6)
        // The session is released, so a scan can follow straight away.
        await #expect(throws: ScannerError.noSheet) { try await collect(wifi.scan()) }
    }

    @Test func powerOffIsNotWrittenToAnIX100() async throws {
        let scanner = SimulatedScanner()
        let wifi = try await client(scanner)
        #expect(try await wifi.readPowerOff().bytes == [0, 0, 0, 0])
        await #expect(throws: ScannerError.unsupportedModel("ScanSnap iX100")) { try await wifi.setPowerOff(.oneHour) }
        #expect(await scanner.events == ["register", "status", "E6 read", "release"])
    }

    @Test func readNetworkSetupReadsOverControlCommand0x40AndReleases() async throws {
        let scanner = SimulatedScanner()
        let wifi = try await client(scanner)
        let reading = try await wifi.readNetworkSetup(listNetworks: true)
        #expect(reading.version == "02.02")
        #expect(reading.settings.value("ScannerName", in: "system") == "test")
        #expect(reading.isJoined)
        #expect(reading.networks == [.init(ssid: "home", authentication: "WPA2", cipher: "AES", signalDBm: -60, quality: 2)])
        #expect(await scanner.events == ["register", "status", "wifi-tool 0A", "wifi-tool 01", "wifi-tool 02",
                                         "wifi-tool 07", "wifi-tool 06", "release"])
        // Without listNetworks the scanner is not asked to look for networks.
        let again = try await wifi.readNetworkSetup()
        let later = await scanner.events.dropFirst(8)
        #expect(again.networks == nil && !later.contains("wifi-tool 06"))
    }

    @Test func readNetworkSetupStopsAtAnAnswerOfUnknownShapeAndReleases() async throws {
        let scanner = SimulatedScanner()
        await scanner.setBusyWiFiTool(true)
        let wifi = try await client(scanner)
        await #expect(throws: ScannerError.unexpectedReply("Wi-Fi setup a")) { try await wifi.readNetworkSetup() }
        // Asked once, not repeated.
        #expect(await scanner.events == ["register", "status", "wifi-tool 0A", "release"])
    }

    @Test func readNetworkSetupIsForTheIX100() async throws {
        let scanner = SimulatedScanner()
        await scanner.setModel("ScanSnap iX500")
        let wifi = try await client(scanner, password: "2345")
        await #expect(throws: ScannerError.unsupportedModel("ScanSnap iX500")) { try await wifi.readNetworkSetup() }
        #expect(await scanner.events.isEmpty)
    }

    @Test func ix110UsesTheIX100JobOnlyWithVENS() async throws {
        let scanner = SimulatedScanner(sheets: [jpeg])
        await scanner.setModel("ScanSnap iX110")
        let wifi = try await client(scanner)
        let pages = try await collect(wifi.scan())
        #expect(pages.map(\.data) == [Data(jpeg)])
        try await waitForRelease(scanner)
        #expect(await scanner.events.contains("D6"))
        await #expect(throws: ScannerError.unsupportedModel("ScanSnap iX110")) { try await wifi.readNetworkSetup() }
        await #expect(throws: ScannerError.unsupportedModel("ScanSnap iX110")) { try await wifi.setPowerOff(.oneHour) }
    }

    @Test func aScanReportsTheBatteryWhenItRegisters() async throws {
        let scanner = SimulatedScanner(sheets: [jpeg])
        await scanner.setBattery(42)
        let events = LockedBox<[WiFiScanner.Progress]>([])
        let transport = SimulatedTransport(scanner: scanner)
        let found = try await ScannerDiscovery.find(using: transport, timeout: patience, interval: .milliseconds(50))
        let wifi = WiFiScanner(transport: transport, scanner: found, configuration: configuration { events.value.append($0) })
        _ = try await collect(wifi.scan())
        #expect(events.value.first == .scannerStatus(VENS.ControlStatus(word: 3, batteryPercent: 42, batteryLow: false, batteryFlags: 0x80)))
    }

    @Test func progressFollowsTheSheet() async throws {
        let scanner = SimulatedScanner(sheets: [jpeg])
        let events = LockedBox<[WiFiScanner.Progress]>([])
        let transport = SimulatedTransport(scanner: scanner)
        let found = try await ScannerDiscovery.find(using: transport, timeout: patience, interval: .milliseconds(50))
        let wifi = WiFiScanner(transport: transport, scanner: found, configuration: configuration { event in
            events.value.append(event)
        })
        _ = try await collect(wifi.scan())
        await wifi.waitUntilIdle()
        let states = events.value.filter {
            switch $0 {
            case .hardwareStatus, .scannerStatus: false
            default: true
            }
        }
        // The simulated sheet touches the slot for a few readings before it is loaded.
        #expect(Array(states.prefix(6)) == [.waitingForSheet, .sheetAtSlot, .sheetLoaded, .reading(page: 0),
                                             .pageRead(page: 0, bytes: jpeg.count), .waitingForSheet])
        #expect(states.last == .finishing)
        #expect(events.value.contains(.hardwareStatus([0, 0, 0x80, 0])))  // loaded, as the iX100 reports it
    }

    @Test func scansEachSheetAndEndsWhenNoMoreCome() async throws {
        let scanner = SimulatedScanner(sheets: [jpeg, otherJPEG])
        let wifi = try await client(scanner, nextSheetTimeout: patience)
        let pages = try await collect(wifi, of: wifi.scan(), stoppingAfter: 2)
        #expect(pages.map(\.index) == [0, 1])
        #expect(pages.map(\.data) == [Data(jpeg), Data(otherJPEG)])
        #expect(pages.allSatisfy { $0.format == .jpeg })
        try await waitForRelease(scanner)
        // One job per sheet, each started only once the sheet is loaded.
        #expect(await scanner.events == ["register", "status", "D8", "D4(128)", "D5", "E0", "28#0", "03", "D6",
                                         "D8", "D4(128)", "D5", "E0", "28#0", "03", "D6", "release"])
        #expect(await scanner.jobOpen == false)
        #expect(await scanner.stuck == false)
    }

    @Test func blackAndWhiteSendsOneWindowAndReturnsTIFF() async throws {
        let tiff: [UInt8] = Array("II*\u{0}".utf8) + [1, 2, 3]
        let scanner = SimulatedScanner(sheets: [tiff])
        let pages = try await collect(client(scanner).scan(.init(colorMode: .blackAndWhite)))
        #expect(pages.map(\.format) == [.tiff])
        #expect(pages.first?.data == Data(tiff))
        #expect(await scanner.events.contains("D4(80)"))
    }

    @Test func wrongPasswordIsRefusedBeforeAnyScan() async throws {
        let scanner = SimulatedScanner(sheets: [jpeg])
        await #expect(throws: ScannerError.registrationRefused(.wrongPassword)) {
            try await collect(client(scanner, password: "9999").scan())
        }
        #expect(await scanner.events == ["register"])
    }

    @Test func noSheetStartsNoJobAndReleases() async throws {
        let scanner = SimulatedScanner()
        await #expect(throws: ScannerError.noSheet) {
            try await collect(client(scanner, firstSheetTimeout: emptyFeederWait).scan())
        }
        try await waitForRelease(scanner)
        #expect(await scanner.events == ["register", "status", "release"])
        #expect(await scanner.stuck == false)
    }

    @Test func aFailedReadStillEndsTheJobOnANewConnection() async throws {
        let scanner = SimulatedScanner(sheets: [jpeg])
        await scanner.setFailReadOfPage(0)
        await #expect(throws: ScannerError.connectionClosed("closed by the scanner")) {
            try await collect(client(scanner).scan())
        }
        try await waitForRelease(scanner)
        #expect(await scanner.events.suffix(3) == ["28#0", "D6", "release"])
        #expect(await scanner.scanConnections == 2)  // the dead connection was not reused
        #expect(await scanner.stuck == false)
    }

    @Test func sheetsThatComeBackEmptyAreSkipped() async throws {
        // Some blank sheets come back from the iX100 with no image. They are counted, not yielded, and the
        // pages that follow keep counting from where they were.
        let scanner = SimulatedScanner(sheets: [jpeg, [], otherJPEG])
        let wifi = try await client(scanner, nextSheetTimeout: patience)
        let pages = try await collect(wifi, of: wifi.scan(), stoppingAfter: 2)
        #expect(pages.map(\.index) == [0, 1])
        #expect(pages.map(\.data) == [Data(jpeg), Data(otherJPEG)])
        #expect(await wifi.blankPagesSkipped == 1)
        try await waitForRelease(scanner)
        #expect(await scanner.events.filter { $0 == "E0" }.count == 3)
    }

    @Test func aLateReplyIsNotTakenForTheNextCommand() async throws {
        // On hardware a read answered after 70 s, past the timeout; its reply must not be read as the
        // clean-up's end-of-job answer. The client drops the connection and ends the job on a new one.
        let scanner = SimulatedScanner(sheets: [jpeg])
        await scanner.setLateReads(true)
        await #expect(throws: ScannerError.timedOut("reply")) {
            try await collect(client(scanner).scan())
        }
        try await waitForRelease(scanner)
        #expect(await scanner.events.suffix(3) == ["28#0", "D6", "release"])
        #expect(await scanner.scanConnections == 2)  // the end of job went over a fresh connection
        #expect(await scanner.jobOpen == false)
        #expect(await scanner.stuck == false)
    }

    @Test func aPageLargerThanOneReadIsJoinedWithoutTheRepeatedHeader() async throws {
        // As the iX100 sent a 425 KB page: two reads, the second repeating SOI-less APP0 and COM segments.
        let app0: [UInt8] = [0xFF, 0xE0, 0x00, 0x10] + Array("JFIF".utf8) + [0, 1, 1, 0, 0, 1, 0, 1, 0, 0]
        let comment: [UInt8] = [0xFF, 0xFE, 0x00, 0x15] + [UInt8](repeating: 0x41, count: 19)
        let body = (0..<400_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
        let big: [UInt8] = [0xFF, 0xD8] + app0 + comment + body + [0xFF, 0xD9]
        let scanner = SimulatedScanner(sheets: [big])
        let pages = try await collect(client(scanner).scan())
        #expect(pages.count == 1)
        #expect(pages.first?.data == Data(big))
        #expect(await scanner.events.filter { $0 == "28#0" }.count == 2)
    }

    @Test func stoppingBetweenSheetsReleasesAndAllowsAnotherScan() async throws {
        let scanner = SimulatedScanner(sheets: [jpeg, otherJPEG, jpeg])
        let wifi = try await client(scanner, nextSheetTimeout: patience)
        for try await page in await wifi.scan() {
            #expect(page.index == 0)
            break
        }
        await wifi.waitUntilIdle()
        #expect(await scanner.events.last == "release")
        #expect(await scanner.jobOpen == false)
        #expect(await scanner.stuck == false)
        // The clean-up is finished, so a new scan starts at once instead of failing with alreadyScanning.
        let more = try await collect(wifi, of: wifi.scan(), stoppingAfter: 2)
        #expect(more.count == 2)
    }

    @Test func cancellingMidJobEndsTheJobOnANewConnectionAndReleases() async throws {
        let scanner = SimulatedScanner(sheets: [jpeg])
        await scanner.setLateReads(true)  // the read stays unanswered, so the cancel lands inside the job
        let wifi = try await client(scanner)
        let consumer = Task { try await collect(wifi.scan()) }
        try await waitForRead(scanner)
        consumer.cancel()
        await wifi.waitUntilIdle()
        #expect(await scanner.events.suffix(3) == ["28#0", "D6", "release"])
        #expect(await scanner.scanConnections == 2)
        #expect(await scanner.jobOpen == false)
        #expect(await scanner.stuck == false)
    }

    @Test func aFailureRightAfterRegisteringStillReleases() async throws {
        let scanner = SimulatedScanner(sheets: [jpeg])
        await scanner.setDropStatus(true)
        let wifi = try await client(scanner)
        await #expect(throws: ScannerError.connectionClosed("closed by the scanner")) {
            try await collect(wifi.scan())
        }
        await wifi.waitUntilIdle()
        #expect(await scanner.events == ["register", "status", "release"])
        #expect(await scanner.registeredMAC == nil)
    }

    @Test func aJobThatCannotBeEndedIsNotReleased() async throws {
        // Releasing mid-job leaves an iX100 busy until power-cycled; an unreleased session lapses instead.
        let scanner = SimulatedScanner(sheets: [jpeg])
        await scanner.setFailEndJob(true)
        let wifi = try await client(scanner)
        await #expect(throws: ScannerError.self) {
            try await collect(wifi.scan())
        }
        await wifi.waitUntilIdle()
        let events = await scanner.events
        #expect(events.contains("D6"))
        #expect(!events.contains("release"))
        #expect(await scanner.stuck == false)
    }

    /// Scans an empty feeder until `condition` holds or `patience` passes, then stops the scan: the test waits for
    /// the heartbeats, not for a time in which a loaded runner might send fewer.
    private func scanWhileWaitingForASheet(_ scanner: SimulatedScanner,
                                           until condition: @escaping @Sendable () async -> Bool) async throws {
        let wifi = try await client(scanner)
        let consumer = Task { try await collect(wifi.scan()) }
        #expect(try await eventually(condition))
        await wifi.stopAfterCurrentSheet()
        #expect(try await consumer.value.isEmpty)
        await wifi.waitUntilIdle()
    }

    @Test func heartbeatsReopenAClosedSocket() async throws {
        let scanner = SimulatedScanner()
        await scanner.setCloseSocketsAfterHeartbeats(2)
        // One socket for discovery, then the heartbeat's first and at least one replacement, which beats on.
        try await scanWhileWaitingForASheet(scanner) {
            let (sockets, beats) = (await scanner.datagramSockets, await scanner.heartbeats)
            return sockets >= 3 && beats >= 4
        }
    }

    @Test func oneScanAtATime() async throws {
        let scanner = SimulatedScanner()
        let wifi = try await client(scanner, firstSheetTimeout: emptyFeederWait)
        let first = await wifi.scan()
        await #expect(throws: ScannerError.alreadyScanning) {
            try await collect(wifi.scan())
        }
        await #expect(throws: ScannerError.noSheet) {
            try await collect(first)
        }
    }

    @Test func heartbeatsRunDuringTheScan() async throws {
        let scanner = SimulatedScanner()
        try await scanWhileWaitingForASheet(scanner) { await scanner.heartbeats >= 2 }
    }

    @Test func theIX100ScanIsRefusedOnAnIX500() async throws {
        let scanner = SimulatedScanner()
        await scanner.setModel("ScanSnap iX500")
        await #expect(throws: ScannerError.unsupportedModel("ScanSnap iX500")) {
            try await collect(client(scanner).scan())
        }
        #expect(await scanner.events.isEmpty)
    }

    @Test func aReleaseMidJobLeavesTheSimulatedScannerStuck() async throws {
        // Checks the simulation itself, which the clean-up tests rely on.
        let scanner = SimulatedScanner()
        let transport = SimulatedTransport(scanner: scanner)
        let control = try await transport.connect(port: VENS.controlPort)
        _ = try await control.receiveFrame(timeout: patience)
        let body = try VENS.registrationBody(interfaceVersion: 6, hostIP: [192, 0, 2, 10], password: "2345",
                                             registrant: .mobile, date: Date(), timeZone: .current)
        try await control.send(VENS.clientFrame(command: 0x11, mac: mac, body: body))
        _ = try await control.receiveFrame(timeout: patience)
        let scan = try await transport.connect(port: VENS.scanPort)
        _ = try await scan.receiveFrame(timeout: patience)
        try await scan.send(VENS.scsiFrame(mac: mac, cdb: VENS.Command.startJob, output: [UInt8](repeating: 0, count: 8),
                                           inputLength: 8))
        _ = try await scan.receiveFrame(timeout: patience)
        let release = try await transport.connect(port: VENS.controlPort)
        _ = try await release.receiveFrame(timeout: patience)
        try await release.send(VENS.clientFrame(command: 0x12, mac: mac))
        _ = try await release.receiveFrame(timeout: patience)
        #expect(await scanner.stuck)
    }
}

@Suite struct BufferTests {
    @Test func readsExactAmountsAcrossAppends() async throws {
        let buffer = ByteBuffer()
        buffer.append([1, 2])
        async let read = buffer.read(3, timeout: patience, operation: "test")
        try await Task.sleep(for: .milliseconds(10))
        buffer.append([3, 4])
        #expect(try await read == [1, 2, 3])
        #expect(try await buffer.read(1, timeout: patience, operation: "test") == [4])
    }

    @Test func timesOutAndReportsClosure() async throws {
        let buffer = ByteBuffer()
        await #expect(throws: ScannerError.timedOut("test")) {
            // A wait that has to run out, so short; a stall can only make it run out sooner.
            try await buffer.read(1, timeout: .milliseconds(10), operation: "test")
        }
        buffer.close(.connectionClosed("gone"))
        await #expect(throws: ScannerError.connectionClosed("gone")) {
            try await buffer.read(1, timeout: patience, operation: "test")
        }
    }

    @Test func messageQueueTellsATimeoutFromAClosedSocket() async throws {
        let queue = MessageQueue()
        #expect(try await queue.next(timeout: .milliseconds(10)) == nil)
        queue.push([7])
        #expect(try await queue.next(timeout: patience) == [7])
        queue.close()
        await #expect(throws: ScannerError.connectionClosed("socket closed")) {
            try await queue.next(timeout: patience)
        }
    }
}

@Suite struct OwnerTests {
    @Test func freeScannerIsRegisteredAndReleasedAtOnce() async throws {
        let scanner = SimulatedScanner()
        let wifi = try await client(scanner)
        #expect(try await wifi.owner() == .nobody)
        #expect(await scanner.events == ["register", "status", "release"])
        #expect(await scanner.registeredMAC == nil)
    }

    @Test(arguments: ["ScanSnap iX100", "ScanSnap iX500"])
    func directScanReportsBusyWithoutReleasingAnotherClient(model: String) async throws {
        let scanner = SimulatedScanner()
        await scanner.setModel(model)
        let wifi = try await client(scanner)
        await scanner.holdForAnotherClient(ip: [192, 0, 2, 81])
        let holder = await scanner.registeredMAC
        await #expect(throws: ScannerError.registrationRefused(.busy)) {
            let stream = model == "ScanSnap iX500" ? await wifi.scan(VENS.ScanParameters()) : await wifi.scan()
            _ = try await collect(stream)
        }
        await wifi.waitUntilIdle()
        #expect(await scanner.events == ["register"])
        #expect(await scanner.registeredMAC == holder)
    }

    @Test func anotherMobileClientIsNamedByItsAddress() async throws {
        let scanner = SimulatedScanner()
        let wifi = try await client(scanner)
        await scanner.holdForAnotherClient(ip: [192, 0, 2, 81])
        #expect(try await wifi.owner() == .anotherClient(.init(ipAddress: [192, 0, 2, 81], kind: .mobile)))
        // Refused, so nothing to release, and the other client still holds it.
        #expect(await scanner.events == ["register"])
        #expect(await scanner.registeredMAC != nil)
    }

    @Test func scanSnapHomeShowsAsAPairedHost() async throws {
        let scanner = SimulatedScanner()
        let wifi = try await client(scanner)
        await scanner.holdForAnotherClient(ip: [192, 0, 2, 82], pairedHost: true)
        #expect(try await wifi.owner() == .anotherClient(.init(ipAddress: [192, 0, 2, 82], kind: .pairedHost)))
        #expect(await scanner.events.isEmpty)
    }

    @Test func aComputerOnUSBIsNamedThoughWiFiRegistrationIsAccepted() async throws {
        // The iX100 with ScanSnap Home holding its USB interface (2026-12-01): state 2, and a registration accepted.
        let scanner = SimulatedScanner()
        await scanner.setHeldOverUSB(true)
        let wifi = try await client(scanner)
        #expect(try await wifi.owner() == .computerOnUSB)
        #expect(await scanner.events == ["register", "status", "release"])
    }

    @Test func aHolderDiscoveryDoesNotNameIsStillAnotherClient() async throws {
        let scanner = SimulatedScanner()
        let wifi = try await client(scanner)
        await scanner.holdForAnotherClient(ip: nil)
        #expect(try await wifi.owner() == .anotherClient(nil))
    }

    @Test func standingByIsThisClient() async throws {
        let scanner = SimulatedScanner()
        let wifi = try await client(scanner)
        let events = await wifi.standby()
        var iterator = events.makeAsyncIterator()
        guard case .listening = try await iterator.next() else {
            Issue.record("did not stand by")
            return
        }
        #expect(try await wifi.owner() == .thisClient)
        #expect(await scanner.events == ["register", "status"])
    }

    @Test func aWrongPasswordIsAnError() async throws {
        let scanner = SimulatedScanner()
        let wifi = try await client(scanner, password: "0000")
        await #expect(throws: ScannerError.registrationRefused(.wrongPassword)) { try await wifi.owner() }
    }
}

@Suite struct PairedHostTests {
    private static let hostID = VENS.hostID(mac: mac)

    private func pairedClient(_ scanner: SimulatedScanner) async throws -> WiFiScanner {
        let transport = SimulatedTransport(scanner: scanner)
        let found = try await ScannerDiscovery.find(using: transport, timeout: patience, interval: .milliseconds(50))
        var settings = configuration()
        settings.pairedHostID = Self.hostID
        return WiFiScanner(transport: transport, scanner: found, configuration: settings)
    }

    @Test func aPairedHostRegistersWithItsIDAndShowsAsPaired() async throws {
        let scanner = SimulatedScanner()
        await scanner.setPairedHostIDs([Self.hostID])
        let paired = try await pairedClient(scanner)
        let events = await paired.standby()
        var iterator = events.makeAsyncIterator()
        guard case .listening = try await iterator.next() else {
            Issue.record("did not stand by")
            return
        }
        // Another client sees a paired host holding it: ScanSnap Home's way in, here this package's.
        let transport = SimulatedTransport(scanner: scanner)
        let found = try await ScannerDiscovery.find(using: transport, timeout: patience, interval: .milliseconds(50))
        var settings = configuration()
        settings.clientMAC = [0x02, 0x77, 0x77, 0x77, 0x77, 0x77]
        let other = WiFiScanner(transport: transport, scanner: found, configuration: settings)
        #expect(try await other.owner() == .anotherClient(.init(ipAddress: [192, 0, 2, 10], kind: .pairedHost)))
        // owner() did not register: that would have taken the scanner from the paired host.
        #expect(await scanner.events == ["register", "status"])
        #expect(await scanner.registeredMAC == mac)
    }

    @Test func aMobileRegistrationTakesTheScannerFromAPairedHost() async throws {
        // As the iX500 did (2026-12-01); a mobile holder, by contrast, blocks everyone.
        let scanner = SimulatedScanner()
        await scanner.holdForAnotherClient(ip: [192, 0, 2, 82], pairedHost: true)
        let wifi = try await client(scanner)
        _ = try await wifi.readInfo()
        #expect(await scanner.events.prefix(2) == ["register", "status"])
    }

    @Test func anUnpairedIDIsRefused() async throws {
        let scanner = SimulatedScanner()
        await scanner.setPairedHostIDs([VENS.hostID(mac: [0x02, 0, 0, 0, 0, 1])])
        let paired = try await pairedClient(scanner)
        await #expect(throws: ScannerError.registrationRefused(.unknownHost)) { try await paired.readInfo() }
    }
}

@Suite struct ScanSnapHomeTests {
    @Test func bundleIdentifiersOfTheAppAndItsHelper() {
        // From ScanSnap Home 4.1.0's Info.plist files: the app and Contents/Helpers/SshResident.app.
        #expect(ScanSnapHome.bundleIdentifiers == ["com.fujitsu.pfu.ScanSnapHome", "com.fujitsu.pfu.SshResident"])
        #if os(macOS)
        #expect(Set(ScanSnapHome.runningOnThisMac()).isSubset(of: ScanSnapHome.bundleIdentifiers))
        #endif
    }
}
