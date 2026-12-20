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

    init(_ scanners: [DiscoveredScanner]) {
        self.scanners = scanners
    }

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
            if stopWhen(scanner) { break }
        }
        return found
    }
}

private func announcement(ip: [UInt8], model: String = "ScanSnap iX100", serial: String = "A0XX012345") -> VENS.Announcement {
    var reply = [UInt8](repeating: 0, count: 132)
    reply.replaceSubrange(0..<4, with: VENS.magic)
    reply.replaceSubrange(8..<12, with: [0, 6, 0, 0x30])
    reply.replaceSubrange(16..<20, with: ip)
    let name = Array("\(model.split(separator: " ").last ?? "")-\(serial)".utf8)
    reply.replaceSubrange(40..<(40 + name.count), with: name)
    reply.replaceSubrange(104..<(104 + model.utf8.count), with: Array(model.utf8))
    return VENS.Announcement(reply)!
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
