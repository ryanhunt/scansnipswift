import Darwin
import Foundation
import ScanSnipProtocol

/// An IPv4 network interface that can reach a scanner on its subnet.
public struct IPv4Interface: Sendable, Equatable {
    public let name: String
    public let address: [UInt8]
    public let netmask: [UInt8]

    public init(name: String, address: [UInt8], netmask: [UInt8]) {
        self.name = name
        self.address = address
        self.netmask = netmask
    }

    /// The subnet's broadcast address.
    public var broadcast: [UInt8] { zip(address, netmask).map { $0 | ~$1 } }

    /// Every other host address on the subnet (not the network, broadcast or own address), for probing one by
    /// one where broadcast is not allowed. Nil for subnets larger than `limit` hosts.
    public func otherHosts(limit: Int = 1022) -> [[UInt8]]? {
        let ip = UInt32(bytes: address), mask = UInt32(bytes: netmask)
        let size = Int(~mask)  // host addresses + broadcast
        guard size >= 2, size - 1 <= limit else { return nil }
        let network = ip & mask
        return (1..<UInt32(size)).map { network | $0 }.filter { $0 != ip }.map(\.bytes)
    }

    /// Interfaces that are up, not loopback, can broadcast, and are not link-local (169.254/16).
    public static func current() -> [IPv4Interface] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var found: [IPv4Interface] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0,
                  flags & IFF_BROADCAST != 0,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  let netmask = entry.pointee.ifa_netmask
            else { continue }
            let ip = ipv4Bytes(address), mask = ipv4Bytes(netmask)
            guard ip[0] != 169 || ip[1] != 254 else { continue }
            found.append(IPv4Interface(name: String(cString: entry.pointee.ifa_name), address: ip, netmask: mask))
        }
        return found
    }

    private static func ipv4Bytes(_ pointer: UnsafeMutablePointer<sockaddr>) -> [UInt8] {
        pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr).bytes }
    }
}

extension UInt32 {
    init(bytes: [UInt8]) {
        self = bytes.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    var bytes: [UInt8] { [UInt8(self >> 24 & 0xFF), UInt8(self >> 16 & 0xFF), UInt8(self >> 8 & 0xFF), UInt8(self & 0xFF)] }
}

/// Finds scanners on the local networks without knowing their addresses.
public protocol ScannerBrowser: Sendable {
    /// Every scanner that answers within `timeout`, or as soon as one satisfies `stopWhen`.
    func browse(timeout: Duration, stopWhen: @escaping @Sendable (DiscoveredScanner) -> Bool) async throws
        -> [DiscoveredScanner]
}

/// Sends the discovery probe to each interface's broadcast address, about once a second, with BSD sockets
/// (Network.framework does not send broadcasts).
///
/// Apple documents that broadcasting on iOS needs the `com.apple.developer.networking.multicast` entitlement
/// (granted on request); a development build on iOS 27.2.1 broadcast without it. Where a broadcast is refused,
/// or nothing answers it for two rounds (a refusal might also show as silence), `probeSubnetWhenBroadcastFails`
/// makes the browser probe every address on the subnet one by one (unicast needs no entitlement), for subnets
/// up to /22.
///
/// Set `onReport` to learn how each browse went (`BrowseReport`): whether each interface's broadcasts were sent or
/// refused and with which errno, whether it was probed one by one and how many addresses, and where the replies came
/// from. Without it a refused send, such as macOS blocking local network access, looks the same as no scanner.
public struct BroadcastBrowser: ScannerBrowser {
    public var interval: Duration
    public var probeSubnetWhenBroadcastFails: Bool
    /// Probe each address instead of broadcasting, for networks that drop broadcasts (and for testing).
    public var alwaysProbeSubnet: Bool
    /// Called once at the end of each browse, found or not, cancelled, or failed before sending.
    public var onReport: (@Sendable (BrowseReport) -> Void)?
    /// Whether `BrowseReport.Interface.address` holds the interface's IPv4 address. Off by default, so a report can be
    /// logged without addresses.
    public var reportIncludesAddresses: Bool

    public init(interval: Duration = .seconds(1), probeSubnetWhenBroadcastFails: Bool = true,
                alwaysProbeSubnet: Bool = false, reportIncludesAddresses: Bool = false,
                onReport: (@Sendable (BrowseReport) -> Void)? = nil) {
        self.interval = interval
        self.probeSubnetWhenBroadcastFails = probeSubnetWhenBroadcastFails
        self.alwaysProbeSubnet = alwaysProbeSubnet
        self.reportIncludesAddresses = reportIncludesAddresses
        self.onReport = onReport
    }

    public func browse(timeout: Duration = .seconds(5),
                       stopWhen: @escaping @Sendable (DiscoveredScanner) -> Bool = { _ in false })
        async throws -> [DiscoveredScanner] {
        try await browse(interfaces: IPv4Interface.current(), timeout: timeout, stopWhen: stopWhen) { try ProbeSocket() }
    }

    /// The browse itself, with its interfaces and socket given (tests pass a simulated socket).
    func browse(interfaces: [IPv4Interface], timeout: Duration,
                stopWhen: @escaping @Sendable (DiscoveredScanner) -> Bool,
                socket makeSocket: @escaping @Sendable () throws -> any ProbeSending) async throws -> [DiscoveredScanner] {
        let report = onReport
        let started = ContinuousClock.now
        var empty = BrowseReport(interfaces: [], includeAddresses: reportIncludesAddresses)
        guard !interfaces.isEmpty else {
            empty.outcome = .noInterfaces
            report?(empty)
            throw ScannerError.network("no IPv4 network to search")
        }
        let stop = LockedBox(false)
        let settings = Settings(interval: interval, sweep: probeSubnetWhenBroadcastFails, always: alwaysProbeSubnet,
                                includeAddresses: reportIncludesAddresses)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    var progress = BrowseReport(interfaces: interfaces, includeAddresses: settings.includeAddresses)
                    let result = Result {
                        let socket = try makeSocket()
                        defer { socket.close() }
                        return try Self.run(socket, interfaces: interfaces, timeout: timeout, settings: settings,
                                            stopWhen: stopWhen, stop: stop, report: &progress)
                    }
                    switch result {
                    case .success: break
                    case .failure(let error as ProbeSocketFailure): progress.outcome = .socketFailed(errno: error.errno)
                    case .failure(is CancellationError): progress.outcome = .cancelled
                    case .failure: break
                    }
                    progress.duration = ContinuousClock.now - started
                    report?(progress)
                    continuation.resume(with: result.mapError { error in
                        (error as? ProbeSocketFailure).map { ScannerError.network($0.description) } ?? error
                    })
                }
            }
        } onCancel: {
            stop.value = true
        }
    }

    struct Settings: Sendable {
        let interval: Duration
        let sweep: Bool
        let always: Bool
        let includeAddresses: Bool
    }

    /// The errors a broadcast send can get when it is refused rather than lost.
    static let refusals: Set<Int32> = [EHOSTUNREACH, EACCES, EPERM, ENETUNREACH]

    static func run(_ socket: any ProbeSending, interfaces: [IPv4Interface], timeout: Duration, settings: Settings,
                    stopWhen: @Sendable (DiscoveredScanner) -> Bool, stop: LockedBox<Bool>,
                    report: inout BrowseReport) throws -> [DiscoveredScanner] {
        var found: [DiscoveredScanner] = []
        var probeSubnet: Set<String> = []  // where broadcast was refused, or went unanswered
        // A scheduled sweep may never run. Only attribute replies to probes after sending them.
        var probedOneByOne: Set<String> = []
        if settings.always {
            probeSubnet = Set(interfaces.map(\.name))
            for index in report.interfaces.indices { report.interfaces[index].probeReason = .always }
        }
        let deadline = ContinuousClock.now + timeout
        var nextRound = ContinuousClock.now
        var sweepsLeft = 2  // probing a whole subnet is a lot of packets: twice is enough to wake a scanner
        report.outcome = .timedOut
        while ContinuousClock.now < deadline {
            if stop.value { throw CancellationError() }
            if ContinuousClock.now >= nextRound {
                for (index, interface) in interfaces.enumerated() {
                    let probes = VENS.discoveryProbes(hostIP: interface.address, replyPort: socket.localPort)
                    if !probeSubnet.contains(interface.name) {
                        for probe in probes {
                            let error = socket.send(probe, to: interface.broadcast)
                            report.interfaces[index].recordBroadcast(error)
                            if error != 0, settings.sweep, refusals.contains(error) {
                                probeSubnet.insert(interface.name)
                                report.interfaces[index].probeReason = .broadcastRefused(errno: error)
                            }
                        }
                    }
                    if probeSubnet.contains(interface.name), sweepsLeft > 0 {
                        if report.interfaces[index].probeReason == nil {
                            report.interfaces[index].probeReason = .broadcastUnanswered
                        }
                        guard let hosts = interface.otherHosts() else {
                            report.interfaces[index].subnetTooLargeToProbe = true
                            continue
                        }
                        for host in hosts {
                            for probe in probes { report.interfaces[index].recordProbe(socket.send(probe, to: host)) }
                        }
                        if !hosts.isEmpty { probedOneByOne.insert(interface.name) }
                        report.interfaces[index].addressesProbed = hosts.count
                        report.interfaces[index].probeSweeps += 1
                    }
                }
                if !probeSubnet.isEmpty { sweepsLeft -= 1 }
                report.rounds += 1
                if settings.sweep, Self.broadcastLooksSilent(rounds: report.rounds, found: found.count) {
                    probeSubnet.formUnion(interfaces.map(\.name))
                }
                nextRound = ContinuousClock.now + settings.interval
            }
            while let (reply, sender) = socket.receive() {
                guard let scanner = Self.accept(reply, from: sender, interfaces: interfaces, probedOneByOne: probedOneByOne)
                else {
                    report.repliesIgnored += 1
                    continue
                }
                guard !found.contains(where: { $0.announcement.ipAddress == sender }) else { continue }
                if let index = interfaces.firstIndex(where: { $0.address == scanner.localIPv4 }) {
                    if scanner.method == .subnetProbe {
                        report.interfaces[index].scannersFromProbe += 1
                    } else {
                        report.interfaces[index].scannersFromBroadcast += 1
                    }
                }
                found.append(scanner)
                if stopWhen(scanner) {
                    report.outcome = .found
                    return found
                }
            }
            socket.wait(milliseconds: 50)
        }
        return found
    }

    /// A reply worth keeping: nothing authenticates one, so only announcements sent from the address they
    /// name, by a host on one of the searched subnets, count.
    static func accept(_ reply: [UInt8], from sender: [UInt8], interfaces: [IPv4Interface],
                       probedOneByOne: Set<String>) -> DiscoveredScanner? {
        guard let announcement = VENS.Announcement(reply, sender: sender), announcement.ipAddress == sender,
              let interface = interfaces.first(where: { sameSubnet(sender, $0) })
        else { return nil }
        return DiscoveredScanner(announcement: announcement, localIPv4: interface.address,
                                 method: probedOneByOne.contains(interface.name) ? .subnetProbe : .broadcast)
    }

    /// Two rounds of broadcasts with no answer at all: probe each address too, in case broadcasts are being
    /// dropped rather than refused. (A scanner that is off costs two sweeps of the subnet.)
    static func broadcastLooksSilent(rounds: Int, found: Int) -> Bool {
        found == 0 && rounds >= 2
    }

    static func sameSubnet(_ address: [UInt8], _ interface: IPv4Interface) -> Bool {
        UInt32(bytes: address) & UInt32(bytes: interface.netmask)
            == UInt32(bytes: interface.address) & UInt32(bytes: interface.netmask)
    }
}

/// What a socket for discovery does; `ProbeSocket` on a device, a simulated one in tests.
protocol ProbeSending: AnyObject {
    var localPort: UInt16 { get }
    /// Sends one datagram to `ip` on the discovery port; returns 0 or the errno.
    func send(_ bytes: [UInt8], to ip: [UInt8]) -> Int32
    /// The next waiting datagram and its sender, or nil if none is waiting.
    func receive() -> ([UInt8], [UInt8])?
    /// Waits until a datagram arrives or `milliseconds` pass.
    func wait(milliseconds: Int32)
    func close()
}

/// The discovery socket could not be made: which call failed, and its errno.
struct ProbeSocketFailure: Error, CustomStringConvertible {
    let call: String
    let errno: Int32
    var description: String { "\(call): errno \(errno)" }
}

/// A non-blocking UDP socket allowed to broadcast.
final class ProbeSocket: ProbeSending {
    private let fd: Int32
    let localPort: UInt16

    init() throws {
        let descriptor = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else { throw ProbeSocketFailure(call: "socket", errno: errno) }
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        var any = sockaddr_in()
        any.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        any.sin_family = sa_family_t(AF_INET)
        let bound = withUnsafePointer(to: &any) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let error = errno
            Darwin.close(descriptor)
            throw ProbeSocketFailure(call: "bind", errno: error)
        }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        fd = descriptor
        localPort = UInt16(bigEndian: local.sin_port)
    }

    /// Sends one datagram to `ip` on the discovery port; returns 0 or the errno.
    func send(_ bytes: [UInt8], to ip: [UInt8]) -> Int32 {
        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = VENS.discoveryPort.bigEndian
        destination.sin_addr.s_addr = UInt32(bytes: ip).bigEndian
        let sent = bytes.withUnsafeBytes { buffer in
            withUnsafePointer(to: &destination) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, buffer.baseAddress, buffer.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return sent < 0 ? errno : 0
    }

    /// The next waiting datagram and its sender, or nil if none is waiting.
    func receive() -> ([UInt8], [UInt8])? {
        var buffer = [UInt8](repeating: 0, count: 512)
        var sender = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let count = buffer.withUnsafeMutableBytes { bytes in
            withUnsafeMutablePointer(to: &sender) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, bytes.baseAddress, bytes.count, 0, $0, &length)
                }
            }
        }
        guard count > 0 else { return nil }
        return (Array(buffer.prefix(count)), UInt32(bigEndian: sender.sin_addr.s_addr).bytes)
    }

    /// Waits until a datagram arrives or `milliseconds` pass.
    func wait(milliseconds: Int32) {
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        _ = poll(&descriptor, 1, milliseconds)
    }

    func close() {
        Darwin.close(fd)
    }
}
