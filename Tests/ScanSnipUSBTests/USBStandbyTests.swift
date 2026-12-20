import Foundation
import Testing
import ScanSnipProtocol
import ScanSnipScanner
@testable import ScanSnipUSB

/// The Scan button over USB: hardware status byte 4 as the iX500 showed it (2026-12-05). A press is `01` for one
/// read as the button is let go; a hold is `20` while still down, `21` as it is let go, then `00`.
@Suite struct USBStandbyTests {
    /// Waits for something the simulator will do are `patience`: they end as soon as it does. A press with an empty
    /// feeder passes `buttonSheetTimeout: emptyFeederWait`, because that wait has to run out.
    private func configuration(buttonSheetTimeout: Duration = patience) -> USBScanner.Configuration {
        var configuration = USBScanner.Configuration(resolution: 150)
        configuration.pollInterval = .milliseconds(1)
        configuration.buttonPollInterval = .milliseconds(1)
        // Ends as soon as the button reads released, so it can be long: 200 ms ran out on a loaded CI runner
        // before the simulator's few status reads were polled, and the hold scanned before it was let go.
        configuration.buttonReleaseWait = .seconds(10)
        configuration.buttonSheetTimeout = buttonSheetTimeout
        configuration.nextSheetTimeout = patience  // a button scan never waits for it (see aButtonScanEndsWhenTheFeederEmpties)
        return configuration
    }

    /// A short name for each event, for comparing sequences.
    private func name(_ event: USBScanner.StandbyEvent) -> String? {
        switch event {
        case .standingBy: "standing by"
        case .hardwareStatus: nil
        case .button(let button): "\(button)"
        case .scanStarted(let longPage): longPage ? "long scan" : "scan"
        case .page(let page): "page \(page.sheet) \(page.side)"
        case .scanEnded(let error): error.map { "ended: \($0)" } ?? "ended"
        case .recovered: "recovered"
        case .panelUserChosen, .profilesWritten, .tile: nil
        }
    }

    /// Stands by, collecting events until `done` says so, then drops the stream and waits for the clean-up.
    private func standby(_ scanner: USBScanner, scanOnButton: Bool = true,
                         until done: ([USBScanner.StandbyEvent]) -> Bool) async throws -> [USBScanner.StandbyEvent] {
        var events: [USBScanner.StandbyEvent] = []
        for try await event in await scanner.standby(scanOnButton: scanOnButton) {
            events.append(event)
            if done(events) { break }
        }
        await scanner.waitUntilIdle()
        return events
    }

    private func ended(_ count: Int) -> ([USBScanner.StandbyEvent]) -> Bool {
        { events in events.filter { if case .scanEnded = $0 { true } else { false } }.count == count }
    }

    /// An S1500 (not checked on hardware): byte 4 of its 12-byte status, as Scan's profile reads it.
    @Test func aPressScansAnS1500() async throws {
        let device = SimulatedS1500(sheets: [.init(6)])
        await device.pressButton([0, 0x01, 0])
        let scanner = USBScanner(channel: device, configuration: configuration())
        let events = try await standby(scanner, until: ended(1))
        #expect(events.compactMap(name) == ["standing by", "pressed", "scan", "page 0 front", "page 0 back", "ended"])
        #expect(await device.statusLengths.allSatisfy { $0 == 12 })
    }

    @Test func aPressScansTheFeeder() async throws {
        let device = SimulatedIX500(sheets: [40, 30])
        await device.pressButton([0, 0, 0x01, 0])
        let scanner = USBScanner(channel: device, configuration: configuration())
        let events = try await standby(scanner, until: ended(1))
        #expect(events.compactMap(name) == ["standing by", "pressed", "scan", "page 0 front", "page 0 back",
                                            "page 1 front", "page 1 back", "ended"])
        // The normal window, 14.86 in (2228 lines at 150 dpi, 0x45A0).
        #expect(await device.windowLengths == [0x45A0, 0x45A0])
        let pages = events.compactMap { if case .page(let page) = $0 { page } else { nil } }
        #expect(pages.map(\.height) == [40, 40, 30, 30])
        // The job ended as a scan's does: a feed answered 3/80/03.
        #expect(Array(await device.opcodes.suffix(2)) == [0x31, 0x03])
    }

    /// The button's scan asks the iX500 to crop to the paper as `scan()` does (page `3C` `80 80 80 80`), and Home's
    /// pages when `cropsToPaper` is off.
    @Test func aButtonScanCropsLikeScan() async throws {
        for (crops, expected) in [(true, FujitsuUSB.DuplexJPEGWindow.croppingModePages),
                                  (false, FujitsuUSB.DuplexJPEGWindow.modePages)] {
            let device = SimulatedIX500(sheets: [40])
            await device.pressButton([0, 0, 0x01, 0])
            var configuration = configuration()
            configuration.cropsToPaper = crops
            _ = try await standby(USBScanner(channel: device, configuration: configuration), until: ended(1))
            let sent = await device.dataOut.filter { $0.count >= 6 && $0[0..<4] == [0, 0, 0, 0] && (0x34...0x3C).contains($0[4]) }
            #expect(sent == expected)
        }
    }

    @Test func aHoldScansAnIX500AsALongPage() async throws {
        // Over 14.86 in at 150 dpi (2228 lines): only the long window holds it.
        let device = SimulatedIX500(sheets: [3000])
        await device.pressButton([0, 0x20, 0x20, 0x20, 0x21, 0])
        let scanner = USBScanner(channel: device, configuration: configuration())
        let events = try await standby(scanner, until: ended(1))
        #expect(events.compactMap(name) == ["standing by", "held", "long scan", "page 0 front", "page 0 back", "ended"])
        // 863 mm at 150 dpi: 5096 lines, 0x9F40 in 1/1200 in.
        #expect(await device.windowLengths == [0x9F40])
        let pages = events.compactMap { if case .page(let page) = $0 { page } else { nil } }
        #expect(pages.map(\.height) == [3000, 3000])
    }

    /// The scan waits for the button to be let go, as the Wi-Fi notice does.
    @Test func aHoldScansOnlyOnceLetGo() async throws {
        let device = SimulatedIX500(sheets: [10])
        // The first status read is the Cloud-wait check, before standing by.
        await device.pressButton([0, 0x20, 0x20, 0x20, 0x20, 0x21, 0])
        let events = try await standby(USBScanner(channel: device, configuration: configuration()), until: ended(1))
        let held = try #require(events.firstIndex { if case .button(.held) = $0 { true } else { false } })
        let released = try #require(events.firstIndex {
            if case .hardwareStatus(let status) = $0 { status[4] == 0 } else { false }
        })
        #expect(released < held)
        #expect(events.compactMap(name).prefix(3) == ["standing by", "held", "long scan"])
    }

    /// A button that never reads released: one scan, however long the bit stays set, and none after.
    @Test func aBitLeftSetIsOnePress() async throws {
        let device = SimulatedIX500(sheets: [10])
        await device.pressButton([0] + [UInt8](repeating: 0x01, count: 600))
        let scanner = USBScanner(channel: device, configuration: configuration())
        let events = try await standby(scanner) { events in
            guard events.contains(where: { if case .scanEnded = $0 { true } else { false } }) else { return false }
            if case .hardwareStatus(let status) = events.last { return status[4] == 0 }
            return false
        }
        #expect(events.compactMap(name) == ["standing by", "pressed", "scan", "page 0 front", "page 0 back", "ended"])
    }

    /// A hold never let go within the wait still scans, and needs a release before the next press.
    @Test func aHoldNeverLetGoScansAfterTheWait() async throws {
        let device = SimulatedIX500(sheets: [10])
        await device.pressButton([0] + [UInt8](repeating: 0x20, count: 2000))
        var configuration = configuration()
        // A wait that has to run out: over before 2000 polls of at least 1 ms each, and the slower the polls the
        // surer that is.
        configuration.buttonReleaseWait = .milliseconds(200)
        let events = try await standby(USBScanner(channel: device, configuration: configuration), until: ended(1))
        #expect(events.compactMap(name) == ["standing by", "held", "long scan", "page 0 front", "page 0 back", "ended"])
    }

    @Test func aPressWithAnEmptyFeederReportsNoSheetAndStandsByAgain() async throws {
        let device = SimulatedIX500(sheets: [])
        await device.pressButton([0, 0x01, 0])
        let scanner = USBScanner(channel: device, configuration: configuration(buttonSheetTimeout: emptyFeederWait))
        var pressedAgain = false
        var events: [USBScanner.StandbyEvent] = []
        for try await event in await scanner.standby() {
            events.append(event)
            if case .scanEnded = event, !pressedAgain {
                pressedAgain = true
                await device.addSheets([10])
                // Released first: a press is taken only after the button has read released.
                await device.pressButton([0, 0x01, 0])
            }
            if ended(2)(events) { break }
        }
        await scanner.waitUntilIdle()
        #expect(events.compactMap(name) == ["standing by", "pressed", "scan", "ended: \(ScannerError.noSheet)",
                                            "pressed", "scan", "page 0 front", "page 0 back", "ended"])
        // Nothing was fed for the first press.
        #expect(await device.cdbs.filter { $0 == FujitsuUSB.Command.feed }.count == 2)
    }

    /// The iX100 has no long page over USB: a hold scans as a press. Its ScanSnap Cloud wait is ended while standing
    /// by, so the button comes here, and started again afterwards.
    @Test func anIX100HoldScansAsAPressOutOfTheCloudWait() async throws {
        let device = SimulatedUSBScanner(sheets: [], pollsBeforeLoaded: 0)
        await device.setCloudMode(true)
        await device.pressButton([0, 0x20, 0x21, 0])
        await device.loadSheet(lines: 20)
        // This double has no standard INQUIRY response. Supply the selected model explicitly.
        var settings = configuration()
        settings.model = .iX100
        let events = try await standby(USBScanner(channel: device, configuration: settings), until: ended(1))
        #expect(events.compactMap(name) == ["standing by", "held", "scan", "page 0 front", "ended"])
        #expect(await device.cloudMode)
        // Page 2C ended the wait before standing by and set it back to 7 at the end.
        let pages2C = await device.dataOut.filter { $0.count > 6 && $0[4] == 0x2C }.map { $0[6] }
        #expect(pages2C.last == 7 && pages2C.dropLast().allSatisfy { $0 != 7 } && pages2C.count > 1)
    }

    /// A press scans what is in the feeder and ends once it is empty, without the next-sheet wait: a sheet put in
    /// for the next press was pulled in during that wait (iX500, 2026-12-05).
    @Test func aButtonScanEndsWhenTheFeederEmpties() async throws {
        let device = SimulatedIX500(sheets: [10])
        await device.pressButton([0, 0x01, 0])
        // A sheet for the next press arrives just after the status read that finds the feeder empty. A scan that
        // waited for another sheet (`nextSheetTimeout` is `patience`) would read it and feed it; this one must not.
        await device.putInAfterAnEmptyRead([10])
        let events = try await standby(USBScanner(channel: device, configuration: configuration()), until: ended(1))
        #expect(events.compactMap(name) == ["standing by", "pressed", "scan", "page 0 front", "page 0 back", "ended"])
        // The sheet that arrived after the empty read was not fed (ending the job may eject it, as on hardware).
        #expect(await device.cdbs.filter { $0 == FujitsuUSB.Command.feed }.count == 1)
    }

    @Test func aFailedStatusReadIsRetried() async throws {
        let device = SimulatedIX500(sheets: [10])
        await device.pressButton([0, 0, 0x01, 0])
        await device.failStatusReads(afterReads: 2, count: 2)
        let events = try await standby(USBScanner(channel: device, configuration: configuration()), until: ended(1))
        #expect(events.compactMap(name) == ["standing by", "recovered", "recovered", "pressed", "scan", "page 0 front",
                                            "page 0 back", "ended"])
    }

    @Test func threeFailedStatusReadsInARowEndStandingBy() async throws {
        let device = SimulatedIX500(sheets: [])
        await device.failStatusReads(afterReads: 2, count: 3)
        var names: [String] = []
        await #expect(throws: ScannerError.self) {
            for try await event in await USBScanner(channel: device, configuration: configuration()).standby() {
                if let name = name(event) { names.append(name) }
            }
        }
        #expect(names == ["standing by", "recovered", "recovered"])
    }

    @Test func withoutScanOnButtonPressesAreOnlyReported() async throws {
        let device = SimulatedIX500(sheets: [10])
        await device.pressButton([0, 0x01, 0, 0, 0x20, 0x21, 0])
        let events = try await standby(USBScanner(channel: device, configuration: configuration()), scanOnButton: false) {
            $0.filter { if case .button = $0 { true } else { false } }.count == 2
        }
        #expect(events.compactMap(name) == ["standing by", "pressed", "held"])
        #expect(!(await device.opcodes.contains(0x31)))
    }

    @Test func aScanCannotStartWhileStandingBy() async throws {
        let device = SimulatedIX500(sheets: [])
        let scanner = USBScanner(channel: device, configuration: configuration())
        for try await event in await scanner.standby() {
            guard case .standingBy = event else { continue }
            await #expect(throws: ScannerError.alreadyScanning) {
                for try await _ in await scanner.scan() {}
            }
            break
        }
        await scanner.waitUntilIdle()
    }
}

/// The iX1500's panel offers Scan only to a host holding a panel user; polling over USB saw no press (2026-12-06).
extension USBStandbyTests {
    @Test func anIX1500IsRefusedBeforeStandingBy() async throws {
        let device = SimulatedIX500(sheets: [10], product: "ScanSnap iX1500", revision: "AB00")
        let scanner = USBScanner(channel: device, configuration: configuration())
        await #expect(throws: ScannerError.self) {
            for try await event in await scanner.standby() {
                Issue.record("stood by: \(event)")
                break
            }
        }
        #expect(await !device.opcodes.contains(0xC2))
    }
}

extension USBStandbyTests {
    @Test func oneBatchStaysOnChosenChannelAndEndsAfterDuplex() async throws {
        let selected = SimulatedIX500(sheets: [42])
        let other = SimulatedIX500(sheets: [43])
        await other.pressButton([1])
        await selected.pressButton([0, 1, 0, 1])
        let scanner = USBScanner(channel: selected, configuration: configuration())
        var events: [String] = []
        for try await event in await scanner.standby(oneBatch: true) {
            if let value = name(event) { events.append(value) }
        }
        await scanner.waitUntilIdle()
        #expect(events == ["standing by", "pressed", "scan", "page 0 front", "page 0 back", "ended"])
        #expect(await other.opcodes.isEmpty)
        _ = try await scanner.readInfo()
    }

    @Test func unplugDuringStandbyEndsWithoutSwitchingChannels() async throws {
        let selected = SimulatedIX500(sheets: [])
        let scanner = USBScanner(channel: selected, configuration: configuration())
        await #expect(throws: ScannerError.self) {
            for try await event in await scanner.standby() {
                if case .standingBy = event { await selected.unplug() }
            }
        }
        await scanner.waitUntilIdle()
        await #expect(throws: ScannerError.self) { _ = try await scanner.readInfo() }
    }
}
