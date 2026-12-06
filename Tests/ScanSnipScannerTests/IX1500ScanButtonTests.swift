import Foundation
import Testing
@testable import ScanSnipScanner
import ScanSnipProtocol

/// `IX1500Scanner` in `.scanButton` mode, as the ScanSnap iOS app connects (captured 2026-12-06): a mode-1
/// registration with the name and no host ID, no JSON call at all, a scan on the Scan notice, and a release on leaving.
@Suite struct IX1500ScanButtonTests {
    static let identity = IX1500Scanner.Identity(mac: [0x02, 0x53, 0x53, 0, 0, 2], userID: String(repeating: "B", count: 32),
                                                 hostPort: 55275, name: "ScanSnip phone")

    /// The 48-byte Scan notice: kind 1 at 8, the counter at 16.
    static func scanNotice(counter: UInt8) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 48)
        bytes.replaceSubrange(0..<4, with: [0, 0, 0, 48])
        bytes.replaceSubrange(4..<8, with: SSNR.magic)
        bytes[11] = 1
        bytes[16] = counter
        return bytes
    }

    func client(_ scanner: FakeIX1500) -> IX1500Scanner {
        var configuration = IX1500Scanner.Configuration(identity: Self.identity, profiles: [])
        configuration.mode = .scanButton
        configuration.statusInterval = .milliseconds(10)
        return IX1500Scanner(transport: scanner, configuration: configuration)
    }

    @Test func registersInModeOneWithItsNameAndNoHostID() async throws {
        // Another user is chosen on the panel: the mode-1 registration does not wait for the panel.
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [1, 2, 3, 4, 5, 6, 7, 8]), profileList: nil)
        let client = client(scanner)
        // The stream lives only in this task: once it returns, the stream ends and the client leaves.
        let connected = Task { () -> Bool in
            for try await event in await client.standby() { if case .connected = event { return true } }
            return false
        }
        #expect(try await connected.value)

        let register = SSNR.ControlCommand.register.rawValue
        #expect(scanner.controlCommands.first == register)
        let body = try #require(scanner.controlBodies.first)
        #expect(body.count == 352)
        #expect(Array(body[4..<8]) == [0, 0, 0, 1])
        #expect(Array(body[18..<20]) == [0xD7, 0xEB])
        #expect(Array(body[76..<84]) == [UInt8](repeating: 0, count: 8))
        #expect(Array(body[96..<110]) == Array("ScanSnip phone".utf8))
        #expect(body[110] == 0)

        // Leaving (the stream ended, as when its consumer stops) releases (0x12); nothing in between was a JSON call.
        await client.waitUntilIdle()
        #expect(scanner.controlCommands.last == SSNR.ControlCommand.cancel.rawValue)
        #expect(!scanner.controlCommands.contains(SSNR.ControlCommand.json.rawValue))
    }

    @Test func scansOnTheNoticeWithoutAskingForATile() async throws {
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil,
                                 notices: [Self.scanNotice(counter: 4), Self.scanNotice(counter: 4)])
        let client = client(scanner)
        let watch = Task { () -> [String] in
        var seen: [String] = []
        for try await event in await client.standby() {
            switch event {
            case .scanButton(let profile): seen.append(profile == nil ? "button" : "button with a profile")
            case .scanStarted(let profile): seen.append(profile == nil ? "started" : "started with a profile")
            // The fake answers reads with no image, so the job ends with an error and standing by goes on.
            case .scanEnded: seen.append("ended")
            default: continue
            }
            if seen.last == "ended" { break }
        }
        return seen
        }
        let seen = try await watch.value
        await client.waitUntilIdle()
        // One scan for the notice and its repeat; the job began with D5 and was ended with D6.
        #expect(seen == ["button", "started", "ended"])
        #expect(scanner.cdbOpcodes.contains(0xD5))
        #expect(scanner.cdbOpcodes.contains(0xD6))
        #expect(!scanner.controlCommands.contains(SSNR.ControlCommand.json.rawValue))
    }

    /// Scans on one Scan notice and returns the events up to the scan's end, then stops standing by.
    func scanOnce(_ scanner: FakeIX1500, _ client: IX1500Scanner) async throws -> (pages: [WiFiScanner.Page], ended: (any Error)?) {
        let watch = Task { () -> ([WiFiScanner.Page], (any Error)?) in
            var pages: [WiFiScanner.Page] = []
            for try await event in await client.standby() {
                switch event {
                case .page(let page): pages.append(page)
                case .scanEnded(let error): return (pages, error)
                default: continue
                }
            }
            return (pages, ScannerError.connectionClosed("standing by ended"))
        }
        let result = try await watch.value
        await client.waitUntilIdle()
        return result
    }

    @Test func aStackScansEverySheetUntilTheFeederIsEmpty() async throws {
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil,
                                 notices: [Self.scanNotice(counter: 1)], sheets: 3)
        let (pages, ended) = try await scanOnce(scanner, client(scanner))
        #expect(ended == nil)
        #expect(pages.map(\.sheet) == [0, 0, 1, 1, 2, 2])
        #expect(pages.map(\.side) == [.front, .back, .front, .back, .front, .back])
        #expect(pages.allSatisfy { $0.data == Data(FakeIX1500.jpeg) })
        #expect(scanner.sheetsFed == 3)
        #expect(scanner.cdbOpcodes.last == 0xD6)
    }

    /// Stopping while the first sheet is read: that sheet's two sides still come back, no other sheet is fed, and the
    /// job ends normally.
    @Test func stopAfterCurrentSheetFinishesTheSheetInHand() async throws {
        let box = LockedBox<IX1500Scanner?>(nil)
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil,
                                 notices: [Self.scanNotice(counter: 1)], sheets: 3,
                                 onFrontRead: { index in if index == 0 { await box.value?.stopAfterCurrentSheet() } })
        let client = client(scanner)
        box.value = client
        let (pages, ended) = try await scanOnce(scanner, client)
        #expect(ended == nil)
        #expect(pages.map(\.sheet) == [0, 0])
        #expect(pages.map(\.side) == [.front, .back])
        #expect(scanner.sheetsFed == 1)
        #expect(scanner.cdbOpcodes.filter { $0 == 0xE0 }.count == 1)
        #expect(scanner.cdbOpcodes.last == 0xD6)
    }

    @Test func stopWithNoScanRunningDoesNothing() async throws {
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil,
                                 notices: [Self.scanNotice(counter: 1)], sheets: 2)
        let client = client(scanner)
        await client.stopAfterCurrentSheet()  // before any scan: must not stop the next one
        let (pages, _) = try await scanOnce(scanner, client)
        #expect(pages.count == 4)
    }

    /// One unanswered status read (seen once from an iPhone) costs a new connection, not standing by.
    @Test func anUnansweredStatusReadIsRetriedOnANewConnection() async throws {
        // A notice that is not Scan first, so the first status read is standing by's poll, then the press.
        var other = Self.scanNotice(counter: 1)
        other[11] = 0x30
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil,
                                 notices: [other, Self.scanNotice(counter: 2)], sheets: 1, statusRepliesToDrop: 1)
        let (pages, ended) = try await scanOnce(scanner, client(scanner))
        #expect(ended == nil)
        #expect(pages.count == 2)
    }

    /// Two in a row end standing by, with an error that names the command.
    @Test func twoUnansweredStatusReadsEndStandingByNamingTheCommand() async throws {
        let scanner = FakeIX1500(status: IX1500ReadTests.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil,
                                 statusRepliesToDrop: 2)
        let client = client(scanner)
        let watch = Task { () -> (any Error)? in
            do {
                for try await _ in await client.standby() {}
                return nil
            } catch {
                return error
            }
        }
        let error = await watch.value
        await client.waitUntilIdle()
        guard case ScannerError.timedOut(let what)? = error else {
            Issue.record("expected a timeout, got \(String(describing: error))")
            return
        }
        #expect(what.hasSuffix("to C2"))
        #expect(scanner.controlCommands.last == SSNR.ControlCommand.cancel.rawValue)  // still released
    }
}
