import Testing
import ScanSnipProtocol
import ScanSnipScanner
import ScanSnipTesting  // not @testable: only what an app's tests can use

/// The fakes driven through their public API alone, as an app's tests would: standby, a press and a hold, the pages
/// and the release, with no scanner.
@Suite struct PublicFakesTests {
    static let mac: [UInt8] = [0x02, 0x11, 0x22, 0x33, 0x44, 0x55]
    static let jpeg: [UInt8] = [0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9]

    /// What one standby saw: each scan's `held` and `longPage`, the pages, and the scans ended.
    actor Seen {
        var starts: [(longPage: Bool, held: Bool)] = []
        var pages = 0
        var ended = 0
        var listening = false
        func add(_ event: WiFiScanner.StandbyEvent) {
            switch event {
            case .listening: listening = true
            case .scanStarted(let longPage, let held): starts.append((longPage, held))
            case .page: pages += 1
            case .scanEnded: ended += 1
            default: break
            }
        }
    }

    func until(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while await !condition() {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// What a search finds: whichever of these simulated scanners answer.
    struct Network: ScannerBrowser {
        let scanners: [SimulatedScanner]
        /// How long each may take to answer: short only where one is silent.
        let wait: Duration
        func browse(timeout: Duration, stopWhen: @escaping @Sendable (DiscoveredScanner) -> Bool) async throws
            -> [DiscoveredScanner] {
            var found: [DiscoveredScanner] = []
            for scanner in scanners {
                guard let answer = try? await ScannerDiscovery.find(using: scanner.transport, timeout: wait,
                                                                    interval: .milliseconds(50)) else { continue }
                found.append(answer)
                if stopWhen(answer) { break }
            }
            return found
        }
    }

    /// An app's tests can check that it never takes another scanner in place of the one its user chose.
    @Test func twoScannersOfOneModelAreToldApart() async throws {
        let mine = SimulatedScanner(), other = SimulatedScanner()
        await other.setMACAddress([0x02, 0x53, 0x53, 0, 0, 0x02])
        await other.setIPAddress([192, 0, 2, 21])
        let saved = try await ScannerDiscovery.find(using: mine.transport, timeout: .seconds(10),
                                                    interval: .milliseconds(50)).remembered
        await mine.setIPAddress([192, 0, 2, 22])  // it moved, and the other one now has its address
        await other.setIPAddress([192, 0, 2, 20])
        func locate(wait: Duration) async throws -> DiscoveredScanner {
            try await ScannerDiscovery.locateSelected(saved, addressTimeout: .seconds(10),
                                                      transport: { _ in other.transport },
                                                      browser: Network(scanners: [other, mine], wait: wait))
        }
        let found = try await locate(wait: .seconds(10))
        #expect(found.host == "192.0.2.22")
        #expect(found.remembered.identity == saved.identity)
        await mine.setSilent(true)
        await #expect(throws: ScannerError.selectedScannerNotFound) { try await locate(wait: .milliseconds(200)) }
        #expect(await other.events.isEmpty)
    }

    /// An app's tests can check which notice ports its standby binds, and what a restart of the scanner does.
    @Test func standbyWithoutTheStartupPortBindsOnePortAndMissesTheLid() async throws {
        let scanner = SimulatedScanner()
        let found = try await ScannerDiscovery.find(using: scanner.transport, timeout: .seconds(10),
                                                    interval: .milliseconds(50))
        var configuration = WiFiScanner.Configuration(clientMAC: Self.mac)
        configuration.heartbeatInterval = .milliseconds(20)
        let client = WiFiScanner(transport: scanner.transport, scanner: found, configuration: configuration)
        let seen = Seen()
        let task = Task {
            for try await event in await client.standby(noticePort: 0, listensForStartupNotice: false) {
                await seen.add(event)
            }
        }
        try await until { await seen.listening }
        let bound = await scanner.boundNoticePorts
        #expect(bound.count == 1 && !bound.contains(VENS.startupNoticePort))
        await scanner.openLid()
        try await Task.sleep(for: .milliseconds(100))
        // Nothing registered again: the app has to find the scanner and stand by anew.
        #expect(await scanner.registeredMAC == nil)
        task.cancel()
        _ = await task.result
        await client.waitUntilIdle()
        #expect(await scanner.boundNoticePorts == bound)
    }

    @Test func anIX500StandsByScansAPressAndAHoldAndReleases() async throws {
        let scanner = SimulatedScanner()
        await scanner.setModel("ScanSnap iX500")
        let found = try await ScannerDiscovery.find(using: scanner.transport, timeout: .seconds(10),
                                                    interval: .milliseconds(50))
        var configuration = WiFiScanner.Configuration(clientMAC: Self.mac)
        configuration.nextSheetTimeout = .milliseconds(100)
        configuration.pollInterval = .milliseconds(5)
        configuration.heartbeatInterval = .milliseconds(20)
        let client = WiFiScanner(transport: scanner.transport, scanner: found, configuration: configuration)
        let press = WiFiScanner.ButtonScan.iX500(.init(resolution: 150))
        let hold = WiFiScanner.ButtonScan.iX500(.init(resolution: 300, pageSize: .longPage))

        let seen = Seen()
        let task = Task {
            for try await event in await client.standby(scanOnButton: press, onHold: hold, noticePort: 0) {
                await seen.add(event)
            }
        }
        try await until { await seen.listening }
        #expect(await scanner.registeredMAC == Self.mac)
        await scanner.setDuplexSheets([(front: Self.jpeg, back: Self.jpeg)])
        await scanner.pressScanButton()
        try await until { await seen.ended == 1 }
        await scanner.setDuplexSheets([(front: Self.jpeg, back: Self.jpeg)])
        await scanner.pressScanButton(held: true)
        try await until { await seen.ended == 2 }
        task.cancel()
        _ = await task.result
        await client.waitUntilIdle()

        #expect(await seen.starts.map { [$0.longPage, $0.held] } == [[false, false], [true, true]])
        #expect(await seen.pages == 4)  // front and back of each sheet
        #expect(await scanner.heartbeats > 0)
        #expect(await scanner.registeredMAC == nil)
        #expect(await scanner.events.last == "release")
    }

    @Test func anIX1500ScansAHeldButtonWithItsHoldSettings() async throws {
        var status = FakeIX1500.status(chosen: [UInt8](repeating: 0, count: 8))
        status[4] = 0x21  // a hold
        let scanner = FakeIX1500(status: status, profileList: nil, notices: [FakeIX1500.scanNotice(counter: 1)],
                                 sheets: 2)
        var configuration = IX1500Scanner.Configuration(identity: .generate(name: "Tests"), profiles: [])
        configuration.mode = .scanButton
        configuration.statusInterval = .milliseconds(10)
        let client = IX1500Scanner(transport: scanner, configuration: configuration)
        let hold = VENS.ScanParameters(resolution: 600, pageSize: .longPage)

        var held: Bool?
        var pages = 0
        for try await event in await client.standby(onHold: hold) {
            if case .scanStarted(_, _, let wasHeld) = event { held = wasHeld }
            if case .page = event { pages += 1 }
            if case .scanEnded(let error) = event {
                #expect(error == nil)
                break
            }
        }
        await client.waitUntilIdle()

        #expect(held == true)
        #expect(pages == 4)
        #expect(scanner.sheetsFed == 2)
        // At 600 dpi the iX1500 takes no long page: it is sent the automatic size, uncropped.
        #expect(scanner.dataOut[0xD4] == SSNR.parameterBlock(SSNR.wiFiParameters(hold)))
        #expect(SSNR.wiFiParameters(hold).pageSize == .automatic)
    }
}
