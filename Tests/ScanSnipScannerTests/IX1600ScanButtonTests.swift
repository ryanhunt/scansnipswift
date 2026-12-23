import Foundation
import Testing
@testable import ScanSnipScanner
@testable import ScanSnipTesting
import ScanSnipProtocol

/// Standing by on an iX1600, whose Scan was seen only in the hardware status, with no notice (facts from
/// Ariazonaa/lectoscan, `docs/protocol/ix1600-notes.md`): byte 4 bit 0 pulses, byte 14 bit 5 stays until a job ends.
@Suite struct IX1600ScanButtonTests {
    static let nobody = [UInt8](repeating: 0, count: 8)

    /// The events that matter here, in order.
    actor Log {
        var events: [String] = []
        func add(_ event: String) { events.append(event) }
        func count(_ event: String) -> Int { events.filter { $0 == event }.count }
    }

    func mobileClient(_ scanner: FakeIX1500) -> IX1500Scanner {
        var configuration = IX1500Scanner.Configuration(identity: IX1500ScanButtonTests.identity, profiles: [])
        configuration.mode = .scanButton
        configuration.statusInterval = .milliseconds(10)
        return IX1500Scanner(transport: scanner, configuration: configuration)
    }

    func watch(_ client: IX1500Scanner, into log: Log, oneBatch: Bool = false) -> Task<Void, any Error> {
        Task {
            for try await event in await client.standby(oneBatch: oneBatch) {
                let name: String? = switch event {
                case .connected: "connected"
                case .notice: "notice"
                case .scanButton: "button"
                case .page: "page"
                case .scanEnded(let error): error == nil ? "ended" : "failed"
                case .notOurProfile: "not ours"
                default: nil
                }
                if let name { await log.add(name) }
            }
        }
    }

    func stop(_ task: Task<Void, any Error>, _ client: IX1500Scanner) async throws {
        task.cancel()
        _ = await task.result
        await client.waitUntilIdle()
    }

    /// Several more status reads, so a press that was going to be taken has been.
    func moreStatusReads(_ scanner: FakeIX1500, _ count: Int = 8) async throws {
        let before = scanner.cdbOpcodes.filter { $0 == 0xC2 }.count
        try #require(await eventually { scanner.cdbOpcodes.filter { $0 == 0xC2 }.count >= before + count })
    }

    @Test func thePressMarksAreByte4Bit0AndByte14Bit5() {
        var status = [UInt8](repeating: 0, count: 0x30)
        #expect(SSNR.ScanRequest(status: status) == [])
        status[4] = 0x20  // left over from a hold
        status[14] = 0x40  // seen for a moment after ScanSnap Home's scan
        #expect(SSNR.ScanRequest(status: status) == [])
        status[4] = 0x21
        #expect(SSNR.ScanRequest(status: status) == .pulse)
        status[14] = 0x60
        #expect(SSNR.ScanRequest(status: status) == [.pulse, .pending])
        #expect(SSNR.ScanRequest(status: [0, 0, 0, 0]) == [])
    }

    @Test func eachPressWithoutANoticeScansOnce() async throws {
        let scanner = FakeIX1500(status: FakeIX1500.status(chosen: Self.nobody), profileList: nil, sheets: 1, model: .iX1600)
        let client = mobileClient(scanner)
        let log = Log()
        let task = watch(client, into: log)
        try #require(await eventually { await log.count("connected") == 1 })
        try await moreStatusReads(scanner)
        #expect(await log.events == ["connected"])

        scanner.pressScan()
        try #require(await eventually { await log.count("ended") == 1 })
        try await moreStatusReads(scanner)
        #expect(await log.events == ["connected", "button", "page", "page", "ended"])

        // The feeder is empty now, but the next press is answered too.
        scanner.pressScan()
        try #require(await eventually { await log.count("failed") == 1 })
        try await stop(task, client)
        #expect(await log.count("button") == 2)
        #expect(scanner.cdbOpcodes.filter { $0 == 0xD5 }.count == 2)
    }

    @Test func oneBatchEndsStandingByAfterAPress() async throws {
        let scanner = FakeIX1500(status: FakeIX1500.status(chosen: Self.nobody), profileList: nil, sheets: 1, model: .iX1600)
        let client = mobileClient(scanner)
        let log = Log()
        let task = watch(client, into: log, oneBatch: true)
        try #require(await eventually { await log.count("connected") == 1 })
        try await moreStatusReads(scanner)
        scanner.pressScan()
        // Checked first, so that a press nobody takes fails here instead of waiting for ever.
        try #require(await eventually { await log.count("ended") == 1 })
        try await task.value
        await client.waitUntilIdle()
        #expect(await log.events == ["connected", "button", "page", "page", "ended"])
        #expect(!scanner.isMobileRegistered)
    }

    /// Should an iX1600 send a notice as well, late, the press still scans once.
    @Test func aLateNoticeForTheSamePressDoesNotScanAgain() async throws {
        let box = Box()
        let scanner = FakeIX1500(status: FakeIX1500.status(chosen: Self.nobody), profileList: nil, sheets: 2,
                                 onFrontRead: { index in
            if index == 0 { box.scanner?.queueNotice(FakeIX1500.scanNotice(counter: 5)) }
        }, model: .iX1600)
        box.scanner = scanner
        let client = mobileClient(scanner)
        let log = Log()
        let task = watch(client, into: log)
        try #require(await eventually { await log.count("connected") == 1 })
        try await moreStatusReads(scanner)
        scanner.pressScan()
        try #require(await eventually { await log.count("notice") == 1 })
        try await moreStatusReads(scanner)
        try await stop(task, client)
        #expect(await log.count("button") == 1)
        box.scanner = nil
    }

    final class Box: @unchecked Sendable { weak var scanner: FakeIX1500? }

    /// Nobody may be at the scanner any more: a press from before standing by must not pull paper in.
    @Test func aPressFromBeforeStandingByFeedsNothing() async throws {
        let scanner = FakeIX1500(status: FakeIX1500.status(chosen: Self.nobody), profileList: nil, sheets: 1, model: .iX1600)
        scanner.pressScan()
        let client = mobileClient(scanner)
        let log = Log()
        let task = watch(client, into: log)
        try #require(await eventually { await log.count("connected") == 1 })
        try await moreStatusReads(scanner)
        try await stop(task, client)
        #expect(await log.events == ["connected"])
        #expect(scanner.sheetsFed == 0)
    }

    /// The iX1500 is unchanged: only its notice scans.
    @Test func theIX1500IgnoresTheStatusMarks() async throws {
        let scanner = FakeIX1500(status: FakeIX1500.status(chosen: Self.nobody), profileList: nil, sheets: 1)
        let client = mobileClient(scanner)
        let log = Log()
        let task = watch(client, into: log)
        try #require(await eventually { await log.count("connected") == 1 })
        try await moreStatusReads(scanner)
        scanner.pressScan()
        try await moreStatusReads(scanner)
        try await stop(task, client)
        #expect(await log.events == ["connected"])
    }

    /// As a panel user, a press asks which tile the panel shows, but only while our user is the chosen one: every
    /// host reads the same status.
    @Test(arguments: [true, false])
    func aPanelUserAnswersOnlyWhileChosen(chosen: Bool) async throws {
        let host = chosen ? IX1500PanelUserTests.ours : IX1500PanelUserTests.home
        let scanner = FakeIX1500(status: FakeIX1500.status(chosen: host),
                                 profileList: IX1500PanelUserTests.list(chosen: host), sheets: 1, model: .iX1600)
        let client = IX1500PanelUserTests().client(scanner)
        let log = Log()
        let task = watch(client, into: log)
        try #require(await eventually { await log.count("connected") == 1 })
        try await moreStatusReads(scanner)
        scanner.pressScan()
        // The fake names no tile, so the press is not ours and nothing feeds.
        if chosen { try #require(await eventually { await log.count("not ours") == 1 }) }
        try await moreStatusReads(scanner)
        try await stop(task, client)
        #expect(await log.events == (chosen ? ["connected", "button", "not ours"] : ["connected"]))
        #expect(scanner.sheetsFed == 0)
    }
}
