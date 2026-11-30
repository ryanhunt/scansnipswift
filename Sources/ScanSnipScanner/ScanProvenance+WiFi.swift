import Foundation
import ScanSnipMetadata
import ScanSnipProtocol

extension ScanProvenance {
    /// The maker written for the ScanSnaps this package knows: their INQUIRY answers `FUJITSU`, and Fujitsu is the
    /// name on the scanner. PFU made them, and Ricoh has owned PFU since 2022, but neither name is on the device.
    public static let scanSnapMake = "Fujitsu"

    /// The fields every page shares: scanner, firmware, time, side, sheet and page.
    package init(model: ScanSnapModel?, inquiry: VENS.Inquiry?, fallbackModel: String? = nil, side: FujitsuUSB.Side,
                 sheet: Int, index: Int, scannedAt: Date, timeZone: TimeZone, software: String?) {
        func trimmed(_ text: String?) -> String? {
            text.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        let product = trimmed(inquiry?.product)
        let known = model ?? product.flatMap(ScanSnapModel.matching(name:))
        let vendor = trimmed(inquiry?.vendor)
        let make = vendor.map { ["FUJITSU", "PFU"].contains($0.uppercased()) ? Self.scanSnapMake : $0 } ?? Self.scanSnapMake
        self.init(make: make, model: known?.description ?? product ?? trimmed(fallbackModel),
                  firmwareVersion: trimmed(inquiry?.revision), scannedAt: scannedAt, timeZone: timeZone,
                  side: side == .back ? "back" : "front", software: software, sheetNumber: sheet + 1,
                  pageNumber: index + 1)
    }

    /// The provenance of a page scanned over Wi-Fi. The pixel size, and the colour, come from the page's own file;
    /// so does the resolution unless given (the iX100 picks it on automatic settings). `info` (from
    /// `WiFiScanner.readInfo()`) adds the firmware. The serial number comes from the scanner's Wi-Fi name, so a
    /// renamed scanner has none; it is left out unless `includingSerialNumber` is true.
    public init(page: WiFiScanner.Page, scanner: DiscoveredScanner, info: WiFiScanner.Info? = nil,
                resolution: Int? = nil, scannedAt: Date = Date(), timeZone: TimeZone = .current,
                software: String? = nil, includingSerialNumber: Bool = false) {
        self.init(model: scanner.model, inquiry: info?.inquiry, fallbackModel: scanner.announcement.model,
                  side: page.side, sheet: page.sheet, index: page.index, scannedAt: scannedAt, timeZone: timeZone,
                  software: software)
        let facts = Self.facts(of: page.data)
        pixelWidth = facts?.width
        pixelHeight = facts?.height
        self.resolution = resolution ?? facts?.resolution
        colorMode = facts?.colorMode  // a Group 4 TIFF reads as black and white
        if includingSerialNumber { serialNumber = scanner.announcement.serialNumber }
    }
}

extension WiFiScanner.Page {
    /// The page's file, with `provenance` written in when given (nothing is re-encoded); with nil, `data` as it is.
    public func data(stampedWith provenance: ScanProvenance?) throws -> Data {
        guard let provenance else { return data }
        return try provenance.write(to: data)
    }
}
