#if os(macOS)
import Foundation
import IOKit
import IOUSBHost
import ScanSnipProtocol
import ScanSnipScanner

/// A ScanSnap on USB, through Apple's IOUSBHost framework (no libusb, no driver), for unsandboxed processes. macOS
/// only; in the App Sandbox use `IOUSBLibChannel` (or `USBChannel.open()`, which picks), on iPadOS `DriverKitChannel`.
///
/// The scanner's one interface is vendor-specific with a bulk OUT and a bulk IN endpoint (on the iX100, `0x02`
/// and `0x81`) and no driver attached, so an ordinary process can open it. Transfers block, so they run on a
/// serial queue of the channel's own, never on Swift's cooperative threads.
public final class IOUSBHostChannel: SCSIChannel, BulkPipes, @unchecked Sendable {
    private let interface: IOUSBHostInterface
    private let bulkIn: IOUSBHostPipe
    private let bulkOut: IOUSBHostPipe
    private let queue = DispatchQueue(label: "scansnip.usb")
    private let closed = LockedFlag()

    public let connectedModel: ScanSnapModel?

    /// A ScanSnap on USB, found without opening it (the same for both macOS transports).
    public typealias Connected = USBChannel.Connected

    /// The ScanSnaps connected now.
    public static func connected() -> [Connected] {
        USBChannel.connected()
    }

    /// The product IDs of ScanSnaps connected now.
    public static func connectedProductIDs() -> [UInt16] {
        connected().map(\.productID)
    }

    /// Opens the first connected ScanSnap with one of `productIDs` (any listed device if empty) and, if given, at
    /// `locationID`.
    ///
    /// In the App Sandbox this fails: IOUSBHost is refused the interface (`kIOReturnNotPermitted` inside, reported as
    /// `kIOReturnInternalError`) even with
    /// `com.apple.security.device.usb`. Use `USBChannel.open()`, which picks `IOUSBLibChannel` there.
    public static func open(productIDs: [UInt16] = ScanSnapModel.allUSBProductIDs,
                            locationID: UInt32? = nil) throws -> IOUSBHostChannel {
        try open(productIDs: productIDs, locationID: locationID, reportingNotPermitted: false)
    }

    /// `open`, but the App Sandbox's refusal (`USBChannel.isRefusal`) throws `USBChannel.NotPermitted` (holding the
    /// error `open` throws for it) when `reportingNotPermitted`, so `USBChannel` can try IOUSBLib instead.
    static func open(productIDs: [UInt16], locationID: UInt32?, reportingNotPermitted: Bool) throws -> IOUSBHostChannel {
        var found = USBRegistry.interfaces()
        defer { for candidate in found { IOObjectRelease(candidate.service) } }
        let candidate = try USBRegistry.take(from: &found, productIDs: productIDs, locationID: locationID)
        let service = candidate.service
        defer { IOObjectRelease(service) }
        let interface: IOUSBHostInterface
        do {
            interface = try IOUSBHostInterface(__ioService: service, options: [], queue: nil, interestHandler: nil)
        } catch {
            let failure = ScannerError.network("cannot open the USB interface: \(error.localizedDescription)")
            if reportingNotPermitted && USBChannel.isRefusal(error) { throw USBChannel.NotPermitted(error: failure) }
            throw failure
        }
        var bulkIn: IOUSBHostPipe?, bulkOut: IOUSBHostPipe?
        for address in Array(0x01...0x0F) + Array(0x81...0x8F) {
            guard let pipe = try? interface.copyPipe(withAddress: address) else { continue }
            if address & 0x80 != 0 { bulkIn = bulkIn ?? pipe } else { bulkOut = bulkOut ?? pipe }
        }
        guard let bulkIn, let bulkOut else {
            interface.destroy()
            throw ScannerError.network("the USB interface has no bulk endpoints")
        }
        // Clear any halt a process that stopped mid-command left on an endpoint. (An iX100 left stuck by an
        // aborted run, every transfer timing out, needed turning off and on; this did not recover it.)
        try? bulkOut.clearStall()
        try? bulkIn.clearStall()
        return IOUSBHostChannel(model: candidate.model, interface: interface, bulkIn: bulkIn, bulkOut: bulkOut)
    }

    private init(model: ScanSnapModel?, interface: IOUSBHostInterface, bulkIn: IOUSBHostPipe, bulkOut: IOUSBHostPipe) {
        self.connectedModel = model
        self.interface = interface
        self.bulkIn = bulkIn
        self.bulkOut = bulkOut
    }

    deinit {
        if !closed.value { interface.destroy() }
    }

    public func run(_ cdb: [UInt8], output: [UInt8], inputLength: Int, timeout: Duration) async throws -> SCSIResult {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                continuation.resume(with: Result { try runBlocking(cdb, output: output, inputLength: inputLength,
                                                                   timeout: timeout.timeInterval) })
            }
        }
    }

    public func close() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if !closed.value {
                    closed.value = true
                    interface.destroy()
                }
                continuation.resume()
            }
        }
    }

    /// Clears a halt on both pipes, then reads and drops whatever the scanner still holds (`BulkCommand.drain`).
    public func flush() async -> Int {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard !closed.value else { return continuation.resume(returning: 0) }
                try? bulkOut.clearStall()
                try? bulkIn.clearStall()
                continuation.resume(returning: BulkCommand.drain(on: self, transferSize: Self.drainTransferSize))
            }
        }
    }

    /// The read size for draining: a multiple of any bulk packet size, so no read overruns.
    static let drainTransferSize = 1 << 20

    // MARK: Blocking transfers (on `queue`)

    private func runBlocking(_ cdb: [UInt8], output: [UInt8], inputLength: Int, timeout: TimeInterval) throws -> SCSIResult {
        guard !closed.value else { throw ScannerError.connectionClosed("USB channel closed") }
        return try BulkCommand.run(cdb, output: output, inputLength: inputLength, timeout: timeout, on: self)
    }

    func write(_ bytes: [UInt8], timeout: TimeInterval) throws {
        let data = NSMutableData(bytes: bytes, length: bytes.count)
        var sent = 0
        do {
            try bulkOut.__sendIORequest(with: data, bytesTransferred: &sent, completionTimeout: timeout)
        } catch {
            try? bulkOut.clearStall()
            throw ScannerError.network("USB write: \(error.localizedDescription) (\(String(format: "0x%08x", UInt32(truncatingIfNeeded: (error as NSError).code))))")
        }
        guard sent == bytes.count else { throw ScannerError.network("USB write: sent \(sent) of \(bytes.count) bytes") }
    }

    func read(_ length: Int, timeout: TimeInterval) throws -> [UInt8] {
        guard let data = NSMutableData(length: length) else { throw ScannerError.network("out of memory") }
        var received = 0
        do {
            try bulkIn.__sendIORequest(with: data, bytesTransferred: &received, completionTimeout: timeout)
        } catch {
            try? bulkIn.clearStall()
            throw ScannerError.network("USB read of \(length) bytes: \(error.localizedDescription) (\(String(format: "0x%08x", UInt32(truncatingIfNeeded: (error as NSError).code))))")
        }
        return Array(UnsafeBufferPointer(start: data.bytes.assumingMemoryBound(to: UInt8.self), count: received))
    }
}

#endif
