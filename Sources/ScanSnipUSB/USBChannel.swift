#if os(macOS)
import Foundation
import IOKit
import Security
import ScanSnipProtocol
import ScanSnipScanner

/// Which macOS framework opens a ScanSnap on USB. `USBScanner` works the same on each: they differ only in how the
/// bytes reach the scanner.
public enum USBTransport: String, Sendable, Hashable, CaseIterable {
    /// IOUSBLib in a sandboxed process; otherwise IOUSBHost, and IOUSBLib if IOUSBHost is refused the interface as
    /// the App Sandbox refuses it. The default.
    case automatic
    /// Apple's IOUSBHost framework (`IOUSBHostChannel`). Refused in the App Sandbox, even with
    /// `com.apple.security.device.usb` (macOS 27.2, 2026-12-12).
    case ioUSBHost
    /// IOKit's IOUSBLib plug-in (`IOUSBLibChannel`): works sandboxed (with `com.apple.security.device.usb`) and
    /// unsandboxed.
    case ioUSBLib
}

/// Opens a ScanSnap on USB on macOS, by either framework: `open()` picks the one that works in this process
/// (`USBTransport.automatic`), `open(transport:)` takes the one named. On iPadOS use `DriverKitChannel`.
///
/// ```swift
/// let channel = try USBChannel.open()                       // sandboxed or not
/// let scanner = USBScanner(channel: channel)
/// ```
public enum USBChannel {
    /// A ScanSnap on USB, found without opening it.
    public struct Connected: Sendable, Hashable {
        /// Its USB product ID (vendor `FujitsuUSB.vendorID`).
        public let productID: UInt16
        /// macOS's location ID: which port it is plugged into, so two scanners of one model can be told apart. It
        /// stays the same while the scanner stays in that port. The scanners give no USB serial number
        /// (`iSerialNumber` 0 on the iX500 and iX100, 2026-11-30), so this is the only way to pick one without
        /// sending it a command.
        public let locationID: UInt32
        /// The model, if this package knows it.
        public var model: ScanSnapModel? {
            ScanSnapModel.matching(usbVendorID: ScanSnapModel.usbVendorID, productID: productID)
        }

        public init(productID: UInt16, locationID: UInt32) {
            self.productID = productID
            self.locationID = locationID
        }
    }

    /// The ScanSnaps connected now. Reading the I/O Registry needs no entitlement, sandboxed or not.
    public static func connected() -> [Connected] {
        let found = USBRegistry.interfaces()
        defer { for candidate in found { IOObjectRelease(candidate.service) } }
        return found.map { Connected(productID: $0.productID, locationID: $0.locationID) }
    }

    /// Whether this process runs in the App Sandbox: it carries `com.apple.security.app-sandbox`, or the sandbox
    /// set its container's environment variable (a helper that inherited its parent's sandbox).
    public static var isSandboxed: Bool {
        if ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil { return true }
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil)
        return (value as? Bool) == true
    }

    /// The transport `automatic` tries first in this process.
    public static var automaticTransport: USBTransport {
        firstChoice(sandboxed: isSandboxed)
    }

    /// Opens the first connected ScanSnap with one of `productIDs` (any Fujitsu device if empty) and, if given, at
    /// `locationID`, through `transport`.
    public static func open(transport: USBTransport = .automatic,
                            productIDs: [UInt16] = ScanSnapModel.usb.flatMap(\.usbProductIDs),
                            locationID: UInt32? = nil) throws -> any SCSIChannel {
        try open(transport: transport, sandboxed: isSandboxed) { chosen in
            switch chosen {
            case .ioUSBLib:
                try IOUSBLibChannel.open(productIDs: productIDs, locationID: locationID)
            case .ioUSBHost, .automatic:
                try IOUSBHostChannel.open(productIDs: productIDs, locationID: locationID, reportingNotPermitted: true)
            }
        }
    }

    // MARK: The choice (no I/O, for tests)

    /// What `automatic` tries first.
    static func firstChoice(sandboxed: Bool) -> USBTransport {
        sandboxed ? .ioUSBLib : .ioUSBHost
    }

    /// Opens through `transport` with `opening`, which gets `.ioUSBHost` or `.ioUSBLib` and throws `NotPermitted`
    /// when IOUSBHost is refused the interface (`isRefusal`). Only `automatic` falls back, and only from IOUSBHost to IOUSBLib on
    /// `NotPermitted`; any other error, or a transport named, is thrown as it is.
    static func open<Channel>(transport: USBTransport, sandboxed: Bool,
                              opening: (USBTransport) throws -> Channel) throws -> Channel {
        switch transport {
        case .ioUSBLib:
            return try opening(.ioUSBLib)
        case .ioUSBHost:
            do { return try opening(.ioUSBHost) } catch let refused as NotPermitted { throw refused.error }
        case .automatic:
            let first = firstChoice(sandboxed: sandboxed)
            guard first == .ioUSBHost else { return try opening(first) }
            do {
                return try opening(.ioUSBHost)
            } catch is NotPermitted {
                return try opening(.ioUSBLib)
            }
        }
    }

    /// IOUSBHost was refused the interface as the App Sandbox refuses it (`isRefusal`); `error` is what
    /// `IOUSBHostChannel.open` throws for it.
    struct NotPermitted: Error {
        let error: ScannerError
    }

    /// IOKit's `kIOReturnNotPermitted`, what `IOServiceOpen` answers inside IOUSBHost in the App Sandbox.
    static let notPermitted: UInt32 = 0xE000_02E2
    /// IOKit's `kIOReturnInternalError`: the code of the error `IOUSBHostInterface(__ioService:)` throws for that
    /// refusal (`IOUSBHostErrorDomain`, no underlying error; iX1500, macOS 27.2, 2026-12-12). The
    /// `kIOReturnNotPermitted` shows only in IOUSBHost's log.
    static let internalError: UInt32 = 0xE000_02C9

    /// Whether `error` (from opening an IOUSBHost interface), or an error under it, is the App Sandbox's refusal:
    /// `kIOReturnNotPermitted`, or `kIOReturnInternalError` as IOUSBHost reports it. Opening is the only step this is
    /// asked of; an error that carries `kIOReturnExclusiveAccess` or no device is not taken for it. IOUSBHost may
    /// also report a scanner that ScanSnap Home holds as `kIOReturnInternalError` (not yet checked): `automatic` then
    /// tries IOUSBLib as well, which fails with its own message naming ScanSnap Home.
    static func isRefusal(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if [notPermitted, internalError].contains(UInt32(truncatingIfNeeded: nsError.code)) { return true }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? any Error { return isRefusal(underlying) }
        return false
    }
}

/// The I/O Registry walk both macOS transports share.
enum USBRegistry {
    struct Candidate {
        let service: io_service_t
        let productID: UInt16
        let locationID: UInt32
    }

    /// Every IOUSBHostInterface from Fujitsu/PFU; the caller releases each service. Walking the registry found the
    /// iX100 where IOUSBHost's own matching dictionary matched nothing (macOS 27.2.1).
    static func interfaces() -> [Candidate] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostInterface"), &iterator)
                == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [Candidate] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            func number(_ key: String) -> Int? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? Int
            }
            if number("idVendor") == Int(FujitsuUSB.vendorID), let product = number("idProduct") {
                found.append(Candidate(service: service, productID: UInt16(truncatingIfNeeded: product),
                                       locationID: UInt32(truncatingIfNeeded: number("locationID") ?? 0)))
            } else {
                IOObjectRelease(service)
            }
        }
        return found
    }

    /// Takes the first of `found` with one of `productIDs` (any if empty) and, if given, at `locationID`, out of
    /// the list (the caller releases it; the rest stay for the caller's release).
    static func take(from found: inout [Candidate], productIDs: [UInt16], locationID: UInt32?) throws -> io_service_t {
        guard let index = found.firstIndex(where: {
            (productIDs.isEmpty || productIDs.contains($0.productID)) && (locationID == nil || $0.locationID == locationID)
        }) else {
            throw ScannerError.network("no ScanSnap on USB" + (locationID.map { String(format: " at location %08X", $0) } ?? ""))
        }
        return found.remove(at: index).service
    }
}
#endif
