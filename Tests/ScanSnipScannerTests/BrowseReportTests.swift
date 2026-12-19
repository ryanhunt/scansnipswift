import Darwin
import Foundation
import Testing
import ScanSnipProtocol
@testable import ScanSnipScanner

/// A discovery socket in memory: answers each send with `sendError(destination)`, and hands a scanner's announcement
/// back once a probe reaches `scannerIP` (by broadcast or to the address itself) without an error.
private final class SimulatedProbeSocket: ProbeSending, @unchecked Sendable {
    let localPort: UInt16 = 50000
    private let lock = NSLock()
    private let sendError: @Sendable ([UInt8]) -> Int32
    private let scannerIP: [UInt8]?
    private let broadcast: [UInt8]
    private let answersBroadcast: Bool
    private var inbox: [([UInt8], [UInt8])] = []
    private var answered = false
    private var broadcastsToIgnore: Int

    init(broadcast: [UInt8], scannerIP: [UInt8]? = nil, answersBroadcast: Bool = true,
         broadcastsToIgnore: Int = 0, sendError: @escaping @Sendable ([UInt8]) -> Int32 = { _ in 0 }) {
        self.broadcast = broadcast
        self.scannerIP = scannerIP
        self.answersBroadcast = answersBroadcast
        self.broadcastsToIgnore = broadcastsToIgnore
        self.sendError = sendError
    }

    func send(_ bytes: [UInt8], to ip: [UInt8]) -> Int32 {
        let error = sendError(ip)
        guard error == 0, let scannerIP else { return error }
        let reaches = ip == scannerIP || (ip == broadcast && answersBroadcast)
        lock.withLock {
            if ip == broadcast, broadcastsToIgnore > 0 {
                broadcastsToIgnore -= 1
                return
            }
            if reaches, !answered {
                answered = true
                inbox.append((BrowseReportTests.announcement(ip: scannerIP), scannerIP))
            }
        }
        return 0
    }

    func receive() -> ([UInt8], [UInt8])? {
        lock.withLock { inbox.isEmpty ? nil : inbox.removeFirst() }
    }

    func wait(milliseconds: Int32) { usleep(useconds_t(milliseconds) * 100) }
    func close() {}
}

private final class ReportBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [BrowseReport] = []
    func add(_ report: BrowseReport) { lock.withLock { stored.append(report) } }
    var reports: [BrowseReport] { lock.withLock { stored } }
}

/// `BroadcastBrowser.onReport`: what a browse reports about its sends and replies, with simulated sockets.
@Suite struct BrowseReportTests {
    /// A /29: the other hosts are .9, .11, .12, .13 and .14.
    static let lan = IPv4Interface(name: "en0", address: [192, 0, 2, 10], netmask: [255, 255, 255, 248])

    static func announcement(ip: [UInt8]) -> [UInt8] {
        var reply = [UInt8](repeating: 0, count: 132)
        reply.replaceSubrange(0..<4, with: VENS.magic)
        reply.replaceSubrange(8..<12, with: [0, 6, 0, 0x30])
        reply.replaceSubrange(16..<20, with: ip)
        let model = Array("ScanSnap iX500".utf8)
        reply.replaceSubrange(104..<(104 + model.count), with: model)
        return reply
    }

    fileprivate func browse(_ socket: SimulatedProbeSocket, includeAddresses: Bool = false, timeout: Duration = .milliseconds(300),
                stopOnFirst: Bool = false) async throws -> (found: [DiscoveredScanner], report: BrowseReport?) {
        let box = ReportBox()
        let browser = BroadcastBrowser(interval: .milliseconds(20), reportIncludesAddresses: includeAddresses,
                                       onReport: { box.add($0) })
        let found = try await browser.browse(interfaces: [Self.lan], timeout: timeout, stopWhen: { _ in stopOnFirst },
                                             socket: { socket })
        #expect(box.reports.count == 1)
        return (found, box.reports.first)
    }

    /// Every send refused with EHOSTUNREACH, as a blocked local network might: the report shows the refusal and the
    /// errno, the probe of each address, its failures, and no scanner; not the same as silence.
    @Test func refusedSendsShowTheirErrno() async throws {
        let socket = SimulatedProbeSocket(broadcast: Self.lan.broadcast, scannerIP: [192, 0, 2, 12],
                                          sendError: { _ in EHOSTUNREACH })
        let (found, report) = try await browse(socket)
        let interface = try #require(report?.interfaces.first)
        #expect(found.isEmpty)
        #expect(report?.outcome == .timedOut)
        #expect(interface.broadcastsSent == 3)  // VENS, ssNR and V2ss, first round; then it probes instead
        #expect(interface.broadcastFailures == 3)
        #expect(interface.broadcastErrno == EHOSTUNREACH)
        #expect(interface.probeReason == .broadcastRefused(errno: EHOSTUNREACH))
        #expect(interface.addressesProbed == 5)
        #expect(interface.probeSweeps == 2)
        #expect(interface.probesSent == 5 * 3 * 2)  // five addresses, three dialects, two sweeps
        #expect(interface.probeFailures == interface.probesSent)
        #expect(interface.probeErrno == EHOSTUNREACH)
        #expect(report?.everySendFailed == true)
        let text = try #require(report?.description)
        #expect(text.contains("3 failed (EHOSTUNREACH)"))
        #expect(text.contains("broadcast refused: EHOSTUNREACH"))
        #expect(text.contains("no scanner"))
    }

    /// Nothing answers but every send succeeds: unanswered, not refused, and no errno anywhere.
    @Test func silenceHasNoErrno() async throws {
        let (found, report) = try await browse(SimulatedProbeSocket(broadcast: Self.lan.broadcast))
        let interface = try #require(report?.interfaces.first)
        #expect(found.isEmpty)
        #expect(interface.broadcastFailures == 0)
        #expect(interface.broadcastErrno == nil)
        #expect(interface.probeReason == .broadcastUnanswered)
        #expect(interface.addressesProbed == 5)
        #expect(interface.probeFailures == 0)
        #expect(report?.everySendFailed == false)
    }

    @Test func aScannerAnsweringTheBroadcastIsCountedAsBroadcast() async throws {
        let socket = SimulatedProbeSocket(broadcast: Self.lan.broadcast, scannerIP: [192, 0, 2, 12])
        let (found, report) = try await browse(socket, stopOnFirst: true)
        let interface = try #require(report?.interfaces.first)
        #expect(found.map(\.host) == ["192.0.2.12"])
        #expect(report?.outcome == .found)
        #expect(interface.scannersFromBroadcast == 1)
        #expect(interface.scannersFromProbe == 0)
        #expect(interface.probeReason == nil)
        #expect(interface.addressesProbed == 0)
    }

    @Test func secondRoundReplyBeforeAnyProbeCountsAsBroadcast() async throws {
        // Ignore all three discovery packets in the first round.
        let socket = SimulatedProbeSocket(broadcast: Self.lan.broadcast, scannerIP: [192, 0, 2, 12],
                                          broadcastsToIgnore: 3)
        let (found, report) = try await browse(socket, stopOnFirst: true)
        let interface = try #require(report?.interfaces.first)
        #expect(interface.broadcastsSent == 6)
        #expect(interface.probesSent == 0)
        #expect(interface.probeReason == nil)
        #expect(found.first?.method == .broadcast)
        #expect(interface.scannersFromBroadcast == 1)
        #expect(interface.scannersFromProbe == 0)
    }

    /// Broadcasts dropped on the way (sent, never answered): the probe of each address finds it.
    @Test func aScannerFoundByTheProbeIsCountedAsProbe() async throws {
        let socket = SimulatedProbeSocket(broadcast: Self.lan.broadcast, scannerIP: [192, 0, 2, 12],
                                          answersBroadcast: false)
        let (found, report) = try await browse(socket, stopOnFirst: true)
        let interface = try #require(report?.interfaces.first)
        #expect(found.first?.method == .subnetProbe)
        #expect(interface.probeReason == .broadcastUnanswered)
        #expect(interface.scannersFromProbe == 1)
        #expect(interface.scannersFromBroadcast == 0)
    }

    /// Addresses only when asked for.
    @Test func addressesOnlyWhenAsked() async throws {
        let without = try await browse(SimulatedProbeSocket(broadcast: Self.lan.broadcast), timeout: .milliseconds(50))
        #expect(without.report?.interfaces.first?.address == nil)
        #expect(without.report?.description.contains("192.0.2") == false)
        #expect(without.report?.interfaces.first?.prefixLength == 29)
        let with = try await browse(SimulatedProbeSocket(broadcast: Self.lan.broadcast), includeAddresses: true,
                                    timeout: .milliseconds(50))
        #expect(with.report?.interfaces.first?.address == [192, 0, 2, 10])
        #expect(with.report?.description.contains("en0 192.0.2.10/29") == true)
    }

    /// A socket that cannot be made still reports, with its errno, and the browse throws as before.
    @Test func aSocketFailureIsReported() async throws {
        let box = ReportBox()
        let browser = BroadcastBrowser(onReport: { box.add($0) })
        await #expect(throws: ScannerError.self) {
            _ = try await browser.browse(interfaces: [Self.lan], timeout: .milliseconds(50), stopWhen: { _ in false },
                                         socket: { throw ProbeSocketFailure(call: "bind", errno: EADDRNOTAVAIL) })
        }
        #expect(box.reports.map(\.outcome) == [.socketFailed(errno: EADDRNOTAVAIL)])
    }

    @Test func noInterfacesIsReported() async throws {
        let box = ReportBox()
        let browser = BroadcastBrowser(onReport: { box.add($0) })
        await #expect(throws: ScannerError.self) {
            _ = try await browser.browse(interfaces: [], timeout: .milliseconds(50), stopWhen: { _ in false },
                                         socket: { SimulatedProbeSocket(broadcast: Self.lan.broadcast) })
        }
        #expect(box.reports.map(\.outcome) == [.noInterfaces])
    }
}
