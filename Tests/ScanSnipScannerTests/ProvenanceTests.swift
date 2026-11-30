import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ScanSnipMetadata
import ScanSnipProtocol
@testable import ScanSnipScanner

/// A small colour JPEG or a 1-bit TIFF, built in code, with the resolution in the file when given.
func syntheticPageFile(_ type: UTType, width: Int = 24, height: Int = 16, dpi: Int? = nil) -> Data {
    let bilevel = type == .tiff
    let bytesPerLine = bilevel ? (width + 7) / 8 : width * 3
    let pixels = Data((0..<(bytesPerLine * height)).map { UInt8($0 % 251) })
    let image = CGImage(width: width, height: height, bitsPerComponent: bilevel ? 1 : 8, bitsPerPixel: bilevel ? 1 : 24,
                        bytesPerRow: bytesPerLine,
                        space: bilevel ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGBitmapInfo(rawValue: 0), provider: CGDataProvider(data: pixels as CFData)!,
                        decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    var properties: [CFString: Any] = [:]
    if let dpi { properties[kCGImagePropertyDPIWidth] = dpi; properties[kCGImagePropertyDPIHeight] = dpi }
    if bilevel { properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 4] }
    let out = NSMutableData()
    let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return out as Data
}

/// INQUIRY's answer: vendor at 8, product at 16, revision at 32.
func syntheticInquiry(vendor: String = "FUJITSU", product: String, revision: String) -> VENS.Inquiry {
    var data = [UInt8](repeating: 0x20, count: 36)
    data.replaceSubrange(8..<(8 + vendor.utf8.count), with: Array(vendor.utf8))
    data.replaceSubrange(16..<(16 + product.utf8.count), with: Array(product.utf8))
    data.replaceSubrange(32..<36, with: Array(revision.utf8))
    return VENS.Inquiry(data: data)!
}

@Suite struct WiFiProvenanceTests {
    /// An iX100 announcing itself as `iX100-A0XX012345` (a made-up serial).
    static let scanner: DiscoveredScanner = {
        var reply = [UInt8](repeating: 0, count: 132)
        reply.replaceSubrange(0..<4, with: VENS.magic)
        reply.replaceSubrange(8..<12, with: [0, 6, 0, 0x30])
        reply.replaceSubrange(16..<20, with: [192, 0, 2, 20])
        let name = Array("iX100-A0XX012345".utf8), model = Array("ScanSnap iX100".utf8)
        reply.replaceSubrange(40..<(40 + name.count), with: name)
        reply.replaceSubrange(104..<(104 + model.count), with: model)
        return DiscoveredScanner(announcement: VENS.Announcement(reply)!, localIPv4: [192, 0, 2, 10])
    }()
    static let when = Date(timeIntervalSince1970: 1_795_994_100)
    static let utc = TimeZone(identifier: "UTC")!

    @Test func jpegPage() {
        let page = WiFiScanner.Page(index: 2, format: .jpeg, data: syntheticPageFile(.jpeg, dpi: 200), side: .front, sheet: 2)
        let info = WiFiScanner.Info(status: nil, inquiry: syntheticInquiry(product: "ScanSnap iX100", revision: "0V00"),
                                    counters: nil)
        let provenance = ScanProvenance(page: page, scanner: Self.scanner, info: info, scannedAt: Self.when,
                                        timeZone: Self.utc, software: "test")
        #expect(provenance == ScanProvenance(make: "Fujitsu", model: "ScanSnap iX100", firmwareVersion: "0V00",
                                             scannedAt: Self.when, timeZone: Self.utc, resolution: 200, colorMode: "color",
                                             side: "front", software: "test", pixelWidth: 24, pixelHeight: 16,
                                             sheetNumber: 3, pageNumber: 3))
    }

    @Test func serialOnlyWhenAskedFor() {
        let page = WiFiScanner.Page(index: 0, format: .jpeg, data: syntheticPageFile(.jpeg), side: .back, sheet: 0)
        #expect(ScanProvenance(page: page, scanner: Self.scanner).serialNumber == nil)
        #expect(ScanProvenance(page: page, scanner: Self.scanner, includingSerialNumber: true).serialNumber == "A0XX012345")
    }

    @Test func withoutInfoOrResolutionInTheFile() {
        let page = WiFiScanner.Page(index: 1, format: .jpeg, data: syntheticPageFile(.jpeg), side: .back, sheet: 0)
        let provenance = ScanProvenance(page: page, scanner: Self.scanner)
        #expect(provenance.make == "Fujitsu")
        #expect(provenance.model == "ScanSnap iX100")  // from the announcement
        #expect(provenance.firmwareVersion == nil)
        #expect(provenance.resolution == nil)  // the file says none (ImageIO's 72)
        #expect(provenance.side == "back")
        #expect(ScanProvenance(page: page, scanner: Self.scanner, resolution: 300).resolution == 300)
    }

    @Test func groupFourPage() throws {
        let page = WiFiScanner.Page(index: 0, format: .tiff, data: syntheticPageFile(.tiff, dpi: 300), side: .front, sheet: 0)
        let provenance = ScanProvenance(page: page, scanner: Self.scanner, scannedAt: Self.when)
        #expect(provenance.colorMode == "black and white")
        #expect(provenance.resolution == 300)
        let stamped = try page.data(stampedWith: provenance)
        let source = try #require(CGImageSourceCreateWithData(stamped as CFData, nil))
        let tiff = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyTIFFDictionary]
            as? [CFString: Any]
        #expect(tiff?[kCGImagePropertyTIFFModel] as? String == "ScanSnap iX100")
        #expect((tiff?[kCGImagePropertyTIFFCompression] as? NSNumber)?.intValue == 4)
    }

    @Test func offByDefault() throws {
        let page = WiFiScanner.Page(index: 0, format: .jpeg, data: syntheticPageFile(.jpeg), side: .front, sheet: 0)
        #expect(try page.data(stampedWith: nil) == page.data)
    }
}
