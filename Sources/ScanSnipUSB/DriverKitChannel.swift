#if os(iOS) || os(macOS)
internal import CScanSnipDriverKit
import Foundation
import ScanSnipProtocol
import ScanSnipScanner

/// A ScanSnap on USB through the ScanSnip driver extension (`Drivers/ScanSnipUSBDriver`): the way to USB on an
/// iPad with an M-series chip, where apps have no USB API of their own. The app embeds the driver, the user turns
/// it on in Settings > General > Drivers, and this channel calls it through IOKit's user-client API. It frames
/// commands exactly as `IOUSBHostChannel` does, so `USBScanner` runs on it unchanged.
///
/// iPhones and iPads with an A-series chip cannot load drivers: use Wi-Fi there. macOS has `IOUSBHostChannel`
/// and needs no driver; this channel builds there too but has not been tried.
///
/// The driver's service exists only while the driver is enabled **and** a scanner is attached, and IOKit cannot
/// tell those apart, so `open` reports both as one error (`notConnectedMessage`).
public final class DriverKitChannel: SCSIChannel, BulkPipes, @unchecked Sendable {
    /// Shown when no driver service is registered.
    public static let notConnectedMessage = "No ScanSnap on USB: is the cable all the way in (a case can stop it), "
        + "the scanner switched on and awake, and the ScanSnip driver turned on in Settings > General > Drivers? "
        + "USB needs an iPad with an M-series chip."

    /// The driver's bundle identifier when it is embedded as `<app bundle ID>.Driver`, as the demo app does.
    public static var defaultDriverBundleID: String? {
        Bundle.main.bundleIdentifier.map { $0 + ".Driver" }
    }

    /// Whether the driver is running for an attached scanner. `driverBundleID` nil matches any app's copy.
    public static func isScannerConnected(driverBundleID: String? = defaultDriverBundleID) -> Bool {
        ssusb_driver_present(driverBundleID)
    }

    /// For diagnosis: one line per registered driver service, with its registry entry ID. A different ID from one
    /// connection to the next means the scanner dropped off USB and came back in between.
    public static func describeDriverServices(driverBundleID: String? = defaultDriverBundleID) -> [String] {
        var buffer = [CChar](repeating: 0, count: 4096)
        _ = ssusb_describe_services(driverBundleID, &buffer, buffer.count)
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            .split(separator: "\n").map(String.init)
    }

    /// Connects to the driver. Only one connection at a time: a second gets "in use".
    public static func open(driverBundleID: String? = defaultDriverBundleID) throws -> DriverKitChannel {
        var connection: ssusb_connection_t = 0
        var vendor: UInt16 = 0, product: UInt16 = 0
        let code = ssusb_open(driverBundleID, &connection, &vendor, &product)
        guard code == 0 else {
            if UInt32(bitPattern: code) == IOReturn.notFound { throw ScannerError.network(notConnectedMessage) }
            throw error("open the ScanSnip driver", code)
        }
        return DriverKitChannel(connection: connection, model: ScanSnapModel.matching(usbVendorID: vendor, productID: product))
    }

    public let connectedModel: ScanSnapModel?
    private let connection: ssusb_connection_t
    private let queue = DispatchQueue(label: "scansnip.driverkit")
    private let closed = LockedFlag()
    private let drained = LockedFlag()
    private let droppedLock = NSLock()
    private var dropped = 0

    /// Bytes left by an earlier session (an app killed mid-scan) that the first command read and dropped before
    /// starting. Checked on an iX100 on an iPad, 2026-11-29: without this, the next session's first read overran
    /// and every write after it timed out; with it, a kill 3 s into a 600 dpi page left 260 KB to drop and the
    /// next session ran normally.
    public var bytesDroppedAtStart: Int {
        droppedLock.lock(); defer { droppedLock.unlock() }
        return dropped
    }

    private init(connection: ssusb_connection_t, model: ScanSnapModel?) {
        self.connectedModel = model
        self.connection = connection
    }

    deinit {
        if !closed.value { ssusb_close(connection) }
    }

    public func run(_ cdb: [UInt8], output: [UInt8], inputLength: Int, timeout: Duration) async throws -> SCSIResult {
        try await onQueue { [self] in
            guard !closed.value else { throw ScannerError.connectionClosed("USB channel closed") }
            if !drained.value {
                drained.value = true
                let count = BulkCommand.drain(on: self, transferSize: Int(SSUSB_MAX_TRANSFER))
                droppedLock.lock(); dropped = count; droppedLock.unlock()
            }
            return try BulkCommand.run(cdb, output: output, inputLength: inputLength, timeout: timeout.timeInterval,
                                       on: self, maximumTransfer: Int(SSUSB_MAX_TRANSFER))
        }
    }

    public func close() async {
        try? await onQueue { [self] in closeNow() }
    }

    /// Reads and drops whatever the scanner still holds, as the first command does (`bytesDroppedAtStart`).
    public func flush() async -> Int {
        (try? await onQueue { [self] in
            guard !closed.value else { return 0 }
            drained.value = true
            return BulkCommand.drain(on: self, transferSize: Int(SSUSB_MAX_TRANSFER))
        }) ?? 0
    }

    /// Resets the scanner's USB port, like unplugging it. The driver restarts, so this channel closes: open a new
    /// one after a few seconds. A last resort for a scanner that has stopped answering.
    public func resetDevice() async throws {
        try await onQueue { [self] in
            guard !closed.value else { throw ScannerError.connectionClosed("USB channel closed") }
            let code = ssusb_reset(connection)
            closeNow()
            guard code == 0 else { throw Self.error("reset the scanner", code) }
        }
    }

    // MARK: Blocking transfers (on `queue`)

    private func onQueue<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try body() }) }
        }
    }

    private func closeNow() {
        guard !closed.value else { return }
        closed.value = true
        ssusb_close(connection)
    }

    func write(_ bytes: [UInt8], timeout: TimeInterval) throws {
        let code = bytes.withUnsafeBytes { ssusb_write(connection, $0.baseAddress, $0.count, Self.milliseconds(timeout)) }
        guard code == 0 else { throw Self.error("USB write", code) }
    }

    func read(_ length: Int, timeout: TimeInterval) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: length)
        var received = 0
        let code = buffer.withUnsafeMutableBytes {
            ssusb_read(connection, $0.baseAddress, $0.count, Self.milliseconds(timeout), &received)
        }
        guard code == 0 else { throw Self.error("USB read", code) }
        buffer.removeSubrange(min(received, length)...)
        return buffer
    }

    private static func milliseconds(_ timeout: TimeInterval) -> UInt32 {
        UInt32(min(max(timeout * 1000, 1), Double(UInt32.max)))
    }

    // MARK: Errors

    /// The IOKit return codes the driver and IOKit hand back.
    enum IOReturn {
        static let notFound: UInt32 = 0xE000_02F0
        static let exclusiveAccess: UInt32 = 0xE000_02C5
        static let timeout: UInt32 = 0xE000_02D6
        static let aborted: UInt32 = 0xE000_02EB
        static let notAttached: UInt32 = 0xE000_02D9
        static let noDevice: UInt32 = 0xE000_02C0
        static let offline: UInt32 = 0xE000_02D7
        static let notReady: UInt32 = 0xE000_02D8
        static let notResponding: UInt32 = 0xE000_02ED
        /// `MACH_SEND_INVALID_DEST`: the driver instance behind this connection has gone (the scanner re-enumerated).
        static let invalidDestination: UInt32 = 0x1000_0003
        static let overrun: UInt32 = 0xE000_02E8
        static let usbTransactionTimeout: UInt32 = 0xE000_4051
        /// `MIG_SERVER_DIED`: the driver process went away mid-call (it crashed, or was replaced).
        static let serverDied: UInt32 = 0xFFFF_FECC
    }

    /// A `ScannerError` for an IOKit return code from `operation`.
    static func error(_ operation: String, _ code: Int32) -> ScannerError {
        let value = UInt32(bitPattern: code)
        let hex = String(format: "0x%08x", value)
        switch value {
        case IOReturn.timeout, IOReturn.usbTransactionTimeout:
            return .timedOut(operation)
        case IOReturn.exclusiveAccess:
            return .network("The scanner's USB driver is in use by another connection (\(hex)).")
        case IOReturn.notAttached, IOReturn.noDevice, IOReturn.offline, IOReturn.aborted:
            return .connectionClosed("\(operation): the scanner was unplugged, switched off or went to sleep (\(hex))")
        case IOReturn.notReady, IOReturn.notResponding, IOReturn.invalidDestination:
            // Seen on an iPad when the iX100 dropped off USB by itself and came back seconds later (2026-11-29).
            return .connectionClosed("\(operation): the scanner dropped off USB; it usually comes back within a few "
                                     + "seconds, so try again (\(hex))")
        case IOReturn.serverDied:
            return .connectionClosed("\(operation): the ScanSnip driver stopped (\(hex)); unplug the scanner and plug it in again")
        case IOReturn.overrun:
            return .network("\(operation): the scanner sent more than asked for, probably left over from an "
                            + "interrupted scan; switch it off and on (\(hex))")
        default:
            return .network("\(operation) failed (\(hex))")
        }
    }
}
#endif
