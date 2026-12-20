import Foundation
import Testing
import ScanSnipProtocol
@testable import ScanSnipScanner
@testable import ScanSnipTesting

private let mac: [UInt8] = [0x02, 0x11, 0x22, 0x33, 0x44, 0x55]
private let jpeg: [UInt8] = [0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9]

/// Generous waits, as in `WiFiScannerTests`; a press with an empty feeder passes `emptyFeederWait`. A press scans one
/// sheet, so the wait after it, which has to run out to end the scan, is `endOfScanWait`.
private func standbyClient(_ scanner: SimulatedScanner, firstSheetTimeout: Duration = patience,
                           nextSheetTimeout: Duration = endOfScanWait) async throws -> WiFiScanner {
    let transport = SimulatedTransport(scanner: scanner)
    let found = try await ScannerDiscovery.find(using: transport, timeout: patience, interval: .milliseconds(50))
    var configuration = WiFiScanner.Configuration(clientMAC: mac)
    configuration.commandTimeout = .seconds(3)
    configuration.readTimeout = .seconds(3)
    configuration.firstSheetTimeout = firstSheetTimeout
    configuration.nextSheetTimeout = nextSheetTimeout
    configuration.pollInterval = .milliseconds(5)
    configuration.heartbeatInterval = .milliseconds(20)
    return WiFiScanner(transport: transport, scanner: found, configuration: configuration)
}

/// Collects standby events as text until `until` says stop, then cancels the stream.
private actor Recorder {
    var lines: [String] = []
    var pages: [WiFiScanner.Page] = []

    func add(_ event: WiFiScanner.StandbyEvent) {
        switch event {
        case .listening(let port): lines.append("listening \(port)")
        case .notice(let notice, _): lines.append("notice \(notice.event) \(notice.counter)")
        case .noticeFromAnotherAddress(let notice, let sender):
            lines.append("notice \(notice.event) \(notice.counter) from \(sender.map(String.init).joined(separator: "."))")
        case .hardwareStatus: lines.append("hardware status")
        case .registeredAgain: lines.append("registered again")
        case .scanStarted(let longPage, let held):
            lines.append((longPage ? "long scan started" : "scan started") + (held ? " (held)" : ""))
        case .page(let page):
            lines.append("page \(page.index)")
            pages.append(page)
        case .scanEnded(let error): lines.append(error == nil ? "scan ended" : "scan failed: \(error!)")
        }
    }
}

private func waitFor(_ recorder: Recorder, line: String) async throws {
    if try await eventually({ await recorder.lines.contains(line) }) { return }
    Issue.record("never saw \"\(line)\"; saw \(await recorder.lines)")
}

private func record(_ stream: AsyncThrowingStream<WiFiScanner.StandbyEvent, Error>, into recorder: Recorder)
    -> Task<Void, Error> {
    Task {
        for try await event in stream { await recorder.add(event) }
    }
}

@Suite struct StandbyTests {
    @Test func reportsEachNoticeOnceAndReleasesWhenStopped() async throws {
        let scanner = SimulatedScanner()
        let client = try await standbyClient(scanner)
        let recorder = Recorder()
        let task = record(await client.standby(noticePort: 0), into: recorder)
        try await waitFor(recorder, line: "listening 61000")
        // The registration names the port the listener got.
        #expect(await scanner.notificationPort == 61000)
        await scanner.sendNotice(0x01, from: [192, 0, 2, 99])  // not the scanner: reported once, not acted on
        await scanner.sendNotice(0x01)
        await scanner.sendNotice(0x10)
        try await waitFor(recorder, line: "notice lidClosed 3")
        task.cancel()
        _ = await task.result
        await client.waitUntilIdle()
        #expect(await recorder.lines == ["listening 61000", "notice scanButton 1 from 192.0.2.99",
                                         "notice scanButton 2", "hardware status", "notice lidClosed 3"])
        #expect(await scanner.events == ["register", "status", "release"])
        #expect(await scanner.registeredMAC == nil)
    }

    @Test func endsWithoutAReleaseWhenAnotherClientTakesTheScanner() async throws {
        let scanner = SimulatedScanner()
        let client = try await standbyClient(scanner)
        let recorder = Recorder()
        let task = record(await client.standby(noticePort: 0), into: recorder)
        try await waitFor(recorder, line: "listening 61000")
        await scanner.takeOver(reason: 1)
        await #expect(throws: ScannerError.taken(by: .mobileRegistration)) { try await task.value }
        await client.waitUntilIdle()
        #expect(await recorder.lines == ["listening 61000", "notice taken(by: ScanSnipProtocol.VENS.Notice.Event.Taker.mobileRegistration) 1"])
        // No release: the reservation is the other client's now.
        let events = await scanner.events
        #expect(events == ["register", "status"])
        #expect(await scanner.registeredMAC == [0x02, 0x99, 0x99, 0x99, 0x99, 0x99])
    }

    @Test(arguments: ["ScanSnap iX100", "ScanSnap iX110"])
    func theScanButtonScansOnTheSameRegistration(model: String) async throws {
        let scanner = SimulatedScanner()
        await scanner.setModel(model)
        // The first press's sheet is loaded before the press, so the first poll finds it; the second has none.
        let client = try await standbyClient(scanner, firstSheetTimeout: emptyFeederWait)
        let recorder = Recorder()
        let task = record(await client.standby(scanOnButton: .iX100(.init()), noticePort: 0), into: recorder)
        try await waitFor(recorder, line: "listening 61000")
        await scanner.loadSheet(jpeg)
        await scanner.sendNotice(0x01)
        try await waitFor(recorder, line: "scan ended")
        // Still registered and standing by after the scan: a second press with no sheet fails and is reported.
        #expect(await scanner.registeredMAC == mac)
        await scanner.sendNotice(0x01)
        try await waitFor(recorder, line: "scan failed: noSheet")
        #expect(await scanner.registeredMAC == mac)
        task.cancel()
        _ = await task.result
        await client.waitUntilIdle()
        #expect(await recorder.pages.map(\.data) == [Data(jpeg)])
        let events = await scanner.events
        #expect(events.filter { $0 == "register" }.count == 1)
        #expect(events.filter { $0 == "release" } == ["release"])
        #expect(events.last == "release")
        #expect(events.contains("D6"))
    }

    @Test func holdingTheButtonScansAnIX500AsALongPage() async throws {
        for (byte, expected, height) in [(UInt8(0x21), "long scan started (held)", [UInt8(0), 0, 0x9F, 0x44]),
                                         (0x01, "scan started", [0, 0, 0x44, 0xDC])] {
            let scanner = SimulatedScanner()
            await scanner.setModel("ScanSnap iX500")
            let client = try await standbyClient(scanner)
            let recorder = Recorder()
            let task = record(await client.standby(scanOnButton: .iX500(.init(resolution: 150)), noticePort: 0),
                              into: recorder)
            try await waitFor(recorder, line: "listening 61000")
            await scanner.setDuplexSheets([(front: jpeg, back: jpeg)])
            await scanner.setButtonByte(byte)
            await scanner.sendNotice(0x01)
            try await waitFor(recorder, line: "scan ended")
            task.cancel()
            _ = await task.result
            await client.waitUntilIdle()
            #expect(await recorder.lines.contains(expected))
            #expect(await recorder.pages.count == 2)
            #expect(Array(await scanner.lastParameters[46..<50]) == height)
        }
    }

    /// A long page at 600 dpi jammed the iX500 (2026-12-13): a hold there scans 300 dpi (`01 2C` at 34), a press stays
    /// at 600 dpi (`02 58`) and the automatic size.
    @Test func aHoldAt600DpiScansALongPageAt300() async throws {
        for (byte, expected, dpi, height) in [(UInt8(0x21), "long scan started (held)", [UInt8(0x01), 0x2C], [UInt8(0), 0, 0x9F, 0x44]),
                                              (0x01, "scan started", [0x02, 0x58], [0, 0, 0x44, 0xDC])] {
            let scanner = SimulatedScanner()
            await scanner.setModel("ScanSnap iX500")
            let client = try await standbyClient(scanner)
            let recorder = Recorder()
            let task = record(await client.standby(scanOnButton: .iX500(.init(resolution: 600)), noticePort: 0),
                              into: recorder)
            try await waitFor(recorder, line: "listening 61000")
            await scanner.setDuplexSheets([(front: jpeg, back: jpeg)])
            await scanner.setButtonByte(byte)
            await scanner.sendNotice(0x01)
            try await waitFor(recorder, line: "scan ended")
            task.cancel()
            _ = await task.result
            await client.waitUntilIdle()
            #expect(await recorder.lines.contains(expected))
            let sent = await scanner.lastParameters
            #expect(Array(sent[34..<36]) == dpi)
            #expect(Array(sent[46..<50]) == height)
        }
    }

    @Test func onHoldChoosesTheJobForAHold() async throws {
        // A hold scanned like a press (Each Sheet as a Separate Document): standard height, reported as held;
        // a press still scans the press job.
        for (byte, expected) in [(UInt8(0x21), "scan started (held)"), (0x01, "scan started")] {
            let scanner = SimulatedScanner()
            await scanner.setModel("ScanSnap iX500")
            let client = try await standbyClient(scanner)
            let recorder = Recorder()
            let job = WiFiScanner.ButtonScan.iX500(.init(resolution: 150))
            let task = record(await client.standby(scanOnButton: job, onHold: job, noticePort: 0), into: recorder)
            try await waitFor(recorder, line: "listening 61000")
            await scanner.setDuplexSheets([(front: jpeg, back: jpeg)])
            await scanner.setButtonByte(byte)
            await scanner.sendNotice(0x01)
            try await waitFor(recorder, line: "scan ended")
            task.cancel()
            _ = await task.result
            await client.waitUntilIdle()
            #expect(await recorder.lines.contains(expected))
            #expect(Array(await scanner.lastParameters[46..<50]) == [0, 0, 0x44, 0xDC])
        }
    }

    @Test func onHoldWithoutAPressJobIsRefused() async throws {
        let scanner = SimulatedScanner()
        let client = try await standbyClient(scanner)
        var thrown: Error?
        do {
            for try await _ in await client.standby(onHold: .iX100(.init()), noticePort: 0) {}
        } catch {
            thrown = error
        }
        #expect(thrown != nil)
        #expect(await scanner.events.isEmpty)
    }

    @Test func registersAgainWhenTheScannerIsTurnedOn() async throws {
        let scanner = SimulatedScanner()
        let client = try await standbyClient(scanner)
        let recorder = Recorder()
        let task = record(await client.standby(noticePort: 0), into: recorder)
        try await waitFor(recorder, line: "listening 61000")
        await scanner.powerCycle()
        await scanner.sendNotice(0x21)
        try await waitFor(recorder, line: "registered again")
        #expect(await scanner.registeredMAC == mac)
        #expect(await scanner.notificationPort == 61000)
        task.cancel()
        _ = await task.result
        await client.waitUntilIdle()
        #expect(await scanner.events == ["register", "status", "register", "status", "release"])
    }

    @Test func aStopWhileTheStatusIsReadFeedsNoSheet() async throws {
        let scanner = SimulatedScanner()
        let client = try await standbyClient(scanner)
        let recorder = Recorder()
        let task = record(await client.standby(scanOnButton: .iX100(.init()), noticePort: 0), into: recorder)
        try await waitFor(recorder, line: "listening 61000")
        await scanner.loadSheet(jpeg)
        await scanner.holdNextStatus()
        await scanner.sendNotice(0x01)
        #expect(try await eventually { await scanner.isHoldingStatus })
        // Stopped while the status read waits: the read is cancelled, and no scan follows it.
        task.cancel()
        _ = await task.result
        await client.waitUntilIdle()
        await scanner.releaseStatus()
        #expect(await scanner.scanConnections == 1)
        #expect(await scanner.sheets.count == 1)
        #expect(!(await scanner.events.contains("E0")))
        #expect(await scanner.events.last == "release")
    }

    @Test func theStatusConnectionIsClosedBeforeTheScanOpensItsOwn() async throws {
        let scanner = SimulatedScanner()
        // One sheet per press, so each scan's wait for a next sheet runs out.
        let client = try await standbyClient(scanner)
        let recorder = Recorder()
        let task = record(await client.standby(scanOnButton: .iX100(.init()), noticePort: 0), into: recorder)
        try await waitFor(recorder, line: "listening 61000")
        // The close used to race the next connection: several presses catch it.
        for press in 0..<10 {
            await scanner.loadSheet(jpeg)
            await scanner.sendNotice(0x01)
            _ = try await eventually { await recorder.lines.filter { $0 == "scan ended" }.count > press }
        }
        task.cancel()
        _ = await task.result
        await client.waitUntilIdle()
        #expect(await recorder.lines.filter { $0 == "scan ended" }.count == 10)
        // Each press: the status connection, the sheet's, and one waiting for a next sheet.
        #expect(await scanner.scanConnections == 30)
        #expect(await scanner.overlappingScanConnections == 0)
    }

    @Test func reportsANoticeFromANewAddress() async throws {
        let scanner = SimulatedScanner()
        let client = try await standbyClient(scanner)
        let recorder = Recorder()
        let task = record(await client.standby(noticePort: 0), into: recorder)
        try await waitFor(recorder, line: "listening 61000")
        // Turned off and on with a new DHCP lease: the lid-opened notice comes from an address standby does not
        // know. It is reported once, and the registration is not touched.
        await scanner.powerCycle()
        await scanner.sendNotice(0x21, from: [192, 0, 2, 21])
        try await waitFor(recorder, line: "notice lidOpened 1 from 192.0.2.21")
        task.cancel()
        _ = await task.result
        await client.waitUntilIdle()
        #expect(await recorder.lines == ["listening 61000", "notice lidOpened 1 from 192.0.2.21"])
        // No registration again (the release goes to the old registration, which the scanner has dropped).
        let events = await scanner.events
        #expect(events == ["register", "status", "release, not the holder"])
    }

    @Test func refusesWhileAScanRuns() async throws {
        let scanner = SimulatedScanner()
        let client = try await standbyClient(scanner)
        let first = record(await client.standby(noticePort: 0), into: Recorder())
        await #expect(throws: ScannerError.alreadyScanning) {
            for try await _ in await client.standby(noticePort: 0) {}
        }
        first.cancel()
        _ = await first.result
        await client.waitUntilIdle()
    }
}

extension StandbyTests {
    @Test(arguments: [2, 3, 4])
    func standbyRefusesFreshHolder(_ state: Int) async throws {
        let fake = SimulatedScanner()
        let client = try await standbyClient(fake)
        if state == 2 { await fake.setHeldOverUSB(true) }
        else { await fake.holdForAnotherClient(ip: [192, 0, 2, 42], pairedHost: state == 4) }
        await #expect(throws: ScannerError.registrationRefused(.busy)) {
            for try await _ in await client.standby(noticePort: 0) { break }
        }
        #expect(await !fake.events.contains("register"))
        #expect(await !fake.events.contains("release"))
    }

    @Test func oneBatchStopsBeforeQueuedPress() async throws {
        let fake = SimulatedScanner()
        let client = try await standbyClient(fake)
        let log = Recorder()
        let task = record(await client.standby(scanOnButton: .iX100(.init()), noticePort: 0, oneBatch: true), into: log)
        try await waitFor(log, line: "listening 61000")
        await fake.loadSheet(jpeg)
        await fake.sendNotice(1)
        await fake.sendNotice(1)
        try await task.value
        await client.waitUntilIdle()
        #expect(await fake.events.last == "release")
        #expect(await log.pages.count == 1)
        #expect(await log.lines.filter { $0 == "scan started" }.count == 1)
    }
}

/// The start-up port (53220) is ScanSnap Home's too: an app can leave it alone.
extension StandbyTests {
    /// As since 0.5.9: the button port, then the start-up port when the button port is another one.
    @Test(arguments: [(0, [61000, 53220]), (55265, [55265, 53220]), (53220, [53220])] as [(UInt16, [UInt16])])
    func bindsTheStartupPortByDefault(_ requested: UInt16, _ bound: [UInt16]) async throws {
        let scanner = SimulatedScanner()
        let client = try await standbyClient(scanner)
        let recorder = Recorder()
        let task = record(await client.standby(noticePort: requested), into: recorder)
        try await waitFor(recorder, line: "listening \(bound[0])")
        #expect(await scanner.boundNoticePorts == bound)
        #expect(await scanner.notificationPort == bound[0])
        await scanner.openLid()
        try await waitFor(recorder, line: "registered again")
        task.cancel()
        _ = await task.result
        await client.waitUntilIdle()
        #expect(await scanner.events == ["register", "status", "register", "status", "release"])
    }

    @Test(arguments: [(UInt16(0), UInt16(61000)), (55265, 55265)])
    func bindsOnlyTheButtonPortWhenToldNotToListenForStartup(_ requested: UInt16, _ bound: UInt16) async throws {
        let scanner = SimulatedScanner()
        let client = try await standbyClient(scanner)
        let recorder = Recorder()
        let task = record(await client.standby(noticePort: requested, listensForStartupNotice: false), into: recorder)
        try await waitFor(recorder, line: "listening \(bound)")
        #expect(await scanner.boundNoticePorts == [bound])
        #expect(await scanner.notificationPort == bound)
        // The lid-opened notice goes to the start-up port, where nobody listens: not heard. The button notice
        // after it (the second notice the scanner sent) still arrives.
        await scanner.sendNotice(0x21)
        await scanner.sendNotice(0x01)
        try await waitFor(recorder, line: "hardware status")
        #expect(await recorder.lines == ["listening \(bound)", "notice scanButton 2", "hardware status"])
        // Turned off and on: the registration is gone and standby does not register again, so the scanner has
        // nowhere to send the button. The app has to find the scanner again and stand by anew.
        await scanner.openLid()
        await scanner.pressScanButton()
        task.cancel()
        _ = await task.result
        await client.waitUntilIdle()
        let lines = await recorder.lines
        #expect(!lines.contains { $0.contains("lidOpened") } && !lines.contains("registered again"))
        #expect(await scanner.boundNoticePorts == [bound])
        #expect(lines.filter { $0.hasPrefix("notice") }.count == 1)
        #expect(await scanner.events.filter { $0 == "register" }.count == 1)
        #expect(await scanner.registeredMAC == nil)
    }

    /// The option changes nothing else: a press scans as before.
    @Test func aPressScansWithoutTheStartupPort() async throws {
        let scanner = SimulatedScanner()
        let client = try await standbyClient(scanner)
        let recorder = Recorder()
        let task = record(await client.standby(scanOnButton: .iX100(.init()), noticePort: 0, oneBatch: true,
                                               listensForStartupNotice: false), into: recorder)
        try await waitFor(recorder, line: "listening 61000")
        await scanner.loadSheet(jpeg)
        await scanner.sendNotice(0x01)
        try await task.value
        await client.waitUntilIdle()
        #expect(await recorder.pages.count == 1)
        #expect(await scanner.boundNoticePorts == [61000])
        #expect(await scanner.events.last == "release")
    }
}
