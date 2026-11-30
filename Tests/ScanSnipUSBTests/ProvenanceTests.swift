import CoreGraphics
import Foundation
import ImageIO
import Testing
import ScanSnipMetadata
import ScanSnipProtocol
@testable import ScanSnipUSB

@Suite struct USBProvenanceTests {
    static let when = Date(timeIntervalSince1970: 1_795_994_100)

    static func inquiry(_ product: String, _ revision: String) -> VENS.Inquiry {
        var data = [UInt8](repeating: 0x20, count: 36)
        data.replaceSubrange(8..<15, with: Array("FUJITSU".utf8))
        data.replaceSubrange(16..<(16 + product.utf8.count), with: Array(product.utf8))
        data.replaceSubrange(32..<36, with: Array(revision.utf8))
        return VENS.Inquiry(data: data)!
    }

    static func page(_ format: USBScanner.PixelFormat, data: Data? = nil) -> USBScanner.Page {
        var page = USBScanner.Page(index: 3, width: 16, height: 8, resolution: 600, format: format,
                                   data: data ?? Data(count: format.bytesPerLine(width: 16) * 8))
        page.side = .back
        page.sheet = 1
        return page
    }

    @Test func rawGreyPage() {
        let info = USBScanner.Info(inquiry: Self.inquiry("ScanSnap iX500", "0U00"), hardwareStatus: [], limits: nil)
        let provenance = ScanProvenance(page: Self.page(.gray8), info: info, scannedAt: Self.when, software: "test")
        #expect(provenance.make == "Fujitsu")
        #expect(provenance.model == "ScanSnap iX500")
        #expect(provenance.firmwareVersion == "0U00")
        #expect(provenance.resolution == 600)
        #expect(provenance.colorMode == "gray")
        #expect(provenance.side == "back")
        #expect(provenance.sheetNumber == 2)
        #expect(provenance.pageNumber == 4)
        #expect(provenance.pixelWidth == 16 && provenance.pixelHeight == 8)
        #expect(provenance.serialNumber == nil)  // none over USB
        #expect(provenance.scannedAt == Self.when)
    }

    @Test func modelWithoutInfo() {
        #expect(ScanProvenance(page: Self.page(.rgb8)).model == nil)
        #expect(ScanProvenance(page: Self.page(.rgb8), model: .iX100).model == "ScanSnap iX100")
        #expect(ScanProvenance(page: Self.page(.blackAndWhite1)).colorMode == "black and white")
        #expect(ScanProvenance(page: Self.page(.jpeg, data: Data())).colorMode == "color")
    }

    @Test func onlyJPEGPagesAreStamped() throws {
        let raw = Self.page(.rgb8)
        #expect(try raw.data(stampedWith: nil) == raw.data)
        #expect(throws: ScanProvenanceError.notAnImageFile) {
            try raw.data(stampedWith: ScanProvenance(page: raw))
        }
        let image = CGImage(width: 16, height: 8, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: 48,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                            provider: CGDataProvider(data: Data(count: 48 * 8) as CFData)!, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent)!
        let out = NSMutableData()
        let destination = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        let jpeg = Self.page(.jpeg, data: out as Data)
        let stamped = try jpeg.data(stampedWith: ScanProvenance(page: jpeg, model: .iX500))
        let source = try #require(CGImageSourceCreateWithData(stamped as CFData, nil))
        let tiff = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyTIFFDictionary]
            as? [CFString: Any]
        #expect(tiff?[kCGImagePropertyTIFFModel] as? String == "ScanSnap iX500")
        #expect((tiff?[kCGImagePropertyTIFFXResolution] as? NSNumber)?.intValue == 600)
    }
}
