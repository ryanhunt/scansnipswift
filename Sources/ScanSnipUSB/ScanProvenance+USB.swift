import Foundation
import ScanSnipMetadata
import ScanSnipProtocol
import ScanSnipScanner

extension ScanProvenance {
    /// The provenance of a page scanned over USB: size, resolution and colour from the page, scanner and firmware from
    /// `info` (`USBScanner.readInfo()`) or `model`. The scanners give no serial number over USB; set `serialNumber`
    /// yourself if the user wants it.
    public init(page: USBScanner.Page, info: USBScanner.Info? = nil, model: ScanSnapModel? = nil,
                scannedAt: Date = Date(), timeZone: TimeZone = .current, software: String? = nil) {
        self.init(model: model, inquiry: info?.inquiry, side: page.side, sheet: page.sheet, index: page.index,
                  scannedAt: scannedAt, timeZone: timeZone, software: software)
        pixelWidth = page.width
        pixelHeight = page.height
        resolution = page.resolution
        colorMode = switch page.format {
        case .rgb8, .jpeg: "color"
        case .gray8: "gray"
        case .blackAndWhite1: "black and white"
        }
    }
}

extension USBScanner.Page {
    /// The page's data, with `provenance` written in when given. Only a JPEG page is a file to write into (nothing
    /// is re-encoded); a page of raw pixels throws `ScanProvenanceError.notAnImageFile`: encode it with
    /// `ScanProvenance.addImage(_:to:properties:)`. With nil, `data` as it is.
    public func data(stampedWith provenance: ScanProvenance?) throws -> Data {
        guard let provenance else { return data }
        guard format == .jpeg else { throw ScanProvenanceError.notAnImageFile }
        return try provenance.write(to: data)
    }
}
