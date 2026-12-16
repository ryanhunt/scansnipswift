#if os(macOS)
internal import CScanSnipIOUSBLib
import Foundation
import IOKit
import ScanSnipProtocol
import ScanSnipScanner

/// A ScanSnap on USB through IOKit's IOUSBLib plug-in (`IOUSBInterfaceInterface300`): the way to USB in the App
/// Sandbox, where IOUSBHost is refused the interface even with `com.apple.security.device.usb`
/// (`kIOReturnNotPermitted`, macOS 27.2, 2026-12-12). It works unsandboxed too. macOS only; on iPadOS use
/// `DriverKitChannel`. Checked from a sandboxed app (macOS 27.2, 2026-12-12) on the iX1500 (AB00) and the iX500 (0U00):
/// info, the page count, the Wi-Fi MAC and a two-sided scan; on the iX100 (0V00): info and the MAC (its scan was refused
/// by its ScanSnap Cloud wait over IOUSBHost too). Unsandboxed, the same reads on all three.
///
/// A sandboxed app needs `com.apple.security.app-sandbox` and `com.apple.security.device.usb`, nothing else.
/// It finds the scanner as `IOUSBHostChannel` does (by vendor, product ID and location ID), frames commands
/// the same way (`BulkCommand`), and clears halts the same way, so `USBScanner` runs on it unchanged. Transfers
/// block, so they run on a serial queue of the channel's own, never on Swift's cooperative threads.
/// `USBChannel.open()` picks this channel or `IOUSBHostChannel` for the process it runs in.
public final class IOUSBLibChannel: SCSIChannel, @unchecked Sendable {
    public let connectedModel: ScanSnapModel?

    /// A ScanSnap on USB, found without opening it (the same for both macOS transports).
    public typealias Connected = USBChannel.Connected

    /// The ScanSnaps connected now.
    public static func connected() -> [Connected] {
        USBChannel.connected()
    }

    /// Opens the first connected ScanSnap with one of `productIDs` (any listed device if empty) and, if given, at
    /// `locationID`.
    public static func open(productIDs: [UInt16] = ScanSnapModel.allUSBProductIDs,
                            locationID: UInt32? = nil) throws -> IOUSBLibChannel {
        var found = USBRegistry.interfaces()
        defer { for candidate in found { IOObjectRelease(candidate.service) } }
        let candidate = try USBRegistry.take(from: &found, productIDs: productIDs, locationID: locationID)
        let service = candidate.service
        defer { IOObjectRelease(service) }
        var opened: OpaquePointer?
        var step = SSIOUSBLIB_STEP_NONE
        let code = ssiousblib_open(service, &opened, &step)
        guard code == 0, let opened else { throw openError(code, step: OpenStep(step)) }
        return IOUSBLibChannel(pipes: LibInterface(opened), model: candidate.model)
    }

    private let pipes: any InterfacePipes
    private let queue = DispatchQueue(label: "scansnip.iousblib")
    private let closed = LockedFlag()

    /// A channel on `pipes`: the IOUSBLib interface, or a fake in tests.
    init(pipes: any InterfacePipes, model: ScanSnapModel? = nil) {
        self.connectedModel = model
        self.pipes = pipes
    }

    deinit {
        if !closed.value { pipes.close() }
    }

    public func run(_ cdb: [UInt8], output: [UInt8], inputLength: Int, timeout: Duration) async throws -> SCSIResult {
        try await onQueue { [self] in
            guard !closed.value else { throw ScannerError.connectionClosed("USB channel closed") }
            return try BulkCommand.run(cdb, output: output, inputLength: inputLength, timeout: timeout.timeInterval,
                                       on: pipes)
        }
    }

    public func close() async {
        try? await onQueue { [self] in
            guard !closed.value else { return }
            closed.value = true
            pipes.close()
        }
    }

    /// Clears a halt on both pipes, then reads and drops whatever the scanner still holds (`BulkCommand.drain`), as
    /// `IOUSBHostChannel.flush()` does.
    public func flush() async -> Int {
        (try? await onQueue { [self] in
            guard !closed.value else { return 0 }
            pipes.clearStalls()
            return BulkCommand.drain(on: pipes, transferSize: IOUSBHostChannel.drainTransferSize)
        }) ?? 0
    }

    private func onQueue<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try body() }) }
        }
    }

    // MARK: Errors

    /// The IOKit return codes IOUSBLib hands back.
    enum IOReturn {
        static let notFound: UInt32 = 0xE000_02F0
        static let exclusiveAccess: UInt32 = 0xE000_02C5
        static let notPermitted: UInt32 = 0xE000_02E2
        static let timeout: UInt32 = 0xE000_02D6
        static let usbTransactionTimeout: UInt32 = 0xE000_4051
        static let aborted: UInt32 = 0xE000_02EB
        static let notAttached: UInt32 = 0xE000_02D9
        static let noDevice: UInt32 = 0xE000_02C0
        static let offline: UInt32 = 0xE000_02D7
        static let notResponding: UInt32 = 0xE000_02ED
        static let notOpen: UInt32 = 0xE000_02CD
    }

    /// A `ScannerError` for a failed transfer: a timeout is `timedOut`, a scanner gone is `connectionClosed`.
    static func transferError(_ operation: String, _ code: Int32) -> ScannerError {
        let value = UInt32(bitPattern: code)
        let hex = String(format: "0x%08x", value)
        switch value {
        case IOReturn.timeout, IOReturn.usbTransactionTimeout:
            return .timedOut(operation)
        case IOReturn.notAttached, IOReturn.noDevice, IOReturn.offline, IOReturn.aborted, IOReturn.notResponding,
             IOReturn.notOpen:
            return .connectionClosed("\(operation): the scanner was unplugged, switched off or went to sleep (\(hex))")
        default:
            return .network("\(operation) failed (\(hex))")
        }
    }

    /// The step of opening that failed.
    enum OpenStep {
        case plugIn, interfaceVersion, open, endpoints, other

        init(_ step: ssiousblib_step) {
            switch step {
            case SSIOUSBLIB_STEP_PLUGIN: self = .plugIn
            case SSIOUSBLIB_STEP_INTERFACE: self = .interfaceVersion
            case SSIOUSBLIB_STEP_OPEN: self = .open
            case SSIOUSBLIB_STEP_ENDPOINTS: self = .endpoints
            default: self = .other
            }
        }
    }

    /// A `ScannerError` for opening failing at `step`.
    static func openError(_ code: Int32, step: OpenStep) -> ScannerError {
        let value = UInt32(bitPattern: code)
        let hex = String(format: "0x%08x", value)
        switch (step, value) {
        case (.endpoints, _):
            return .network("the USB interface has no bulk endpoints")
        case (_, IOReturn.exclusiveAccess):
            return .network("cannot open the USB interface: another app holds it, such as ScanSnap Home (\(hex))")
        case (_, IOReturn.notPermitted):
            return .network("cannot open the USB interface: not permitted; a sandboxed app needs the "
                            + "com.apple.security.device.usb entitlement (\(hex))")
        case (.plugIn, _):
            return .network("cannot open the USB interface: IOUSBLib's plug-in failed (\(hex))")
        case (.interfaceVersion, _):
            return .network("cannot open the USB interface: IOUSBLib has no IOUSBInterfaceInterface300 (\(hex))")
        default:
            return .network("cannot open the USB interface (\(hex))")
        }
    }
}

/// Bulk pipes on an open interface, and what a channel needs beyond the transfers. Used on the channel's queue only.
protocol InterfacePipes: BulkPipes, AnyObject {
    /// Clears a halt on both pipes, host and device side.
    func clearStalls()
    /// Closes the interface. Called once.
    func close()
}

/// The IOUSBLib interface `ssiousblib_open` opened.
final class LibInterface: InterfacePipes {
    private let interface: OpaquePointer

    init(_ interface: OpaquePointer) {
        self.interface = interface
    }

    func write(_ bytes: [UInt8], timeout: TimeInterval) throws {
        let code = bytes.withUnsafeBytes {
            ssiousblib_write(interface, $0.baseAddress, $0.count, Self.milliseconds(timeout))
        }
        guard code == 0 else {
            // A timed-out or stalled transfer leaves the data toggle out of step until the halt is cleared.
            ssiousblib_clear_stall(interface, false)
            throw IOUSBLibChannel.transferError("USB write", code)
        }
    }

    func read(_ length: Int, timeout: TimeInterval) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: length)
        var received = 0
        let code = buffer.withUnsafeMutableBytes {
            ssiousblib_read(interface, $0.baseAddress, $0.count, Self.milliseconds(timeout), &received)
        }
        guard code == 0 else {
            ssiousblib_clear_stall(interface, true)
            throw IOUSBLibChannel.transferError("USB read of \(length) bytes", code)
        }
        buffer.removeSubrange(min(received, length)...)
        return buffer
    }

    func clearStalls() {
        ssiousblib_clear_stall(interface, false)
        ssiousblib_clear_stall(interface, true)
    }

    func close() {
        ssiousblib_close(interface)
    }

    private static func milliseconds(_ timeout: TimeInterval) -> UInt32 {
        UInt32(min(max(timeout * 1000, 1), Double(UInt32.max)))
    }
}
#endif
