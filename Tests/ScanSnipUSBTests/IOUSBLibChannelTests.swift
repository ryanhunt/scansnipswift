#if os(macOS)
import Foundation
import Testing
import ScanSnipProtocol
import ScanSnipScanner
@testable import ScanSnipUSB

/// Bulk pipes that behave as a ScanSnap on USB by running each command on a simulated scanner: they take the 31-byte
/// command block and any data out, then answer the reads with the data in and the 13-byte status packet. A channel's
/// own framing runs on top (`IOUSBLibChannel(pipes:)`), so `USBScanner` goes through it as on hardware.
///
/// The pipes see no data-in length, so the first read's length stands for it (`BulkCommand` reads all the data in
/// at once when no `maximumTransfer` is given). A first read of 13 bytes that the simulator answers with no data is
/// the status read of a command without data in. Data the simulator sends past the length asked for is dropped, as
/// a scanner honours the allocation length.
final class SimulatedPipes: InterfacePipes, @unchecked Sendable {
    private let device: any SCSIChannel
    private let lock = NSLock()
    private var cdb: [UInt8]?
    private var output: [UInt8] = []
    private var answered = false
    private var queued: [UInt8] = []
    /// Bytes `flush()` found left on the device, read back as zeros until drained.
    private var leftover = 0
    private var _stallClears = 0
    private var _closes = 0

    init(_ device: any SCSIChannel) {
        self.device = device
    }

    var stallClears: Int { lock.withLock { _stallClears } }
    var closes: Int { lock.withLock { _closes } }

    func write(_ bytes: [UInt8], timeout: TimeInterval) throws {
        lock.withLock {
            if let block = FujitsuUSB.cdb(inCommandBlock: bytes) {
                cdb = block
                output = []
                answered = false
                queued = []
            } else {
                output += bytes
            }
        }
    }

    func read(_ length: Int, timeout: TimeInterval) throws -> [UInt8] {
        let pending: (cdb: [UInt8], output: [UInt8])? = lock.withLock {
            if leftover > 0 { return nil }
            guard let cdb, !answered else { return nil }
            answered = true
            return (cdb, output)
        }
        if let pending {
            let device = device
            let result = try wait { try await device.run(pending.cdb, output: pending.output, inputLength: length,
                                                        timeout: .seconds(timeout)) }
            let data = Array(result.data.prefix(length))
            lock.withLock { queued = data + result.status.bytes }
            // A data phase the simulator answered with nothing ends with an empty transfer; with no data, a 13-byte
            // first read was the status read.
            if data.isEmpty && length != FujitsuUSB.statusPacketLength { return [] }
        }
        return try lock.withLock {
            if leftover > 0 {
                let count = min(leftover, length)
                leftover -= count
                return [UInt8](repeating: 0, count: count)
            }
            guard !queued.isEmpty else { throw ScannerError.timedOut("simulated read") }
            let chunk = Array(queued.prefix(length))
            queued.removeFirst(chunk.count)
            if queued.isEmpty { cdb = nil }
            return chunk
        }
    }

    func clearStalls() {
        let device = device
        let dropped = (try? wait { await device.flush() }) ?? 0
        lock.withLock {
            _stallClears += 1
            leftover += dropped
        }
    }

    func close() {
        lock.withLock { _closes += 1 }
    }

    /// Runs `body` on Swift's threads and blocks this one (the channel's queue) until it returns.
    private func wait<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
        let box = ResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        Task {
            do { box.result = .success(try await body()) } catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try box.result!.get()
    }
}

private final class ResultBox<T>: @unchecked Sendable {
    var result: Result<T, any Error>?
}

/// The channel a test runs `USBScanner` on: the simulator itself, or the simulator behind `IOUSBLibChannel`'s framing.
/// (`IOUSBHostChannel` frames with the same `BulkCommand`; its pipes are IOUSBHost's own objects, so only hardware
/// reaches it.)
enum ChannelUnderTest: String, CaseIterable, Sendable {
    case simulator
    case ioUSBLib

    func channel(_ device: any SCSIChannel) -> any SCSIChannel {
        switch self {
        case .simulator: device
        case .ioUSBLib: IOUSBLibChannel(pipes: SimulatedPipes(device))
        }
    }
}

/// Every `USBScanner` feature over each channel: info with the page count, the Wi-Fi MAC, scans, stopping, standby
/// (the Scan button and the iX1500's panel) and recover with its flush.
@Suite struct BothChannelsTests {
    private func configuration() -> USBScanner.Configuration {
        var configuration = USBScanner.Configuration(resolution: 150)
        configuration.firstSheetTimeout = patience
        configuration.nextSheetTimeout = endOfScanWait
        configuration.pollInterval = .milliseconds(1)
        configuration.buttonPollInterval = .milliseconds(1)
        configuration.buttonReleaseWait = .seconds(10)
        configuration.buttonSheetTimeout = patience
        return configuration
    }

    private func pages(_ scanner: USBScanner) async throws -> [USBScanner.Page] {
        var pages: [USBScanner.Page] = []
        for try await page in await scanner.scan() { pages.append(page) }
        return pages
    }

    @Test(arguments: ChannelUnderTest.allCases)
    func readInfoWithThePageCount(_ under: ChannelUnderTest) async throws {
        let device = SimulatedUSBScanner(sheets: [])
        var configuration = configuration()
        configuration.model = .iX500
        let info = try await USBScanner(channel: under.channel(device), configuration: configuration).readInfo()
        #expect(info.hardwareStatus.count == 0x20)
        #expect(info.limits?.resolutions == 50...600)
        #expect(info.pageCount?.total == 3419)
        #expect(await device.dataOut.contains(FujitsuUSB.PageCount.request))
    }

    @Test(arguments: ChannelUnderTest.allCases)
    func readsTheWiFiMACAddress(_ under: ChannelUnderTest) async throws {
        let device = SimulatedSetupScanner()
        let mac = try await USBScanner(channel: under.channel(device)).readWiFiMACAddress()
        #expect(mac == [0x02, 0x00, 0x5E, 0x10, 0x00, 0x01])
        #expect(await device.sent == ["SETUP NET START ", "SETUP NET CMD   7", "SETUP NET END   "])
    }

    @Test func ricohIX100FamilyCannotInheritCheckedWrites() async throws {
        let device = SimulatedUSBScanner(sheets: [70])
        let channel = IOUSBLibChannel(pipes: SimulatedPipes(device), model: .iX110)
        var config = configuration()
        config.model = .iX100
        let scanner = USBScanner(channel: channel, configuration: config)
        await #expect(throws: ScannerError.self) { _ = try await scanner.rename(to: "Front-desk") }
        #expect(await device.dataOut.isEmpty)
        let pages = try await pages(scanner)
        #expect(pages.map(\.height) == [70])
    }

    @Test(arguments: ChannelUnderTest.allCases)
    func scansAnIX100Sheet(_ under: ChannelUnderTest) async throws {
        // 70 lines: a full read, then a padded last read with CHECK CONDITION and end of medium.
        let device = SimulatedUSBScanner(sheets: [70])
        let pages = try await pages(USBScanner(channel: under.channel(device), configuration: configuration()))
        #expect(pages.map(\.height) == [70])
        #expect(pages.map { Array($0.data) } == (await device.uprightPages))
    }

    @Test(arguments: ChannelUnderTest.allCases)
    func scansBothSidesOfIX500Sheets(_ under: ChannelUnderTest) async throws {
        let device = SimulatedIX500(sheets: [300, 120], noisy: true)
        let pages = try await pages(USBScanner(channel: under.channel(device), configuration: configuration()))
        #expect(pages.map(\.height) == [300, 300, 120, 120])
        let expected = await device.expectedJPEGs
        #expect(pages.map { [UInt8]($0.data) } == expected.flatMap { [$0[.front]!, $0[.back]!] })
    }

    @Test(arguments: ChannelUnderTest.allCases)
    func stoppingEjectsTheSheetLeft(_ under: ChannelUnderTest) async throws {
        let device = SimulatedIX500(sheets: [10, 10, 10])
        var configuration = configuration()
        configuration.maximumSheets = 1
        let pages = try await pages(USBScanner(channel: under.channel(device), configuration: configuration))
        #expect(pages.count == 2)
        #expect(Array(await device.cdbs.suffix(2)) == [FujitsuUSB.Command.halt, FujitsuUSB.Command.cancel])
        #expect(await device.ejected == 1)
    }

    @Test(arguments: ChannelUnderTest.allCases)
    func aButtonPressScans(_ under: ChannelUnderTest) async throws {
        let device = SimulatedIX500(sheets: [40])
        await device.pressButton([0, 0, 0x01, 0])
        let scanner = USBScanner(channel: under.channel(device), configuration: configuration())
        var events: [String] = []
        for try await event in await scanner.standby(scanOnButton: true) {
            switch event {
            case .button(let button): events.append("\(button)")
            case .page(let page): events.append("page \(page.sheet) \(page.side)")
            case .scanEnded(let error): events.append(error.map { "ended: \($0)" } ?? "ended")
            default: break
            }
            if events.last?.hasPrefix("ended") == true { break }
        }
        await scanner.waitUntilIdle()
        #expect(events == ["pressed", "page 0 front", "page 0 back", "ended"])
    }

    @Test(arguments: ChannelUnderTest.allCases)
    func anIX1500TileTapScans(_ under: ChannelUnderTest) async throws {
        let identity = IX1500Scanner.Identity(mac: [0x02, 0x10, 0x20, 0x30, 0x40, 0x50],
                                              userID: "0123456789ABCDEF0123456789ABCDEF", hostPort: 55266,
                                              name: "Desk", colorID: 4)
        let ourHostID = SSNR.hostIDText(mac: identity.mac)
        let tile = SSNR.PanelProfile(id: "0123456789ABCDEF0123456789ABCD01", name: "Desk", iconID: 69)
        let device = SimulatedIX500(sheets: [40], product: "ScanSnap iX1500", revision: "AB00")
        await device.setPanel(SimulatedPanel(users: [.init(name: "Home", hostID: "0000a1b2c3d4e5f6"),
                                                     .init(name: "Desk", hostID: ourHostID, colorID: 4)],
                                             chosen: ourHostID))
        var configuration = configuration()
        configuration.panelUser = .init(identity: identity, profiles: [tile])
        let scanner = USBScanner(channel: under.channel(device), configuration: configuration)
        var events: [String] = []
        for try await event in await scanner.standby() {
            switch event {
            case .panelUserChosen(true):
                events.append("ours chosen")
                await device.tap(.init(id: tile.id, name: tile.name, userID: identity.userID), reads: [0, 0x01])
            case .tile(let profile): events.append("tile \(profile?.name ?? "none")")
            case .page(let page): events.append("page \(page.sheet) \(page.side)")
            case .scanEnded(let error): events.append(error.map { "ended: \($0)" } ?? "ended")
            default: break
            }
            if events.last?.hasPrefix("ended") == true { break }
        }
        await scanner.waitUntilIdle()
        #expect(events == ["ours chosen", "tile Desk", "page 0 front", "page 0 back", "ended"])
        #expect(await device.panelModes == [0x06, 0x07, 0x16, 0x17, 0x06, 0x04, 0x05, 0x07])
    }

    @Test(arguments: ChannelUnderTest.allCases)
    func recoverFlushesWhatWasLeftQueued(_ under: ChannelUnderTest) async throws {
        let leftover = SimulatedUSBScanner.sense(key: 0, endOfMedium: true, incorrectLength: true, information: 0x1234)
        let device = StuckScanner(queued: 260_000, pendingSense: leftover)
        let recovery = try await USBScanner(channel: under.channel(device)).recover()
        #expect(recovery.bytesDropped == 260_000)
        #expect(recovery.pendingSense?.information == 0x1234)
        #expect(await device.log == ["flush", "00", "03", "12", "12", "c2"])
    }
}

@Suite struct IOUSBLibChannelTests {
    @Test func flushClearsBothPipesThenDrains() async throws {
        let pipes = SimulatedPipes(StuckScanner(queued: 3 << 20))
        let channel = IOUSBLibChannel(pipes: pipes)
        #expect(await channel.flush() == 3 << 20)
        #expect(pipes.stallClears == 1)
    }

    @Test func aClosedChannelRefusesCommandsAndClosesItsPipesOnce() async throws {
        let pipes = SimulatedPipes(SimulatedUSBScanner(sheets: []))
        let channel = IOUSBLibChannel(pipes: pipes)
        _ = try await channel.run(FujitsuUSB.Command.testUnitReady, output: [], inputLength: 0, timeout: .seconds(1))
        await channel.close()
        await channel.close()
        #expect(pipes.closes == 1)
        await #expect(throws: ScannerError.connectionClosed("USB channel closed")) {
            try await channel.run(FujitsuUSB.Command.testUnitReady, output: [], inputLength: 0, timeout: .seconds(1))
        }
        #expect(await channel.flush() == 0)
        #expect(pipes.stallClears == 0)
    }

    @Test func transferErrors() {
        #expect(IOUSBLibChannel.transferError("USB read", Int32(bitPattern: 0xE000_4051)) == .timedOut("USB read"))
        #expect(IOUSBLibChannel.transferError("USB read", Int32(bitPattern: 0xE000_02D6)) == .timedOut("USB read"))
        for code: UInt32 in [0xE000_02C0, 0xE000_02D9, 0xE000_02ED, 0xE000_02EB] {
            guard case .connectionClosed = IOUSBLibChannel.transferError("USB write", Int32(bitPattern: code)) else {
                Issue.record("\(String(code, radix: 16)) should be a closed connection")
                continue
            }
        }
        #expect(IOUSBLibChannel.transferError("USB write", Int32(bitPattern: 0xE000_02BC))
                == .network("USB write failed (0xe00002bc)"))
    }

    @Test func openErrorsNameTheCause() {
        guard case .network(let held) = IOUSBLibChannel.openError(Int32(bitPattern: 0xE000_02C5), step: .open),
              case .network(let refused) = IOUSBLibChannel.openError(Int32(bitPattern: 0xE000_02E2),
                                                                     step: .open),
              case .network(let noPipes) = IOUSBLibChannel.openError(Int32(bitPattern: 0xE000_02F0),
                                                                     step: .endpoints) else {
            Issue.record("open errors should be network errors")
            return
        }
        #expect(held.contains("ScanSnap Home"))
        #expect(refused.contains("com.apple.security.device.usb"))
        #expect(noPipes == "the USB interface has no bulk endpoints")
    }
}

/// Which macOS transport `USBChannel.open` uses.
@Suite struct USBTransportChoiceTests {
    @Test func ricohDiscoveryUsesTheVendorProductPair() {
        for (product, model): (UInt16, ScanSnapModel) in [(0x031A, .iX2500), (0x03E3, .iX2400)] {
            #expect(USBRegistry.matches(vendor: 0x05CA, product: product, interface: 0))
            #expect(!USBRegistry.matches(vendor: 0x04C5, product: product, interface: 0))
            #expect(!USBRegistry.matches(vendor: 0x05CA, product: product, interface: 1))
            #expect(USBChannel.Connected(vendorID: 0x05CA, productID: product, locationID: 0).model == model)
        }
        #expect(!USBRegistry.matches(vendor: 0x05CA, product: 0x159F, interface: 0))
        #expect(USBChannel.Connected(productID: 0x159F, locationID: 0).model == .iX1500)
    }

    /// Opens with `transport`, `failures` saying what each transport throws, and returns what opened and the order
    /// tried.
    private func open(_ transport: USBTransport, sandboxed: Bool,
                      failures: [USBTransport: any Error] = [:]) -> (Result<USBTransport, ScannerError>, [USBTransport]) {
        var tried: [USBTransport] = []
        let result: Result<USBTransport, ScannerError>
        do {
            result = .success(try USBChannel.open(transport: transport, sandboxed: sandboxed) { chosen in
                tried.append(chosen)
                if let failure = failures[chosen] { throw failure }
                return chosen
            })
        } catch let error as ScannerError {
            result = .failure(error)
        } catch {
            Issue.record("unexpected \(error)")
            result = .failure(.network("unexpected"))
        }
        return (result, tried)
    }

    private let refused = USBChannel.NotPermitted(error: .network("cannot open the USB interface: not permitted"))

    @Test func automaticTakesIOUSBLibInTheSandbox() throws {
        let (result, tried) = open(.automatic, sandboxed: true)
        #expect(try result.get() == .ioUSBLib)
        #expect(tried == [.ioUSBLib])
        #expect(USBChannel.firstChoice(sandboxed: true) == .ioUSBLib)
    }

    @Test func automaticTakesIOUSBHostOutsideTheSandbox() throws {
        let (result, tried) = open(.automatic, sandboxed: false)
        #expect(try result.get() == .ioUSBHost)
        #expect(tried == [.ioUSBHost])
        #expect(USBChannel.firstChoice(sandboxed: false) == .ioUSBHost)
    }

    @Test func automaticFallsBackToIOUSBLibWhenIOUSBHostIsNotPermitted() throws {
        let (result, tried) = open(.automatic, sandboxed: false, failures: [.ioUSBHost: refused])
        #expect(try result.get() == .ioUSBLib)
        #expect(tried == [.ioUSBHost, .ioUSBLib])
    }

    @Test func automaticDoesNotFallBackOnOtherErrors() {
        let (result, tried) = open(.automatic, sandboxed: false,
                                   failures: [.ioUSBHost: ScannerError.network("no ScanSnap on USB")])
        #expect(throws: ScannerError.network("no ScanSnap on USB")) { try result.get() }
        #expect(tried == [.ioUSBHost])
    }

    @Test func aTransportNamedIsTheOnlyOneTried() throws {
        let (host, hostTried) = open(.ioUSBHost, sandboxed: true, failures: [.ioUSBHost: refused])
        #expect(throws: refused.error) { try host.get() }
        #expect(hostTried == [.ioUSBHost])
        let (lib, libTried) = open(.ioUSBLib, sandboxed: false)
        #expect(try lib.get() == .ioUSBLib)
        #expect(libTried == [.ioUSBLib])
    }

    /// What IOUSBHost threw in the App Sandbox (iX1500, macOS 27.2, 2026-12-12): `kIOReturnInternalError` in its own
    /// domain, with no underlying error. `kIOReturnNotPermitted` counts too, in the error or under it.
    @Test func theSandboxsRefusalIsRecognised() {
        let seen = NSError(domain: "IOUSBHostErrorDomain", code: Int(Int32(bitPattern: 0xE000_02C9)))
        let direct = NSError(domain: NSOSStatusErrorDomain, code: Int(Int32(bitPattern: 0xE000_02E2)))
        let unsigned = NSError(domain: "IOUSBHostErrorDomain", code: 0xE000_02E2)
        let wrapped = NSError(domain: "IOUSBHostErrorDomain", code: 1, userInfo: [NSUnderlyingErrorKey: direct])
        #expect(USBChannel.isRefusal(seen))
        #expect(USBChannel.isRefusal(direct))
        #expect(USBChannel.isRefusal(unsigned))
        #expect(USBChannel.isRefusal(wrapped))
    }

    /// An error carrying exclusive access (ScanSnap Home holding the scanner), no device, or the generic error is not
    /// the sandbox's refusal: no IOUSBLib attempt.
    @Test func otherOpenFailuresAreNotARefusal() {
        for code: UInt32 in [0xE000_02C5, 0xE000_02C0, 0xE000_02BC] {
            #expect(!USBChannel.isRefusal(NSError(domain: "IOUSBHostErrorDomain", code: Int(Int32(bitPattern: code)))))
        }
    }

    @Test func theTestRunnerIsNotSandboxed() {
        #expect(!USBChannel.isSandboxed)
        #expect(USBChannel.automaticTransport == .ioUSBHost)
    }
}
#endif
