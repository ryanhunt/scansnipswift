import Foundation
import Testing
import ScanSnipProtocol
@testable import ScanSnipScanner
@testable import ScanSnipTesting

/// A browser that returns given scanners and counts its calls.
private final class FakeBrowser: ScannerBrowser, @unchecked Sendable {
    let scanners: [DiscoveredScanner]
    private let lock = NSLock()
    private var count = 0
    private var offeredCount = 0

    init(_ scanners: [DiscoveredScanner]) {
        self.scanners = scanners
    }

    /// How many scanners were looked at before `stopWhen` ended the browse.
    var offered: Int { lock.withLock { offeredCount } }

    private func recordCall() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func browse(timeout: Duration, stopWhen: @escaping @Sendable (DiscoveredScanner) -> Bool) async throws
        -> [DiscoveredScanner] {
        recordCall()
        var found: [DiscoveredScanner] = []
        for scanner in scanners {
            found.append(scanner)
            lock.withLock { offeredCount += 1 }
            if stopWhen(scanner) { break }
        }
        return found
    }
}

private func announcement(ip: [UInt8], model: String = "ScanSnap iX100", serial: String = "A0XX012345") -> VENS.Announcement {
    VENS.Announcement(discoveryReply(ip: ip, model: model,
                                     name: "\(model.split(separator: " ").last ?? "")-\(serial)"))!
}

/// A discovery reply's bytes, with the scanner's MAC address at 28 (zero unless given).
private func discoveryReply(ip: [UInt8], model: String, name: String, mac: [UInt8] = [0, 0, 0, 0, 0, 0],
                            tag: [UInt8] = VENS.magic) -> [UInt8] {
    var reply = [UInt8](repeating: 0, count: model.hasSuffix("iX2500") ? 164 : 132)
    reply.replaceSubrange(0..<4, with: tag)
    reply.replaceSubrange(8..<12, with: [0, 6, 0, 0x30])
    reply.replaceSubrange(16..<20, with: ip)
    reply.replaceSubrange(28..<34, with: mac)
    reply.replaceSubrange(40..<(40 + name.utf8.count), with: Array(name.utf8))
    reply.replaceSubrange(104..<(104 + model.utf8.count), with: Array(model.utf8))
    return reply
}

private func broadcastFound(ip: [UInt8], serial: String = "A0XX012345") -> DiscoveredScanner {
    DiscoveredScanner(announcement: announcement(ip: ip, serial: serial), localIPv4: [192, 0, 2, 10], method: .broadcast)
}

@Suite struct InterfaceTests {
    let lan = IPv4Interface(name: "en0", address: [192, 0, 2, 10], netmask: [255, 255, 255, 0])

    @Test func broadcastAddress() {
        #expect(lan.broadcast == [192, 0, 2, 255])
        #expect(IPv4Interface(name: "en1", address: [10, 1, 2, 3], netmask: [255, 255, 252, 0]).broadcast
            == [10, 1, 3, 255])
    }

    @Test func otherHostsOnTheSubnet() throws {
        let hosts = try #require(lan.otherHosts())
        #expect(hosts.count == 253)  // .1 to .254, without our own .10
        #expect(hosts.first == [192, 0, 2, 1] && hosts.last == [192, 0, 2, 254])
        #expect(!hosts.contains([192, 0, 2, 10]) && !hosts.contains([192, 0, 2, 0]) && !hosts.contains([192, 0, 2, 255]))
        let slash22 = try #require(IPv4Interface(name: "en1", address: [10, 1, 2, 3], netmask: [255, 255, 252, 0]).otherHosts())
        #expect(slash22.count == 1021)
        #expect(IPv4Interface(name: "en1", address: [10, 1, 2, 3], netmask: [255, 255, 0, 0]).otherHosts() == nil)
        #expect(IPv4Interface(name: "p2p", address: [10, 0, 0, 1], netmask: [255, 255, 255, 252]).otherHosts()
            == [[10, 0, 0, 2]])
    }

    @Test func silentBroadcastsFallBackToProbingEachAddress() {
        #expect(!BroadcastBrowser.broadcastLooksSilent(rounds: 1, found: 0))
        #expect(BroadcastBrowser.broadcastLooksSilent(rounds: 2, found: 0))
        #expect(!BroadcastBrowser.broadcastLooksSilent(rounds: 5, found: 1))
    }

    @Test func ix2500UsesDatagramSourceWhenAddressIsMissing() throws {
        var reply = [UInt8](repeating: 0, count: 164)
        reply.replaceSubrange(0..<4, with: "ssNR".utf8)
        reply.replaceSubrange(104..<120, with: "ScanSnap iX2500 ".utf8)
        let sender: [UInt8] = [192, 0, 2, 21]
        func accept(_ bytes: [UInt8]) -> DiscoveredScanner? {
            BroadcastBrowser.accept(bytes, from: sender, interfaces: [lan], probedOneByOne: [])
        }
        let found = try #require(accept(reply))
        #expect(found.host == "192.0.2.21")
        #expect(found.model == .iX2500)
        #expect(found.untestedWarning != nil)
        reply.replaceSubrange(0..<4, with: "V2ss".utf8)
        #expect(accept(reply)?.model == .iX2500)
        #expect(accept(Array(reply.dropLast())) == nil)
        reply.replaceSubrange(16..<20, with: [192, 0, 2, 99])
        #expect(accept(reply) == nil)
        reply.replaceSubrange(104..<120, with: "ScanSnap iX1500 ".utf8)
        #expect(accept(reply) == nil)
    }

    @Test func repliesMustComeFromTheAddressTheyAnnounce() throws {
        #expect(BroadcastBrowser.accept([0x56, 0x45], from: [192, 0, 2, 20], interfaces: [lan], probedOneByOne: []) == nil)
        var bytes = [UInt8](repeating: 0, count: 132)
        bytes.replaceSubrange(0..<4, with: VENS.magic)
        bytes.replaceSubrange(16..<20, with: [192, 0, 2, 20])
        let found = try #require(BroadcastBrowser.accept(bytes, from: [192, 0, 2, 20], interfaces: [lan],
                                                         probedOneByOne: []))
        #expect(found.localIPv4 == [192, 0, 2, 10])
        #expect(found.method == .broadcast)
        #expect(found.host == "192.0.2.20")
        #expect(BroadcastBrowser.accept(bytes, from: [192, 0, 2, 20], interfaces: [lan], probedOneByOne: ["en0"])?
            .method == .subnetProbe)
        // Another host claiming the scanner's address, or a host off our subnets, is ignored.
        #expect(BroadcastBrowser.accept(bytes, from: [192, 0, 2, 66], interfaces: [lan], probedOneByOne: []) == nil)
        bytes.replaceSubrange(16..<20, with: [198, 51, 100, 7])
        #expect(BroadcastBrowser.accept(bytes, from: [198, 51, 100, 7], interfaces: [lan], probedOneByOne: []) == nil)
    }
}

@Suite struct LocateTests {
    @Test(arguments: ["iX100", "iX500", "iX1500"])
    func addressOnlyLookup(model: String) async throws {
        let browser = FakeBrowser([])
        let host = "192.0.2.25"
        func locate(_ saved: RememberedScanner) async throws -> DiscoveredScanner {
            try await ScannerDiscovery.locate(remembered: saved, wiFiProtocols: [.vens, .ssnr],
                transport: { address in
                    #expect(address == host)
                    return AddressProbe(model: model)
                }, browser: browser)
        }
        let manual = try await locate(.init(host: host, name: nil))
        #expect(manual.method == .address)
        #expect(manual.announcement.model == "ScanSnap " + model)
        #expect(manual.wiFiProtocol == (model == "iX1500" ? .ssnr : .vens))
        let saved = try JSONDecoder().decode(RememberedScanner.self, from: JSONEncoder().encode(manual.remembered))
        #expect(try await locate(saved) == manual)
        #expect(browser.calls == 0)
        await #expect(throws: ScannerError.noAnswer) {
            try await locate(.init(host: host, name: "Different"))
        }
        #expect(browser.calls == 1)
    }

    @Test func rememberedIX110NeedsAVENSReply() async throws {
        var reply = [UInt8](repeating: 0, count: 144)
        reply.replaceSubrange(0..<4, with: "ssNR".utf8)
        reply.replaceSubrange(16..<20, with: [192, 0, 2, 20])
        reply.replaceSubrange(104..<120, with: "ScanSnap iX110  ".utf8)
        let found = DiscoveredScanner(announcement: try #require(VENS.Announcement(reply)), localIPv4: [192, 0, 2, 10])
        #expect(found.model == .iX110)
        let browser = FakeBrowser([found])
        await #expect(throws: ScannerError.noAnswer) {
            try await ScannerDiscovery.locate(remembered: .init(host: "", name: found.announcement.name), browser: browser)
        }
    }

    @Test func ix2500NeedsExplicitOptInEvenWhenRemembered() async throws {
        let transport = AddressProbe(model: "iX2500")
        let found = try await ScannerDiscovery.find(using: transport)
        #expect(found.model == .iX2500 && found.host == "192.0.2.25")
        #expect(await transport.closed)
        let other = broadcastFound(ip: [192, 0, 2, 99])
        let browser = FakeBrowser([found, other])
        let preferred = try await ScannerDiscovery.locate(remembered: nil, wiFiProtocols: [.iX2500], browser: browser)
        #expect(preferred == found)
        let scan = try await ScannerDiscovery.locate(remembered: found.remembered,
                                                       transport: { _ in AddressProbe(model: "iX2500") }, browser: browser)
        #expect(scan == other)
        #expect(throws: ScannerError.self) { try IX2500Scanner(scanner: other) }
    }

    @Test func theRememberedAddressIsTriedFirst() async throws {
        let scanner = SimulatedScanner()
        let browser = FakeBrowser([broadcastFound(ip: [192, 0, 2, 99])])
        let found = try await ScannerDiscovery.locate(
            remembered: RememberedScanner(host: "192.0.2.20", name: "iX100-A0XX012345"),
            addressTimeout: patience, transport: { _ in SimulatedTransport(scanner: scanner) },
            browser: browser)
        #expect(found.method == .address)
        #expect(found.host == "192.0.2.20")
        #expect(browser.calls == 0)
    }

    @Test func aSilentAddressFallsBackToSearching() async throws {
        let scanner = SimulatedScanner()
        await scanner.setSilent(true)
        let moved = broadcastFound(ip: [192, 0, 2, 31])
        let browser = FakeBrowser([moved])
        let found = try await ScannerDiscovery.locate(
            remembered: RememberedScanner(host: "192.0.2.20", name: "iX100-A0XX012345"),
            addressTimeout: silentAddressWait, transport: { _ in SimulatedTransport(scanner: scanner) },
            browser: browser)
        #expect(found == moved)
        #expect(found.remembered == RememberedScanner(host: "192.0.2.31", name: "iX100-A0XX012345"))
        #expect(browser.calls == 1)
    }

    @Test func anAddressThatNeverConnectsStillFallsBackInTime() async throws {
        // A moved scanner's old address has no route: connecting waits until cancelled.
        // It records that it was cut short, so the test asserts that, not how long it took: the connect waits
        // 60 s, and a locate that did not cut it off would end with the flag clear (after the 60 s).
        final class Cancelled: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            var isSet: Bool { lock.withLock { value } }
            func set() { lock.withLock { value = true } }
        }
        struct NeverConnects: VENSTransport {
            let cancelled: Cancelled
            func connect(port: UInt16) async throws -> any VENSStream {
                try await hang()
            }
            func datagramSocket(port: UInt16) async throws -> any VENSDatagramSocket {
                try await hang()
            }
            private func hang() async throws -> Never {
                try await withTaskCancellationHandler {
                    try await Task.sleep(for: .seconds(60))
                    throw ScannerError.timedOut("connect")
                } onCancel: { cancelled.set() }
            }
        }
        let moved = broadcastFound(ip: [192, 0, 2, 31])
        let cancelled = Cancelled()
        let found = try await ScannerDiscovery.locate(
            remembered: RememberedScanner(host: "192.0.2.20", name: "iX100-A0XX012345"),
            addressTimeout: silentAddressWait, transport: { _ in NeverConnects(cancelled: cancelled) },
            browser: FakeBrowser([moved]))
        #expect(found == moved)
        #expect(cancelled.isSet)
    }

    @Test func anotherScannerAtTheAddressIsNotTakenForTheRememberedOne() async throws {
        // The address was given to someone else's scanner: search, and prefer the remembered name.
        let scanner = SimulatedScanner()
        await scanner.setSerial("A0XX099999")
        let other = broadcastFound(ip: [192, 0, 2, 40], serial: "A0XX055555")
        let mine = broadcastFound(ip: [192, 0, 2, 41])
        let browser = FakeBrowser([other, mine])
        let found = try await ScannerDiscovery.locate(
            remembered: RememberedScanner(host: "192.0.2.20", name: "iX100-A0XX012345"),
            addressTimeout: patience, transport: { _ in SimulatedTransport(scanner: scanner) },
            browser: browser)
        #expect(found == mine)
    }

    @Test func withNothingRememberedTheFirstKnownModelIsTaken() async throws {
        let unknown = DiscoveredScanner(announcement: announcement(ip: [192, 0, 2, 50], model: "ScanSnap iX1600"),
                                        localIPv4: [192, 0, 2, 10], method: .broadcast)
        let ix100 = broadcastFound(ip: [192, 0, 2, 51])
        let browser = FakeBrowser([unknown, ix100])
        let found = try await ScannerDiscovery.locate(remembered: nil, browser: browser)
        #expect(found == ix100)
    }

    @Test func anIX1500IsTakenOnlyWhenItsDialectIsAsked() async throws {
        let ix1500 = DiscoveredScanner(announcement: announcement(ip: [192, 0, 2, 52], model: "ScanSnap iX1500"),
                                       localIPv4: [192, 0, 2, 10], method: .broadcast)
        let ix100 = broadcastFound(ip: [192, 0, 2, 51])
        #expect(try await ScannerDiscovery.locate(remembered: nil, browser: FakeBrowser([ix1500, ix100])) == ix100)
        #expect(try await ScannerDiscovery.locate(remembered: nil, wiFiProtocols: [.vens, .ssnr],
                                                  browser: FakeBrowser([ix1500, ix100])) == ix1500)
    }

    @Test func nothingFoundIsNoAnswer() async throws {
        await #expect(throws: ScannerError.noAnswer) {
            try await ScannerDiscovery.locate(remembered: nil, browser: FakeBrowser([]))
        }
    }

    @Test func rememberedScannersSurviveCoding() throws {
        let remembered = RememberedScanner(host: "192.0.2.20", name: "iX100-A0XX012345")
        let decoded = try JSONDecoder().decode(RememberedScanner.self, from: JSONEncoder().encode(remembered))
        #expect(decoded == remembered)
    }
}

/// `ScannerDiscovery.locateSelected`: the chosen scanner or an error, never another scanner.
@Suite struct LocateSelectedTests {
    static let mac: [UInt8] = [0x02, 0x53, 0x53, 0, 0, 0x01]
    static let otherMAC: [UInt8] = [0x02, 0x53, 0x53, 0, 0, 0x02]
    let saved = RememberedScanner(host: "192.0.2.20", name: "Desk",
                                  identity: ScannerIdentity(model: .iX500, macAddress: mac))

    private func scanner(_ last: UInt8, model: String = "iX500", name: String = "Desk", mac: [UInt8],
                         tag: [UInt8] = VENS.magic) throws -> DiscoveredScanner {
        let reply = discoveryReply(ip: [192, 0, 2, last], model: "ScanSnap " + model, name: name, mac: mac, tag: tag)
        return DiscoveredScanner(announcement: try #require(VENS.Announcement(reply)), localIPv4: [192, 0, 2, 10],
                                 method: .broadcast)
    }

    /// `addressTimeout`: give `patience` where something answers at the address, or a slow run never looks at the answer.
    private func locate(_ selected: RememberedScanner, at address: ReplyTransport = ReplyTransport(nil),
                        addressTimeout: Duration = silentAddressWait, browser: FakeBrowser,
                        wiFiProtocols: Set<ScanSnapModel.WiFiProtocol> = [.vens]) async throws -> DiscoveredScanner {
        try await ScannerDiscovery.locateSelected(selected, addressTimeout: addressTimeout,
                                                  wiFiProtocols: wiFiProtocols, transport: { _ in address },
                                                  browser: browser)
    }

    @Test func theScannerAtItsSavedAddressIsTakenEvenRenamed() async throws {
        let reply = discoveryReply(ip: [192, 0, 2, 20], model: "ScanSnap iX500", name: "Renamed", mac: Self.mac)
        let browser = FakeBrowser([])
        let found = try await ScannerDiscovery.locateSelected(saved, addressTimeout: patience,
                                                              transport: { _ in ReplyTransport(reply) }, browser: browser)
        #expect(found.method == .address)
        #expect(found.announcement.name == "Renamed")
        #expect(browser.calls == 0)
    }

    @Test func aMovedAndRenamedScannerIsFoundAndTheBrowseStopsThere() async throws {
        // A scanner with the saved name answers first; the search ends at the MAC match, before the last one.
        let namesake = try scanner(30, mac: Self.otherMAC)
        let mine = try scanner(31, name: "Study", mac: Self.mac)
        let last = try scanner(32, name: "Hall", mac: [0x02, 0x53, 0x53, 0, 0, 0x03])
        let browser = FakeBrowser([namesake, mine, last])
        let found = try await locate(saved, browser: browser)
        #expect(found == mine)
        #expect(browser.offered == 2)
        #expect(found.remembered == RememberedScanner(host: "192.0.2.31", name: "Study", identity: saved.identity))
    }

    @Test func anotherScannerIsNeverTakenInstead() async throws {
        // The same model and name, at the saved address and on the network, with another MAC address.
        let atAddress = ReplyTransport(discoveryReply(ip: [192, 0, 2, 20], model: "ScanSnap iX500", name: "Desk",
                                                      mac: Self.otherMAC))
        let other = try scanner(40, mac: Self.otherMAC)
        let browser = FakeBrowser([other])
        await #expect(throws: ScannerError.selectedScannerNotFound) {
            try await locate(saved, at: atAddress, addressTimeout: patience, browser: browser)
        }
        #expect(browser.calls == 1)
        #expect(await atAddress.replies > 0)  // the other scanner did answer there
        #expect(await atAddress.connections == 0)  // no control or scan channel: nothing registered, fed or written
        // `locate` keeps its documented preference for the callers that rely on it.
        #expect(try await ScannerDiscovery.locate(remembered: saved, addressTimeout: silentAddressWait,
                                                  transport: { _ in ReplyTransport(nil) }, browser: browser) == other)
    }

    @Test func aReplyWithoutAMACAddressIsNotTakenByName() async throws {
        let nameOnly = try scanner(41, mac: [0, 0, 0, 0, 0, 0])
        await #expect(throws: ScannerError.selectedScannerNotFound) {
            try await locate(saved, browser: FakeBrowser([nameOnly]))
        }
    }

    @Test func theSameMACAddressOnAnotherModelIsRefused() async throws {
        let ix100 = try scanner(42, model: "iX100", mac: Self.mac)
        await #expect(throws: ScannerError.selectedScannerNotFound) {
            try await locate(saved, browser: FakeBrowser([ix100]))
        }
    }

    @Test func aRecordWithoutAnIdentityContactsNothing() async throws {
        let address = ReplyTransport(discoveryReply(ip: [192, 0, 2, 20], model: "ScanSnap iX500", name: "Desk",
                                                    mac: Self.mac))
        let browser = FakeBrowser([try scanner(20, mac: Self.mac)])
        await #expect(throws: ScannerError.selectionUnverified) {
            try await locate(RememberedScanner(host: "192.0.2.20", name: "Desk"), at: address, browser: browser)
        }
        #expect(browser.calls == 0)
        #expect(await address.sockets == 0)
    }

    @Test func theDialectHasToBeAskedFor() async throws {
        func selected(_ model: ScanSnapModel) -> RememberedScanner {
            RememberedScanner(host: "", identity: ScannerIdentity(model: model, macAddress: Self.mac))
        }
        let ssnr = Array("ssNR".utf8)
        let ix1500 = try scanner(50, model: "iX1500", mac: Self.mac, tag: ssnr)
        let ix2500 = try scanner(51, model: "iX2500", mac: Self.mac, tag: ssnr)
        let ix110 = try scanner(52, model: "iX110", mac: Self.mac, tag: ssnr)
        // Not "not found": the scanner is there, and turning it on or bringing it nearer would not help.
        let refusals: [(ScanSnapModel, DiscoveredScanner, Set<ScanSnapModel.WiFiProtocol>)] = [
            (.iX1500, ix1500, [.vens]), (.iX2500, ix2500, [.vens]), (.iX2500, ix2500, [.vens, .ssnr]),
        ]
        for (model, found, wiFiProtocols) in refusals {
            let browser = FakeBrowser([found])
            await #expect(throws: ScannerError.unsupportedModel(model.name)) {
                try await locate(selected(model), browser: browser, wiFiProtocols: wiFiProtocols)
            }
            #expect(browser.calls == 0)
        }
        // An iX110 is driven only by its VENS reply.
        await #expect(throws: ScannerError.selectedScannerNotFound) {
            try await locate(selected(.iX110), browser: FakeBrowser([ix110]), wiFiProtocols: [.vens, .ssnr])
        }
        #expect(try await locate(selected(.iX1500), browser: FakeBrowser([ix1500]), wiFiProtocols: [.vens, .ssnr]) == ix1500)
        #expect(try await locate(selected(.iX2500), browser: FakeBrowser([ix2500]), wiFiProtocols: [.iX2500]) == ix2500)
    }

    @Test func cancellingIsNotReportedAsNotFound() async throws {
        // The browse ends quietly with nothing when cancelled, as one that found nothing does.
        struct Hanging: ScannerBrowser {
            let started: AsyncStream<Void>.Continuation
            func browse(timeout: Duration, stopWhen: @escaping @Sendable (DiscoveredScanner) -> Bool) async throws
                -> [DiscoveredScanner] {
                started.yield()
                try? await Task.sleep(for: .seconds(60))
                return []
            }
        }
        let (stream, started) = AsyncStream.makeStream(of: Void.self)
        let selected = RememberedScanner(host: "", identity: saved.identity)
        let task = Task { try await ScannerDiscovery.locateSelected(selected, browser: Hanging(started: started)) }
        for await _ in stream { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func cancellingAtTheSavedAddressDoesNotGoOnToSearch() async throws {
        let address = ReplyTransport(nil)
        let browser = FakeBrowser([try scanner(20, mac: Self.mac)])
        let saved = saved
        let task = Task {
            try await ScannerDiscovery.locateSelected(saved, addressTimeout: patience, transport: { _ in address },
                                                      browser: browser)
        }
        #expect(try await eventually { await address.sockets > 0 })
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(browser.calls == 0)
    }
}

@Suite struct ScannerIdentityTests {
    let mac: [UInt8] = [0x02, 0x53, 0x53, 0, 0, 0x01]

    @Test func aMACAddressThatNamesNoScannerGivesNoIdentity() throws {
        for bad in [[], [0x02, 0x53], [UInt8](repeating: 0, count: 6), [UInt8](repeating: 0xFF, count: 6)] {
            #expect(ScannerIdentity(model: .iX500, macAddress: bad) == nil)
        }
        let reply = discoveryReply(ip: [192, 0, 2, 20], model: "ScanSnap iX9999", name: "Desk", mac: mac)
        #expect(ScannerIdentity(try #require(VENS.Announcement(reply))) == nil)
    }

    @Test func recordsFromEarlierVersionsStillDecode() throws {
        let old = Data(#"{"host":"192.0.2.20","name":"Desk"}"#.utf8)
        #expect(try JSONDecoder().decode(RememberedScanner.self, from: old)
            == RememberedScanner(host: "192.0.2.20", name: "Desk"))
        #expect(try JSONDecoder().decode(RememberedScanner.self, from: Data(#"{"host":"192.0.2.20"}"#.utf8))
            == RememberedScanner(host: "192.0.2.20"))
    }

    @Test(arguments: [#"{"model":"iX500","macAddress":"00:00:00:00:00:00"}"#,
                      #"{"model":"iX500","macAddress":"02:53"}"#,
                      #"{"model":"iX9999","macAddress":"02:53:53:00:00:01"}"#,
                      #"{"model":"iX500"}"#, #""iX500""#, "null"])
    func anUnusableIdentityLeavesTheAddressAndName(identity: String) throws {
        let record = Data((#"{"host":"192.0.2.20","name":"Desk","identity":"# + identity + "}").utf8)
        #expect(try JSONDecoder().decode(RememberedScanner.self, from: record)
            == RememberedScanner(host: "192.0.2.20", name: "Desk"))
    }

    @Test func theSavedFormat() throws {
        let record = RememberedScanner(host: "192.0.2.20", name: "Desk", identity: ScannerIdentity(model: .iX500, macAddress: mac))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(record)
        #expect(String(decoding: data, as: UTF8.self) == #"{"host":"192.0.2.20","#
            + #""identity":{"macAddress":"02:53:53:00:00:01","model":"iX500"},"name":"Desk"}"#)
        #expect(try JSONDecoder().decode(RememberedScanner.self, from: data) == record)
    }

    @Test func descriptionsLeaveTheMACAddressOut() throws {
        let identity = try #require(ScannerIdentity(model: .iX500, macAddress: mac))
        #expect("\(identity)" == "iX500")
        #expect(!"\(RememberedScanner(host: "192.0.2.20", identity: identity))".contains("83"))  // 0x53
    }
}

/// A scanner at an address: answers each probe with `reply`, or never answers for nil. It counts what was opened.
private actor ReplyTransport: VENSTransport, VENSDatagramSocket {
    let reply: [UInt8]?
    let localIPv4: [UInt8] = [192, 0, 2, 10]
    let localPort: UInt16 = 55264
    let remoteIPv4: [UInt8]? = nil
    private(set) var sockets = 0
    private(set) var replies = 0
    private(set) var connections = 0

    init(_ reply: [UInt8]?) { self.reply = reply }

    func datagramSocket(port: UInt16) async throws -> any VENSDatagramSocket {
        sockets += 1
        return self
    }
    func connect(port: UInt16) async throws -> any VENSStream {
        connections += 1
        throw ScannerError.noAnswer
    }
    func send(_ bytes: [UInt8]) {}
    func receive(timeout: Duration) async throws -> [UInt8]? {
        if let reply {
            replies += 1
            return reply
        }
        try await Task.sleep(for: timeout)
        return nil
    }
    func close() {}
}

/// A connected UDP peer. Only the extended iX2500 reply omits the embedded address.
private actor AddressProbe: VENSTransport, VENSDatagramSocket {
    let model: String
    let tag: [UInt8]

    init(model: String) {
        self.model = model
        tag = Array((model == "iX2500" ? "V2ss" : model == "iX1500" ? "ssNR" : "VENS").utf8)
    }

    let localIPv4: [UInt8] = [192, 0, 2, 10]
    let localPort: UInt16 = 55264
    let remoteIPv4: [UInt8]? = [192, 0, 2, 25]
    private var probed = false
    private(set) var closed = false

    func datagramSocket(port: UInt16) async throws -> any VENSDatagramSocket {
        #expect(port == 52217)
        return self
    }
    func connect(port: UInt16) async throws -> any VENSStream { throw ScannerError.noAnswer }
    func send(_ bytes: [UInt8]) {
        if bytes.starts(with: tag) { probed = true }
    }
    func receive(timeout: Duration) async throws -> [UInt8]? {
        guard probed else { throw ScannerError.noAnswer }
        let length = model == "iX2500" ? 164 : model == "iX1500" ? 144 : 132
        var reply = [UInt8](repeating: 0, count: length)
        reply.replaceSubrange(0..<4, with: tag)
        if model != "iX2500" { reply.replaceSubrange(16..<20, with: [192, 0, 2, 25]) }
        reply.replaceSubrange(40..<44, with: "Desk".utf8)
        let product = "ScanSnap " + model
        reply.replaceSubrange(104..<(104 + product.utf8.count), with: product.utf8)
        return reply
    }
    func close() { closed = true }
}
