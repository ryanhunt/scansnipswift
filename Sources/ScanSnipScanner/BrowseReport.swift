import Darwin

/// How one `BroadcastBrowser` browse went, for logs and support: per interface, whether the broadcasts were sent or
/// refused (with the errno), whether the subnet was probed one by one and how many addresses, and where each scanner's
/// reply came from. It holds no address unless `BroadcastBrowser.reportIncludesAddresses` is set, so `description`
/// can be logged as it is.
///
/// Telling a refusal from silence: a send the system refuses fails at once with an errno (`broadcastErrno`,
/// `probeErrno`), while "no scanner answered" has every send succeed and no reply. Apple's TN3179 says macOS blocks a
/// program's local network operations until the user grants it the Local Network privilege, but names no errno for a
/// blocked BSD send, and a blocked send that reports success would look like silence. Not yet checked on a Mac with
/// the privilege denied.
public struct BrowseReport: Sendable, CustomStringConvertible {
    /// How the browse ended.
    public enum Outcome: Sendable, Equatable {
        /// The time ran out; any scanners found are in the browse's result.
        case timedOut
        /// A scanner satisfied `stopWhen`.
        case found
        case cancelled
        /// No interface was up, broadcast-capable and not link-local: nothing was sent.
        case noInterfaces
        /// The discovery socket could not be made or bound: nothing was sent.
        case socketFailed(errno: Int32)
    }

    /// Why an interface's subnet was probed one address at a time.
    public enum ProbeReason: Sendable, Equatable {
        /// `BroadcastBrowser.alwaysProbeSubnet`.
        case always
        /// A broadcast send failed with this errno.
        case broadcastRefused(errno: Int32)
        /// Two rounds of broadcasts went out and nothing answered.
        case broadcastUnanswered
    }

    public struct Interface: Sendable, Equatable {
        /// The BSD name, such as `en0`. Not a guide to which interface is Wi-Fi.
        public let name: String
        /// The subnet's prefix length, such as 24.
        public let prefixLength: Int
        /// The interface's IPv4 address, only with `BroadcastBrowser.reportIncludesAddresses`.
        public let address: [UInt8]?
        /// Broadcast datagrams sent (one per dialect, each round), and how many of them failed.
        public internal(set) var broadcastsSent = 0
        public internal(set) var broadcastFailures = 0
        /// The errno of the latest failed broadcast send, if any failed.
        public internal(set) var broadcastErrno: Int32?
        /// Why the subnet was probed one by one; nil if it was not.
        public internal(set) var probeReason: ProbeReason?
        /// The subnet is larger than /22, so it was not probed one by one even though `probeReason` is set.
        public internal(set) var subnetTooLargeToProbe = false
        /// The addresses on the subnet that were probed, and how many times the subnet was swept (at most two).
        public internal(set) var addressesProbed = 0
        public internal(set) var probeSweeps = 0
        /// Probe datagrams sent to single addresses, how many failed, and the latest failure's errno.
        public internal(set) var probesSent = 0
        public internal(set) var probeFailures = 0
        public internal(set) var probeErrno: Int32?
        /// Scanners found on this interface's subnet, by how the reply was counted: before or after the subnet was
        /// probed one by one (a reply to a broadcast that arrives after probing began counts as a probe's).
        public internal(set) var scannersFromBroadcast = 0
        public internal(set) var scannersFromProbe = 0

        init(_ interface: IPv4Interface, includeAddress: Bool) {
            name = interface.name
            prefixLength = interface.netmask.reduce(0) { $0 + $1.nonzeroBitCount }
            address = includeAddress ? interface.address : nil
        }

        mutating func recordBroadcast(_ error: Int32) {
            broadcastsSent += 1
            if error != 0 {
                broadcastFailures += 1
                broadcastErrno = error
            }
        }

        mutating func recordProbe(_ error: Int32) {
            probesSent += 1
            if error != 0 {
                probeFailures += 1
                probeErrno = error
            }
        }
    }

    public internal(set) var interfaces: [Interface]
    public internal(set) var outcome: Outcome = .timedOut
    /// Rounds of sends (about one a second).
    public internal(set) var rounds = 0
    /// Datagrams that were not a scanner's announcement sent from the address it names, on a searched subnet.
    public internal(set) var repliesIgnored = 0
    public internal(set) var duration: Duration = .zero

    init(interfaces: [IPv4Interface], includeAddresses: Bool) {
        self.interfaces = interfaces.map { Interface($0, includeAddress: includeAddresses) }
    }

    /// Every send on every interface failed: nothing left this host. The likeliest causes are a network policy, such
    /// as macOS's Local Network privilege not (yet) granted, or the network going down. False when nothing was sent.
    public var everySendFailed: Bool {
        let sent = interfaces.reduce(0) { $0 + $1.broadcastsSent + $1.probesSent }
        let failed = interfaces.reduce(0) { $0 + $1.broadcastFailures + $1.probeFailures }
        return sent > 0 && failed == sent
    }

    /// One line, without addresses unless the report holds them, for example
    /// `timedOut after 6.0 s, 6 rounds; en0/24: broadcast 2 sent, 2 failed (EHOSTUNREACH), probed 253 addresses x2
    /// (broadcast refused: EHOSTUNREACH), 1012 probes, 1012 failed (EHOSTUNREACH); no scanner`.
    public var description: String {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        var text = "\(outcomeText) after \(String(format: "%.1f", seconds)) s, \(rounds) round\(rounds == 1 ? "" : "s")"
        for interface in interfaces {
            var line = interface.name
            if let address = interface.address { line += " " + address.map(String.init).joined(separator: ".") }
            line += "/\(interface.prefixLength): broadcast \(interface.broadcastsSent) sent"
            if interface.broadcastFailures > 0 {
                line += ", \(interface.broadcastFailures) failed (\(Self.errnoName(interface.broadcastErrno)))"
            }
            if let reason = interface.probeReason {
                if interface.subnetTooLargeToProbe {
                    line += ", subnet too large to probe"
                } else {
                    line += ", probed \(interface.addressesProbed) addresses x\(interface.probeSweeps)"
                }
                line += " (" + Self.reasonText(reason) + ")"
                if interface.probesSent > 0 {
                    line += ", \(interface.probesSent) probes"
                    if interface.probeFailures > 0 {
                        line += ", \(interface.probeFailures) failed (\(Self.errnoName(interface.probeErrno)))"
                    }
                }
            }
            if interface.scannersFromBroadcast + interface.scannersFromProbe > 0 {
                line += ", scanners: \(interface.scannersFromBroadcast) by broadcast, \(interface.scannersFromProbe) by probe"
            }
            text += "; " + line
        }
        if repliesIgnored > 0 { text += "; \(repliesIgnored) replies ignored" }
        if interfaces.allSatisfy({ $0.scannersFromBroadcast + $0.scannersFromProbe == 0 }) { text += "; no scanner" }
        return text
    }

    private var outcomeText: String {
        switch outcome {
        case .timedOut: "timedOut"
        case .found: "found"
        case .cancelled: "cancelled"
        case .noInterfaces: "noInterfaces"
        case .socketFailed(let error): "socketFailed (\(Self.errnoName(error)))"
        }
    }

    private static func reasonText(_ reason: ProbeReason) -> String {
        switch reason {
        case .always: "always"
        case .broadcastRefused(let error): "broadcast refused: \(errnoName(error))"
        case .broadcastUnanswered: "broadcast unanswered"
        }
    }

    /// The symbolic name of an errno a discovery send can get, such as `EHOSTUNREACH`, else `errno <n>`.
    public static func errnoName(_ error: Int32?) -> String {
        guard let error else { return "none" }
        let names: [Int32: String] = [
            EHOSTUNREACH: "EHOSTUNREACH", ENETUNREACH: "ENETUNREACH", EACCES: "EACCES", EPERM: "EPERM",
            ENETDOWN: "ENETDOWN", EHOSTDOWN: "EHOSTDOWN", EADDRNOTAVAIL: "EADDRNOTAVAIL", ENOBUFS: "ENOBUFS",
            EMSGSIZE: "EMSGSIZE", EAGAIN: "EAGAIN", ECONNREFUSED: "ECONNREFUSED",
        ]
        return names[error] ?? "errno \(error)"
    }
}
