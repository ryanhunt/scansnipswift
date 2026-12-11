import Foundation
import Testing
@testable import ScanSnipScanner
@testable import ScanSnipTesting
import ScanSnipProtocol

/// `IX1500Scanner.standby()` as a panel user: it reports the user chosen on the touch panel as it finds it after
/// `.connected`, then each change. On hardware (2026-12-11) the scanner accepted the registration while ScanSnap Home's
/// user was chosen, and a client that heard only `.connected` showed itself ready while Scan went to Home.
@Suite struct IX1500PanelUserTests {
    static let identity = IX1500Scanner.Identity(mac: [0x02, 0x53, 0x53, 0, 0, 3], userID: String(repeating: "C", count: 32),
                                                 hostPort: 55280, name: "ScanSnip")
    static let tile = SSNR.PanelProfile(id: String(repeating: "C", count: 30) + "01", name: "Desk", iconID: 69)
    static let ours = SSNR.hostID(mac: identity.mac)
    static let home: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]

    /// The scanner's list with `chosen` selected: Home's user and ours, and no tiles (the scanner keeps none for a
    /// newly chosen user until its host writes them).
    static func list(chosen: [UInt8]) -> [UInt8] {
        let text = """
            {"profiles": [], "version": 3, "conn_user": {"select": {"id": "\(hex(chosen))", "kind": 1},
             "users": [{"name": "Home Mac", "host_id": "\(hex(home))", "color_id": 1},
                       {"name": "ScanSnip", "host_id": "\(hex(ours))", "color_id": 1}]}}
            """
        return Array(text.utf8)
    }

    static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    func client(_ scanner: FakeIX1500) -> IX1500Scanner {
        var configuration = IX1500Scanner.Configuration(identity: Self.identity, profiles: [Self.tile])
        configuration.statusInterval = .milliseconds(10)
        configuration.retryInterval = .milliseconds(20)
        return IX1500Scanner(transport: scanner, configuration: configuration)
    }

    /// The panel events in order, without status changes and notices.
    actor Log {
        var events: [String] = []
        func add(_ event: String) { events.append(event) }
    }

    /// Stands by in a task of its own, logging panel events, until cancelled.
    func watch(_ client: IX1500Scanner, into log: Log) -> Task<Void, any Error> {
        Task {
            for try await event in await client.standby() {
                let name: String? = switch event {
                case .connected: "connected"
                case .waitingForPanel: "waiting"
                case .profilesWritten: "written"
                case .chosenOnPanel: "chosen"
                case .notChosenOnPanel: "not chosen"
                default: nil
                }
                if let name { await log.add(name) }
            }
        }
    }

    func wrote(_ scanner: FakeIX1500) throws -> SSNR.ProfileList {
        let json = try #require(scanner.profileWrites.last)
        return try JSONDecoder().decode(SSNR.ProfileList.self, from: Data(json))
    }

    @Test func anotherUserChosenAtTheStartIsReported() async throws {
        let scanner = FakeIX1500(status: FakeIX1500.status(chosen: Self.home), profileList: Self.list(chosen: Self.home))
        let client = client(scanner)
        let log = Log()
        let task = watch(client, into: log)
        #expect(try await eventually { await log.events.contains("not chosen") })
        #expect(await log.events == ["connected", "not chosen"])
        #expect(scanner.profileWrites.isEmpty)

        // Our user chosen on the panel: the client connects again and writes its tile.
        scanner.choose(Self.ours, profileList: Self.list(chosen: Self.ours))
        #expect(try await eventually { await log.events.contains("written") })
        #expect(await log.events == ["connected", "not chosen", "chosen", "written"])
        let written = try wrote(scanner)
        #expect(written.users?.select?.id == Self.hex(Self.ours))
        #expect(written.profiles.map(\.id) == [Self.tile.id])

        task.cancel()
        await client.waitUntilIdle()
    }

    @Test func ourUserChosenAtTheStartIsReportedOnce() async throws {
        let scanner = FakeIX1500(status: FakeIX1500.status(chosen: Self.ours), profileList: Self.list(chosen: Self.ours))
        let client = client(scanner)
        let log = Log()
        let task = watch(client, into: log)
        #expect(try await eventually { await log.events.contains("chosen") })
        // Several status reads later (each names our user), still once.
        try await Task.sleep(for: .milliseconds(100))
        #expect(await log.events == ["written", "connected", "chosen"])
        #expect(scanner.profileWrites.count == 1)

        task.cancel()
        await client.waitUntilIdle()
    }

    @Test func waitingForThePanelThenChosenReportsChosenOnce() async throws {
        let scanner = FakeIX1500(status: FakeIX1500.status(chosen: Self.home), profileList: Self.list(chosen: Self.home),
                                 waitsForPanel: true)
        let client = client(scanner)
        let log = Log()
        let task = watch(client, into: log)
        #expect(try await eventually { await log.events.contains("waiting") })

        scanner.choose(Self.ours, profileList: Self.list(chosen: Self.ours))
        #expect(try await eventually { await log.events.contains("chosen") })
        try await Task.sleep(for: .milliseconds(100))
        #expect(await log.events == ["waiting", "written", "connected", "chosen"])
        #expect(try wrote(scanner).profiles.map(\.id) == [Self.tile.id])

        task.cancel()
        await client.waitUntilIdle()
    }
}
