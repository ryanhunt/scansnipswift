/// A ScanSnap model this package knows about, and how it can be reached.
///
/// Only models the maintainers can test are listed. USB product IDs come from holgerkrupp/Scan
/// (`FujitsuScanSnapModelProfile.swift`, `FujitsuScanSnapDriverTests.swift`); check them against
/// `system_profiler SPUSBHostDataType` on real hardware before relying on them. Roller replacement intervals
/// are from ScanSnap Manager 7.2.70's help (docs/PROTOCOL-iX100-WiFi.md, "What ScanSnap Manager's files say").
public struct ScanSnapModel: Sendable, Hashable, CustomStringConvertible {
    /// How a model talks over Wi-Fi.
    public enum WiFiProtocol: Sendable, Hashable {
        /// The iX500's protocol: TCP/UDP with the magic `VENS`. See `VENS`. The iX100 speaks it too, with
        /// its own scan settings and sequence (docs/PROTOCOL-iX100-WiFi.md).
        case vens
        /// The iX1500's dialect: the same framing and ports with the magic `ssNR`, registration and pairing on its
        /// touch panel, and JSON calls for the panel's users and profiles. See `SSNR` and `IX1500Scanner`.
        case ssnr
        /// The model has Wi-Fi but nobody has documented its protocol yet.
        case undocumented
    }

    /// Fujitsu/PFU's USB vendor ID, used by the models listed here. Not every ScanSnap uses it: SANE's model list
    /// gives the later iX2400 Ricoh's ID, 05CA.
    public static let usbVendorID: UInt16 = 0x04C5

    /// Marketing name, for example "iX500".
    public let name: String
    /// USB product IDs (the vendor is always `usbVendorID`).
    public let usbProductIDs: [UInt16]
    /// Whether the scanner can read both sides of a sheet in one pass.
    public let duplex: Bool
    /// Whether it has a multi-sheet feeder (the iX100 takes one sheet at a time).
    public let sheetFeeder: Bool
    /// Its Wi-Fi protocol, or nil if it has no Wi-Fi.
    public let wiFi: WiFiProtocol?
    /// Resolutions the scanner accepts, in dots per inch.
    public let resolutions: [Int]
    /// Sheets after which ScanSnap Manager suggests replacing the roller set (pick and brake roller), or nil
    /// if the model has no part to replace. Compare with the roller count in `VENS.PageCounters`.
    public let rollerSetReplacementSheets: Int?
    /// Whether this package can drive the model over USB (`USBScanner`, `IOUSBHostChannel`). The iX500 and iX100
    /// can; the iX1500 is listed for discovery and Wi-Fi only, and `USBScanner` refuses it rather than send it
    /// another model's sequence.
    public let supportsUSB: Bool

    public var description: String { "ScanSnap \(name)" }

    /// ScanSnap iX500 (2012): duplex sheet feeder, USB and Wi-Fi. Its USB ID `0x132B` was confirmed on hardware
    /// (firmware 0U00, 2026-11-30), and its limits page gives 50 to 600 dpi. `0x13F3` is the iX500 EE, which is not
    /// yet checked on hardware (SANE lists it as untested).
    public static let iX500 = ScanSnapModel(
        name: "iX500",
        usbProductIDs: [0x132B, 0x13F3],
        duplex: true,
        sheetFeeder: true,
        wiFi: .vens,
        resolutions: [150, 200, 300, 600],
        rollerSetReplacementSheets: 200_000,
        supportsUSB: true
    )

    /// ScanSnap iX100 (2014): battery-powered, one sheet at a time, one side, USB and Wi-Fi.
    /// Over Wi-Fi it answers `VENS` discovery and accepts mobile registrations (checked on firmware 0V00,
    /// 2026-11-27). Its USB ID was confirmed on hardware (2026-11-29); its resolutions are not yet.
    public static let iX100 = ScanSnapModel(
        name: "iX100",
        usbProductIDs: [0x13F4],
        duplex: false,
        sheetFeeder: false,
        wiFi: .vens,
        resolutions: [150, 200, 300, 600],
        rollerSetReplacementSheets: nil,
        supportsUSB: true
    )

    /// ScanSnap iX1500 (2018): duplex sheet feeder with a touch panel, USB and Wi-Fi. Over Wi-Fi it speaks the
    /// `ssNR` dialect (`IX1500Scanner`; firmware AB00, checked 2026-12-05 and 2026-12-06): discovery, INQUIRY, the
    /// page counters, the panel's users and profiles, and a scan from our own tile. Over USB (`0x159F`, checked
    /// 2026-12-06) `USBScanner` scans it with the iX500's sequence and reads its setup; its Scan button and setup
    /// writes over USB are refused (the panel needs a panel user, not yet worked out over USB). Its resolutions are
    /// the iX500's, not yet checked on hardware beyond 300 dpi; its roller replacement interval is not in ScanSnap
    /// Manager's help, so nil here.
    public static let iX1500 = ScanSnapModel(
        name: "iX1500",
        usbProductIDs: [0x159F],
        duplex: true,
        sheetFeeder: true,
        wiFi: .ssnr,
        resolutions: [150, 200, 300, 600],
        rollerSetReplacementSheets: nil,
        supportsUSB: true
    )

    public static let all: [ScanSnapModel] = [.iX500, .iX100, .iX1500]

    /// The models this package drives over USB (`supportsUSB`).
    public static let usb: [ScanSnapModel] = all.filter(\.supportsUSB)

    /// The model behind a USB vendor and product ID, if it is one this package knows.
    public static func matching(usbVendorID vendor: UInt16, productID: UInt16) -> ScanSnapModel? {
        guard vendor == usbVendorID else { return nil }
        return all.first { $0.usbProductIDs.contains(productID) }
    }

    /// The model with this name, ignoring case and an optional "ScanSnap " in front: "ix500", "iX100",
    /// "ScanSnap iX500".
    public static func matching(name: String) -> ScanSnapModel? {
        var words = name.lowercased().split(separator: " ")
        if words.first == "scansnap" { words.removeFirst() }
        guard words.count == 1 else { return nil }
        return all.first { $0.name.lowercased() == words[0] }
    }

    /// The model behind a Wi-Fi discovery reply's model field, for example `"ScanSnap iX500  "`.
    public static func matching(announcedModel: String) -> ScanSnapModel? {
        let words = announcedModel.split(separator: " ")
        guard words.count >= 2, words[0] == "ScanSnap" else { return nil }
        return all.first { $0.name == words[1] }
    }
}
