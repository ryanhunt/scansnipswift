import ScanSnipProtocol
import ScanSnipScanner

/// What one SCSI command over USB returned.
public struct SCSIResult: Sendable, Equatable {
    /// The data read back (may be shorter than asked for).
    public let data: [UInt8]
    public let status: FujitsuUSB.StatusPacket

    public init(data: [UInt8], status: FujitsuUSB.StatusPacket) {
        self.data = data
        self.status = status
    }
}

/// Runs SCSI commands on a scanner over USB: the 31-byte command block, optional data out, data in, then the
/// 13-byte status packet. `IOUSBHostChannel` and `IOUSBLibChannel` are the macOS implementations (`USBChannel.open()`
/// picks one), `DriverKitChannel` the iPadOS one; tests use a simulated scanner.
public protocol SCSIChannel: Sendable {
    /// The USB identity, when known. A Ricoh variant may return the older model's name in INQUIRY.
    var connectedModel: ScanSnapModel? { get }
    /// One command. `inputLength` is the most data to read back (0 for none).
    func run(_ cdb: [UInt8], output: [UInt8], inputLength: Int, timeout: Duration) async throws -> SCSIResult
    func close() async
    /// Clears what an earlier session left on the pipes (a halt, data still queued from a command cut short) and
    /// returns the bytes dropped. `USBScanner.recover()` calls it. The default does nothing.
    func flush() async -> Int
}

extension SCSIChannel {
    public var connectedModel: ScanSnapModel? { nil }
    public func flush() async -> Int { 0 }
}
