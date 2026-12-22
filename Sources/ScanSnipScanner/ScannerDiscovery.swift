import os
import ScanSnipProtocol

/// A scanner that answered discovery, and how this host reaches it.
public struct DiscoveredScanner: Sendable, Equatable {
    /// How a scanner was found.
    public enum Method: Sendable, Equatable {
        /// At an address given by the app (`ScannerDiscovery.find`).
        case address
        /// By a broadcast probe.
        case broadcast
        /// By probing each address on the subnet, where broadcast was refused (iOS without the multicast
        /// entitlement).
        case subnetProbe
    }

    public let announcement: VENS.Announcement
    /// This host's IPv4 address on the route to the scanner; the registration carries it.
    public let localIPv4: [UInt8]
    public let method: Method

    public init(announcement: VENS.Announcement, localIPv4: [UInt8], method: Method = .address) {
        self.announcement = announcement
        self.localIPv4 = localIPv4
        self.method = method
    }

    public var model: ScanSnapModel? { announcement.knownModel }

    /// A warning when the scanner is a model not yet checked on hardware (`ScanSnapModel.untestedWarning`), for the
    /// app to show its user; nil for a checked or unknown model. `ScannerDiscovery.locate` also logs it.
    public var untestedWarning: String? { model?.untestedWarning }

    /// The dialect it answered in: `WiFiScanner` speaks `.vens` (iX500, iX100, iX110), `IX1500Scanner` `.ssnr` (iX1500,
    /// and the iX1600, not yet checked on hardware). The iX2500 uses its own HTTPS client.
    public var wiFiProtocol: ScanSnapModel.WiFiProtocol { announcement.wiFiProtocol }

    /// Whether this is a known model that a client for one of `wiFiProtocols` can drive, for picking from a browse's
    /// results as `ScannerDiscovery` does. The iX110 counts only when it answered in `.vens`.
    public func isUsable(with wiFiProtocols: Set<ScanSnapModel.WiFiProtocol>) -> Bool {
        model?.wiFi.map(wiFiProtocols.contains) == true && (model != .iX110 || wiFiProtocol == .vens)
    }

    /// The scanner's IPv4 address as text, for `NetworkTransport(host:)`.
    public var host: String { announcement.ipAddress.map(String.init).joined(separator: ".") }

    /// What to save to find this scanner again next time (`ScannerDiscovery.locateSelected` or `locate`).
    public var remembered: RememberedScanner {
        RememberedScanner(host: host, name: announcement.name, identity: ScannerIdentity(announcement))
    }
}

/// A scanner to look for: its last address, its name, and the identity that tells it from every other scanner.
/// The name holds the serial number and the identity the MAC address, so keep it on the device; it is not meant for
/// logs.
public struct RememberedScanner: Codable, Sendable, Equatable {
    public var host: String
    public var name: String?
    /// The scanner's model and Wi-Fi MAC address, which `ScannerDiscovery.locateSelected` needs. Nil in a record saved
    /// by a version without it, for a scanner whose discovery reply gave no usable MAC address, and in a record whose
    /// identity cannot be read. The address and name then help to find candidates, and the user has to choose again.
    public var identity: ScannerIdentity?

    public init(host: String, name: String? = nil, identity: ScannerIdentity? = nil) {
        self.host = host
        self.name = name
        self.identity = identity
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        host = try container.decode(String.self, forKey: .host)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        // A damaged identity, or one naming a model this version does not know, is no evidence, and no reason to lose
        // the address and name.
        identity = try? container.decodeIfPresent(ScannerIdentity.self, forKey: .identity)
    }
}

/// Which scanner this is: its model and its Wi-Fi MAC address. It stays the same when the scanner is renamed or gets
/// another IP address. It picks a scanner out; it does not authenticate it, since another device can claim any MAC.
public struct ScannerIdentity: Codable, Sendable, Hashable, CustomStringConvertible {
    public let model: ScanSnapModel
    /// Six bytes, never all zero or all `FF`.
    public let macAddress: [UInt8]

    /// Nil for a MAC address that names no scanner: not six bytes, all zero, or all `FF`.
    public init?(model: ScanSnapModel, macAddress: [UInt8]) {
        guard macAddress.count == 6, macAddress.contains(where: { $0 != 0 }), macAddress.contains(where: { $0 != 0xFF })
        else { return nil }
        self.model = model
        self.macAddress = macAddress
    }

    /// The identity in a discovery reply; nil for an unknown model or a reply without a usable MAC address.
    public init?(_ announcement: VENS.Announcement) {
        guard let model = announcement.knownModel else { return nil }
        self.init(model: model, macAddress: announcement.macAddress)
    }

    /// Whether `announcement` comes from this scanner: the same MAC address and the same model.
    public func matches(_ announcement: VENS.Announcement) -> Bool {
        announcement.knownModel == model && announcement.hasMACAddress(macAddress)
    }

    /// The model only: the MAC address stays out of logs.
    public var description: String { model.name }

    private enum CodingKeys: String, CodingKey { case model, macAddress }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let model = ScanSnapModel.matching(name: try container.decode(String.self, forKey: .model))
        let mac = VENS.macAddress(try container.decode(String.self, forKey: .macAddress))
        guard let model, let mac, let identity = ScannerIdentity(model: model, macAddress: mac) else {
            throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath,
                                                    debugDescription: "not a known model and a usable MAC address"))
        }
        self = identity
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(model.name, forKey: .model)
        try container.encode(VENS.macAddressText(macAddress), forKey: .macAddress)
    }
}

/// Finds scanners: at a known address (`find`), on the local networks (`BroadcastBrowser`), or both: the one the user
/// chose and no other (`locateSelected`), or the one found last time if it is there (`locate`).
public enum ScannerDiscovery {
    /// Finds the scanner the user chose earlier, and only that one: the scanner with the saved `identity`, whatever its
    /// name or address is now. Use it before a scan, a standby or a change to the scanner's settings, where another
    /// scanner on the network must not be taken instead. Save the result's `remembered`, which has the new address.
    ///
    /// It tries the saved address first (for up to `addressTimeout`), then searches the local networks and stops as
    /// soon as the scanner answers. Nothing is registered, fed or written.
    /// - Throws: Before sending anything, `ScannerError.selectionUnverified` for a record without an identity (ask the
    ///   user to choose the scanner again) and `ScannerError.unsupportedModel` for a saved model that is driven in none of
    ///   `wiFiProtocols` (an iX1500 needs `.ssnr`). `ScannerError.selectedScannerNotFound` when it did not answer or only
    ///   other scanners did; a refused local-network permission can look the same. `ScannerError.network` when there is no
    ///   network to search or the search's socket fails, and `CancellationError` when the task is cancelled.
    public static func locateSelected(
        _ selected: RememberedScanner, addressTimeout: Duration = .seconds(4), browseTimeout: Duration = .seconds(6),
        wiFiProtocols: Set<ScanSnapModel.WiFiProtocol> = [.vens],
        transport: @Sendable (String) -> any VENSTransport = { NetworkTransport(host: $0, connectTimeout: .seconds(4)) },
        browser: any ScannerBrowser = BroadcastBrowser()
    ) async throws -> DiscoveredScanner {
        guard let identity = selected.identity else { throw ScannerError.selectionUnverified }
        // Whatever that scanner answered could not be used, so searching would end in a wrong "not found".
        guard let dialect = identity.model.wiFi, wiFiProtocols.contains(dialect) else {
            throw ScannerError.unsupportedModel(identity.model.name)
        }
        let matches: @Sendable (DiscoveredScanner) -> Bool = {
            identity.matches($0.announcement) && $0.isUsable(with: wiFiProtocols)
        }
        if let found = try await scanner(at: selected.host, timeout: addressTimeout, transport: transport), matches(found) {
            return warnIfUntested(found)
        }
        let found = try await browser.browse(timeout: browseTimeout, stopWhen: matches)
        try Task.checkCancellation()
        guard let match = found.first(where: matches) else { throw ScannerError.selectedScannerNotFound }
        return warnIfUntested(match)
    }

    /// Whatever scanner answers at `host` within `timeout`; nil for none, or for an empty `host`.
    private static func scanner(at host: String, timeout: Duration,
                                transport: @Sendable (String) -> any VENSTransport) async throws -> DiscoveredScanner? {
        guard !host.isEmpty else { return nil }
        // The whole attempt is capped, connecting included: a moved scanner's old address has no route,
        // and the connection would otherwise wait out its own timeout first.
        let addressed = transport(host)
        let found = try? await withTimeout(timeout) { try await find(using: addressed, timeout: timeout) }
        try Task.checkCancellation()
        return found
    }

    /// Finds the remembered scanner, or any scanner if there is none to remember. Tries the remembered address
    /// first (for up to `addressTimeout`); if nothing answers there, or another scanner does (the address can
    /// change), it searches the local networks with `browser` and prefers the scanner with the remembered name.
    /// Save the result's `remembered` for next time.
    ///
    /// **The remembered scanner is a preference: when it is not there, another one is returned.** That suits a first
    /// search. Once the user has chosen a scanner, use `locateSelected`, which returns that one or throws.
    ///
    /// With nothing remembered, only a known model speaking one of `wiFiProtocols` is taken: `.vens` by default,
    /// for `WiFiScanner`; add `.ssnr` for `IX1500Scanner`. Include `.iX2500` explicitly for experimental HTTPS,
    /// even when remembering a scanner. Show the result's `untestedWarning` to the user.
    public static func locate(
        remembered: RememberedScanner?, addressTimeout: Duration = .seconds(4), browseTimeout: Duration = .seconds(6),
        wiFiProtocols: Set<ScanSnapModel.WiFiProtocol> = [.vens],
        transport: @Sendable (String) -> any VENSTransport = { NetworkTransport(host: $0, connectTimeout: .seconds(4)) },
        browser: any ScannerBrowser = BroadcastBrowser()
    ) async throws -> DiscoveredScanner {
        let usable: @Sendable (DiscoveredScanner) -> Bool = { $0.isUsable(with: wiFiProtocols) }
        // A remembered scanner historically overrides the scan dialect preference. Never hand a
        // scanner requiring HTTPS to a caller expecting a legacy scan client.
        let wanted = remembered?.name
        let matches: @Sendable (DiscoveredScanner) -> Bool = { scanner in
            if scanner.wiFiProtocol == .iX2500 || scanner.model == .iX110, !usable(scanner) { return false }
            return wanted == nil || scanner.announcement.name == wanted
        }
        if let remembered,
           let found = try await scanner(at: remembered.host, timeout: addressTimeout, transport: transport),
           matches(found) {
            return warnIfUntested(found)
        }
        let preferred = wanted == nil ? usable : matches
        let found = try await browser.browse(timeout: browseTimeout, stopWhen: preferred)
        if let match = found.first(where: preferred) ?? found.first(where: usable) {
            return warnIfUntested(match)
        }
        throw ScannerError.noAnswer
    }

    private static let log = Logger(subsystem: "ScanSnip", category: "ScannerDiscovery")

    private static func warnIfUntested(_ scanner: DiscoveredScanner) -> DiscoveredScanner {
        if let warning = scanner.untestedWarning { log.warning("\(warning, privacy: .public)") }
        return scanner
    }

    /// Probes the scanner every `interval` until it answers. A sleeping scanner can take several seconds.
    public static func find(using transport: any VENSTransport, timeout: Duration = .seconds(10),
                            interval: Duration = .seconds(1)) async throws -> DiscoveredScanner {
        var socket = try await transport.datagramSocket(port: VENS.discoveryPort)
        let deadline = ContinuousClock.now + timeout
        do {
            while ContinuousClock.now < deadline {
                // The scanner answers a probe without the client's MAC, so none is sent. One probe per dialect:
                // the iX1500 answers only `ssNR`.
                for probe in VENS.discoveryProbes(hostIP: socket.localIPv4, replyPort: socket.localPort) {
                    try? await socket.send(probe)
                }
                do {
                    let wait = min(interval, max(deadline - ContinuousClock.now, .milliseconds(1)))
                    while let reply = try await socket.receive(timeout: wait) {
                        if let announcement = VENS.Announcement(reply, sender: socket.remoteIPv4),
                           announcement.ipAddress.contains(where: { $0 != 0 }) {
                            await socket.close()
                            return DiscoveredScanner(announcement: announcement, localIPv4: socket.localIPv4)
                        }
                    }
                } catch let error as ScannerError {
                    // The socket closed (for example an ICMP "unreachable" while the scanner wakes): open a new
                    // one after the usual pause, rather than probing again into a socket that cannot hear.
                    guard case .connectionClosed = error else { throw error }
                    await socket.close()
                    try await Task.sleep(for: interval)
                    socket = try await transport.datagramSocket(port: VENS.discoveryPort)
                }
                try Task.checkCancellation()
            }
        } catch {
            await socket.close()
            throw error
        }
        await socket.close()
        throw ScannerError.noAnswer
    }
}

/// Runs `operation`, cancelling it and throwing `ScannerError.timedOut` if it takes longer than `timeout`.
func withTimeout<T: Sendable>(_ timeout: Duration, _ operation: @escaping @Sendable () async throws -> T)
    async throws -> T {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: timeout)
            return nil
        }
        defer { group.cancelAll() }
        guard let first = try await group.next(), let value = first else { throw ScannerError.timedOut("discovery") }
        return value
    }
}
