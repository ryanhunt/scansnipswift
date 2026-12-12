/// A ScanSnap model this package knows about, and how it can be reached.
///
/// The iX500, iX100 and iX1500 are run on hardware by the maintainers (`hardwareCheck` is `.checked`). The other
/// models are listed from public information only (`.untested`): USB IDs from SANE's model list and
/// holgerkrupp/Scan, families from Ricoh's manuals and ScanSnap Manager 7.2.70's files (docs/ROADMAP.md, "Other
/// models"). An untested model is driven with the sequence of the checked model it most resembles, and the clients
/// warn when they do (`untestedWarning`); it may jam, misfeed or be refused. USB product IDs come from
/// holgerkrupp/Scan (`FujitsuScanSnapModelProfile.swift`, `FujitsuScanSnapDriverTests.swift`) and SANE; check them
/// against `system_profiler SPUSBHostDataType` on real hardware before relying on them. Roller replacement intervals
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
        /// The model has Wi-Fi but nobody has documented its protocol yet. No client drives it over Wi-Fi.
        case undocumented
    }

    /// Which USB command sequence `USBScanner` sends the model.
    public enum USBSequence: Sendable, Hashable {
        /// The iX500's, as ScanSnap Home sends it: two windows, the scanner's colour JPEG for both sides
        /// (`FujitsuUSB.DuplexJPEGWindow`). Checked on the iX500 and the iX1500.
        case duplexJPEG
        /// The iX100's: one side, colour, grey or black and white, one sheet loaded at a time.
        case iX100
        /// The S1500's (`FujitsuUSB.S1500`): Fujitsu's SCSI set as SANE sends it, uncompressed colour or grey, the
        /// front and back read in turns. Also the S510 and S500. None checked on hardware by this package.
        case s1500
    }

    /// Whether the model has been run on hardware.
    public enum HardwareCheck: Sendable, Hashable {
        /// Run on hardware by the maintainers; what was checked, and when, is in docs/ROADMAP.md.
        case checked
        /// Not yet checked on hardware: listed from public information, which `basis` names.
        case untested(basis: String)
    }

    /// Fujitsu/PFU's USB vendor ID, used by most models listed here. Ricoh's later models use `ricohUSBVendorID`.
    public static let usbVendorID: UInt16 = 0x04C5
    /// Ricoh's USB vendor ID, which SANE's model list gives the iX2400.
    public static let ricohUSBVendorID: UInt16 = 0x05CA

    /// Marketing name, for example "iX500".
    public let name: String
    /// The USB vendor ID of `usbProductIDs`: `usbVendorID` for every model but Ricoh's.
    public let vendorID: UInt16
    /// USB product IDs, under `vendorID`. Empty where none is known.
    public let usbProductIDs: [UInt16]
    /// Whether the scanner can read both sides of a sheet in one pass.
    public let duplex: Bool
    /// Whether it has a multi-sheet feeder (the iX100 takes one sheet at a time).
    public let sheetFeeder: Bool
    /// Whether it has a touch panel, whose Scan button is offered only to a host holding a panel user: over USB that
    /// is not worked out, so `USBScanner.standby` refuses such a model.
    public let touchPanel: Bool
    /// Its Wi-Fi protocol, or nil if it has no Wi-Fi.
    public let wiFi: WiFiProtocol?
    /// Resolutions the scanner accepts, in dots per inch.
    public let resolutions: [Int]
    /// Sheets after which ScanSnap Manager suggests replacing the roller set (pick and brake roller), or nil
    /// if the model has no part to replace or the interval is not known. Compare with the roller count in
    /// `VENS.PageCounters`.
    public let rollerSetReplacementSheets: Int?
    /// The USB sequence `USBScanner` sends it, or nil if this package does not drive it over USB.
    public let usbSequence: USBSequence?
    /// Whether the scanner picks the next sheet while reading one, so over USB its feeder sensor can read empty with
    /// a sheet still to scan (hardware status byte 2 bit 7 then marks the picked sheet). Seen on the iX1500
    /// (2026-12-06); assumed for its untested siblings. The iX500 sets the same bit for a picked sheet, which
    /// `USBScanner` takes as paper too, but its job ends and stops as Home's do (no extra feed, no discharge loop).
    public let picksNextSheetEarly: Bool
    /// Whether the scanner crops each side to the paper over USB when asked (`FujitsuUSB.DuplexJPEGWindow.cropsToPaper`,
    /// `USBScanner.Configuration.cropsToPaper`). Only models where it was seen on hardware: the iX1500 (2026-12-09) and
    /// the iX500 (2026-12-13). Elsewhere `USBScanner` sends ScanSnap Home's setup, which brings the whole window's width.
    public let cropsToPaperOverUSB: Bool
    /// Whether `USBScanner.readInfo()` reads its page counters over USB (`FujitsuUSB.PageCount`, `READ COUNT`): only
    /// models where ScanSnap Home was seen sending it and it was read on hardware, the iX500 and the iX1500.
    public let readsPageCountOverUSB: Bool
    /// Whether the maintainers have run it on hardware.
    public let hardwareCheck: HardwareCheck

    /// Whether this package can drive the model over USB (`USBScanner`, `IOUSBHostChannel`).
    public var supportsUSB: Bool { usbSequence != nil }

    /// Whether the maintainers have run it on hardware.
    public var isCheckedOnHardware: Bool { hardwareCheck == .checked }

    /// A warning for a model not yet checked on hardware, for an app to show its user before scanning; nil for a
    /// checked model. The clients report it too (`USBScanner.Progress.untestedModel`, and the log).
    public var untestedWarning: String? {
        guard case .untested(let basis) = hardwareCheck else { return nil }
        return "\(self) has not been checked on hardware by scansnipswift's maintainers; its support is based on "
            + "public information only (\(basis)). Scans may fail, jam or misfeed: test with blank sheets first."
    }

    public var description: String { "ScanSnap \(name)" }

    init(name: String, vendorID: UInt16 = usbVendorID, usbProductIDs: [UInt16], duplex: Bool, sheetFeeder: Bool,
         touchPanel: Bool = false, wiFi: WiFiProtocol?, resolutions: [Int] = [150, 200, 300, 600],
         rollerSetReplacementSheets: Int? = nil, usbSequence: USBSequence?, picksNextSheetEarly: Bool = false,
         cropsToPaperOverUSB: Bool = false, readsPageCountOverUSB: Bool = false, hardwareCheck: HardwareCheck) {
        self.name = name
        self.vendorID = vendorID
        self.usbProductIDs = usbProductIDs
        self.duplex = duplex
        self.sheetFeeder = sheetFeeder
        self.touchPanel = touchPanel
        self.wiFi = wiFi
        self.resolutions = resolutions
        self.rollerSetReplacementSheets = rollerSetReplacementSheets
        self.usbSequence = usbSequence
        self.picksNextSheetEarly = picksNextSheetEarly
        self.cropsToPaperOverUSB = cropsToPaperOverUSB
        self.readsPageCountOverUSB = readsPageCountOverUSB
        self.hardwareCheck = hardwareCheck
    }

    // MARK: Checked on hardware

    /// ScanSnap iX500 (2012): duplex sheet feeder, USB and Wi-Fi. Its USB ID `0x132B` was confirmed on hardware
    /// (firmware 0U00, 2026-11-30), and its limits page gives 50 to 600 dpi.
    public static let iX500 = ScanSnapModel(
        name: "iX500",
        usbProductIDs: [0x132B],
        duplex: true,
        sheetFeeder: true,
        wiFi: .vens,
        rollerSetReplacementSheets: 200_000,
        usbSequence: .duplexJPEG,
        cropsToPaperOverUSB: true,
        readsPageCountOverUSB: true,
        hardwareCheck: .checked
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
        usbSequence: .iX100,
        hardwareCheck: .checked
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
        touchPanel: true,
        wiFi: .ssnr,
        usbSequence: .duplexJPEG,
        picksNextSheetEarly: true,
        cropsToPaperOverUSB: true,
        readsPageCountOverUSB: true,
        hardwareCheck: .checked
    )

    // MARK: Not yet checked on hardware

    /// ScanSnap iX500 EE: the iX500 under another USB ID (`0x13F3`, from SANE's list, where it is marked untested).
    /// Not yet checked on hardware: driven as an iX500 over USB. Over Wi-Fi, a scanner that announces itself as
    /// "ScanSnap iX500" is matched as the iX500.
    public static let iX500EE = ScanSnapModel(
        name: "iX500 EE",
        usbProductIDs: [0x13F3],
        duplex: true,
        sheetFeeder: true,
        wiFi: nil,
        usbSequence: .duplexJPEG,
        hardwareCheck: .untested(basis: "SANE lists USB ID 04C5:13F3 as an iX500 variant")
    )

    /// ScanSnap iX1600 (2021): the iX1500 with a faster feed (40 ppm, 40 sheets) and users switched on its panel
    /// (PFU's FAQ). Not yet checked on hardware: driven as an iX1500 over USB (the iX500's sequence) and over Wi-Fi
    /// (`IX1500Scanner`, `ssNR`), since Ricoh's manuals set up its Wi-Fi with the iX1500's and ScanSnap Manager treats
    /// them alike.
    public static let iX1600 = ScanSnapModel(
        name: "iX1600",
        usbProductIDs: [0x1632],
        duplex: true,
        sheetFeeder: true,
        touchPanel: true,
        wiFi: .ssnr,
        usbSequence: .duplexJPEG,
        picksNextSheetEarly: true,
        hardwareCheck: .untested(basis: "USB ID from SANE; Ricoh documents it with the iX1500")
    )

    /// ScanSnap iX1400 (2021): the iX1600 without Wi-Fi or a touch panel, USB only. Not yet checked on hardware:
    /// driven with the iX500's USB sequence, as the iX1500.
    public static let iX1400 = ScanSnapModel(
        name: "iX1400",
        usbProductIDs: [0x1630],
        duplex: true,
        sheetFeeder: true,
        wiFi: nil,
        usbSequence: .duplexJPEG,
        picksNextSheetEarly: true,
        hardwareCheck: .untested(basis: "USB ID from SANE; Ricoh documents it as the iX1600 without Wi-Fi")
    )

    /// ScanSnap iX1300 (2021): duplex, with a small U-turn feeder and a Return slot for thick items, USB and Wi-Fi.
    /// Not yet checked on hardware: driven with the iX500's USB sequence (the feeder path only). Its Wi-Fi dialect
    /// is not documented (Ricoh's manuals set it up with the iX100's), so no client drives it over Wi-Fi.
    public static let iX1300 = ScanSnapModel(
        name: "iX1300",
        usbProductIDs: [0x162C],
        duplex: true,
        sheetFeeder: true,
        wiFi: .undocumented,
        usbSequence: .duplexJPEG,
        hardwareCheck: .untested(basis: "USB ID from SANE; a Fujitsu SCSI scanner of the iX1500's generation")
    )

    /// ScanSnap iX2400 (Ricoh, 2024): USB-C only, under Ricoh's vendor ID (`05CA:03E3`, from SANE's list). Its USB
    /// commands are not known, so this package recognises it but does not drive it.
    public static let iX2400 = ScanSnapModel(
        name: "iX2400",
        vendorID: ricohUSBVendorID,
        usbProductIDs: [0x03E3],
        duplex: true,
        sheetFeeder: true,
        wiFi: nil,
        usbSequence: nil,
        hardwareCheck: .untested(basis: "USB ID from SANE; Ricoh's specifications")
    )

    /// ScanSnap iX2500 (Ricoh, 2024): touch panel, USB-C, Wi-Fi 6 and Bluetooth for setup. Its USB ID and both
    /// protocols are not known, so this package recognises it (by name) but does not drive it.
    public static let iX2500 = ScanSnapModel(
        name: "iX2500",
        vendorID: ricohUSBVendorID,
        usbProductIDs: [],
        duplex: true,
        sheetFeeder: true,
        touchPanel: true,
        wiFi: .undocumented,
        usbSequence: nil,
        hardwareCheck: .untested(basis: "Ricoh's specifications")
    )

    /// ScanSnap S1500 and S1500M (2009, one USB ID for both): duplex sheet feeder, USB only. Not yet checked on
    /// hardware by this package: driven with the S1500's sequence from holgerkrupp/Scan, whose author ran it on an
    /// S1500. The resolutions are the ones Scan offers it.
    public static let s1500 = ScanSnapModel(
        name: "S1500",
        usbProductIDs: [0x11A2],
        duplex: true,
        sheetFeeder: true,
        wiFi: nil,
        resolutions: [150, 200, 300, 400, 600],
        usbSequence: .s1500,
        hardwareCheck: .untested(basis: "holgerkrupp/Scan's S1500 driver, run on an S1500 by its author; USB ID from SANE")
    )

    /// ScanSnap S510 (`0x1155`) and S510M (`0x116F`): duplex sheet feeder, USB only. Not yet checked on hardware by
    /// this package: driven with the S1500's sequence, its colour layout found by trial and the buffering page allowed
    /// to fail, as Scan's S510 profile does (run on an S510M by Scan's author).
    public static let s510 = ScanSnapModel(
        name: "S510",
        usbProductIDs: [0x1155, 0x116F],
        duplex: true,
        sheetFeeder: true,
        wiFi: nil,
        usbSequence: .s1500,
        hardwareCheck: .untested(basis: "holgerkrupp/Scan's S510 profile, run on an S510M by its author; USB IDs from SANE")
    )

    /// ScanSnap S500 (`0x10FE`) and S500M (`0x1135`): duplex sheet feeder, USB only. Not yet checked on hardware by
    /// anyone known here: driven with the S1500's sequence, which SANE and Scan both give it.
    public static let s500 = ScanSnapModel(
        name: "S500",
        usbProductIDs: [0x10FE, 0x1135],
        duplex: true,
        sheetFeeder: true,
        wiFi: nil,
        usbSequence: .s1500,
        hardwareCheck: .untested(basis: "SANE and holgerkrupp/Scan drive it as the S1500; USB IDs from SANE")
    )

    /// The models checked on hardware.
    public static let checked: [ScanSnapModel] = [.iX500, .iX100, .iX1500]

    /// Every model this package knows: the checked ones first, then those not yet checked on hardware.
    public static let all: [ScanSnapModel] = checked
        + [.iX500EE, .iX1600, .iX1400, .iX1300, .s1500, .s510, .s500, .iX2400, .iX2500]

    /// The models this package drives over USB (`supportsUSB`), untested ones included.
    public static let usb: [ScanSnapModel] = all.filter(\.supportsUSB)

    /// The model behind a USB vendor and product ID, if it is one this package knows.
    public static func matching(usbVendorID vendor: UInt16, productID: UInt16) -> ScanSnapModel? {
        all.first { $0.vendorID == vendor && $0.usbProductIDs.contains(productID) }
    }

    /// The model with this name, ignoring case, extra spaces and an optional "ScanSnap " in front: "ix500",
    /// "iX100", "ScanSnap iX500", "ix500 ee".
    public static func matching(name: String) -> ScanSnapModel? {
        var words = name.lowercased().split(separator: " ")
        if words.first == "scansnap" { words.removeFirst() }
        guard !words.isEmpty else { return nil }
        let wanted = words.joined(separator: " ")
        return all.first { $0.name.lowercased() == wanted }
    }

    /// The model behind an INQUIRY product name: an exact name first (`matching(name:)`), then, as SANE matches these
    /// models, a name holding "S1500", "S510" or "S500" (the M models' names are not known here), and one holding
    /// "iX500" for the iX500 EE, whose name is not known either.
    public static func matching(inquiryProduct product: String) -> ScanSnapModel? {
        if let exact = matching(name: product) { return exact }
        for (part, model) in [("S1500", s1500), ("S510", s510), ("S500", s500), ("iX500", iX500EE)]
            where product.contains(part) {
            return model
        }
        return nil
    }

    /// The model behind a Wi-Fi discovery reply's model field, for example `"ScanSnap iX500  "`.
    public static func matching(announcedModel: String) -> ScanSnapModel? {
        let words = announcedModel.split(separator: " ")
        guard words.count >= 2, words[0] == "ScanSnap" else { return nil }
        return all.first { $0.name == words[1] }
    }
}
