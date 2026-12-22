import Foundation
import ScanSnipProtocol
import ScanSnipScanner

/// The scanner the user chose last, in a file on this Mac (its name holds the serial number, its identity the MAC
/// address, so it is never printed).
public struct SavedScanner: Sendable {
    /// What the file says. A file that is there and cannot be read is not the same as no file: a scanner was chosen, and
    /// taking the first one found instead could be another one.
    public enum Record: Equatable, Sendable {
        case missing
        case unreadable
        case scanner(RememberedScanner)
    }

    public let file: URL

    public init(file: URL) {
        self.file = file
    }

    public func read() -> Record {
        do {
            return .scanner(try JSONDecoder().decode(RememberedScanner.self, from: Data(contentsOf: file)))
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            return .unreadable
        }
    }

    /// Replaces the saved scanner. Call it only with the scanner that was saved, found again, or one the user chose by
    /// its address.
    public func save(_ scanner: DiscoveredScanner) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(scanner.remembered).write(to: file, options: .atomic)
    }
}

/// Why a command given no address has no scanner to use. Nothing was registered, fed or written.
public enum ScannerChoiceError: Error, Equatable, CustomStringConvertible {
    /// The saved scanner did not answer; others may have.
    case savedScannerNotFound
    /// The file with the saved scanner cannot be read.
    case unreadableRecord
    /// The file has no MAC address: an older version wrote it, or the scanner announced none.
    case unverifiedRecord
    /// Nothing is saved, and a change to a scanner's settings needs a chosen scanner.
    case nothingSaved
    /// Nothing is saved, and no scanner this command can use answered.
    case noneFound
    /// Nothing is saved, and several scanners answered, at these addresses.
    case several([String])

    public var description: String {
        let choose = "Run scansnip discover, then give the scanner's address once; the tool saves it"
        return switch self {
        case .savedScannerNotFound:
            "the saved scanner did not answer, and no other scanner was used. Check that it is on and on this network, "
                + "or give another scanner's address"
        case .unreadableRecord: "the saved scanner cannot be read. " + choose
        case .unverifiedRecord:
            "the saved scanner has no MAC address on record, so it cannot be told from another one. " + choose
        case .nothingSaved: "no scanner is saved, and this changes a scanner's settings. " + choose
        case .noneFound: "no scanner answered that this command can use"
        case .several(let addresses): "\(addresses.count) scanners answered (\(addresses.joined(separator: ", "))): give one's address"
        }
    }
}

/// The scanner for a command given no address: the saved one and no other, or, with nothing saved, the only one that
/// answers. `changesSettings` needs a saved one.
///
/// A saved scanner is returned whatever its dialect, so the command can say why it does not take that model; an iX2500
/// only where the command asks for it.
public func savedOrOnlyScanner(
    _ record: SavedScanner.Record, wiFiProtocols: Set<ScanSnapModel.WiFiProtocol>, changesSettings: Bool = false,
    addressTimeout: Duration = .seconds(4), browseTimeout: Duration = .seconds(6),
    transport: @Sendable (String) -> any VENSTransport = { NetworkTransport(host: $0, connectTimeout: .seconds(4)) },
    browser: any ScannerBrowser = BroadcastBrowser()
) async throws -> DiscoveredScanner {
    switch record {
    case .unreadable:
        throw ScannerChoiceError.unreadableRecord
    case .scanner(let saved):
        do {
            return try await ScannerDiscovery.locateSelected(
                saved, addressTimeout: addressTimeout, browseTimeout: browseTimeout,
                wiFiProtocols: wiFiProtocols.union([.vens, .ssnr]), transport: transport, browser: browser)
        } catch ScannerError.selectionUnverified {
            throw ScannerChoiceError.unverifiedRecord
        } catch ScannerError.selectedScannerNotFound {
            throw ScannerChoiceError.savedScannerNotFound
        }
    case .missing:
        guard !changesSettings else { throw ScannerChoiceError.nothingSaved }
        // The whole browse: the first to answer need not be the only one.
        let found = try await browser.browse(timeout: browseTimeout) { _ in false }
        try Task.checkCancellation()
        let usable = found.filter { $0.isUsable(with: wiFiProtocols) }
        guard let only = usable.first else { throw ScannerChoiceError.noneFound }
        guard usable.count == 1 else { throw ScannerChoiceError.several(usable.map(\.host)) }
        return only
    }
}
