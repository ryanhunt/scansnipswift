import Foundation
import ScanSnipProtocol
import ScanSnipScanner

/// Blocking transfers on a scanner's bulk OUT and bulk IN endpoints: IOUSBHost on macOS, the driver extension on
/// iPadOS, a fake in tests.
protocol BulkPipes {
    /// One bulk OUT transfer of all of `bytes`.
    func write(_ bytes: [UInt8], timeout: TimeInterval) throws
    /// One bulk IN transfer of at most `length` bytes; fewer when the device ends it with a short packet.
    func read(_ length: Int, timeout: TimeInterval) throws -> [UInt8]
}

/// One SCSI command over USB, the way every ScanSnap channel frames it: the 31-byte command block, the data out
/// (if any), the data in (if any), then the 13-byte status packet.
enum BulkCommand {
    /// How long to wait for a status packet after a failed data phase.
    static let statusAfterFailureTimeout: TimeInterval = 3

    /// Runs `cdb`. A data in phase longer than `maximumTransfer` is read in several transfers (keep it a multiple
    /// of the endpoint's packet size, 512 bytes on USB 2), and ends early at a short transfer.
    static func run(_ cdb: [UInt8], output: [UInt8], inputLength: Int, timeout: TimeInterval, on pipes: some BulkPipes,
                    maximumTransfer: Int = .max) throws -> SCSIResult {
        try pipes.write(FujitsuUSB.commandBlock(cdb), timeout: timeout)
        if !output.isEmpty { try pipes.write(output, timeout: timeout) }
        var data: [UInt8] = []
        if inputLength > 0 {
            do {
                while data.count < inputLength {
                    let asked = min(maximumTransfer, inputLength - data.count)
                    let chunk = try pipes.read(asked, timeout: timeout)
                    data += chunk
                    if chunk.count < asked { break }
                }
            } catch {
                // A failed data phase may still be followed by a status packet saying why (as Scan handles).
                if let packet = try? pipes.read(FujitsuUSB.statusPacketLength, timeout: statusAfterFailureTimeout),
                   let status = FujitsuUSB.StatusPacket(packet), !status.isGood {
                    return SCSIResult(data: [], status: status)
                }
                throw error
            }
        }
        let packet = try pipes.read(FujitsuUSB.statusPacketLength, timeout: timeout)
        guard let status = FujitsuUSB.StatusPacket(packet) else {
            throw ScannerError.protocolError(.truncated(expected: FujitsuUSB.statusPacketLength, actual: packet.count))
        }
        return SCSIResult(data: data, status: status)
    }
}

extension BulkCommand {
    /// Reads and drops whatever the scanner still holds for a session that ended mid-command (an app killed while
    /// reading a page): until that is read, the scanner refuses every new command (writes time out), and reading it
    /// in pieces smaller than it sends overruns. Reads of `transferSize` until one times out or comes back empty;
    /// returns the bytes dropped (0 on a scanner with nothing pending, after one `timeout`).
    static func drain(on pipes: some BulkPipes, transferSize: Int, timeout: TimeInterval = 0.3,
                      maximum: Int = 256 << 20) -> Int {
        var dropped = 0
        while dropped < maximum {
            guard let chunk = try? pipes.read(transferSize, timeout: timeout), !chunk.isEmpty else { break }
            dropped += chunk.count
        }
        return dropped
    }
}

/// A Boolean behind a lock.
final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false

    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
