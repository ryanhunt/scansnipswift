import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import ScanSnipMetadata

// MARK: Synthetic images, built in code

enum Synthetic {
    /// A small RGB gradient.
    static func colorImage(width: Int = 40, height: Int = 24) -> CGImage {
        var pixels = [UInt8]()
        for y in 0..<height {
            for x in 0..<width { pixels += [UInt8(x * 6 % 256), UInt8(y * 10 % 256), 90] }
        }
        return image(pixels, width: width, height: height, bitsPerPixel: 24, space: CGColorSpaceCreateDeviceRGB())
    }

    /// A 1-bit page with a black bar across it (1 white, 0 black, as a grey image has it).
    static func bilevelImage(width: Int = 64, height: Int = 32) -> CGImage {
        let bytesPerLine = (width + 7) / 8
        var pixels = [UInt8](repeating: 0xFF, count: bytesPerLine * height)
        for y in 10..<14 { for x in 0..<bytesPerLine { pixels[y * bytesPerLine + x] = 0x00 } }
        return image(pixels, width: width, height: height, bitsPerPixel: 1, space: CGColorSpaceCreateDeviceGray())
    }

    static func image(_ pixels: [UInt8], width: Int, height: Int, bitsPerPixel: Int, space: CGColorSpace) -> CGImage {
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: bitsPerPixel == 24 ? 8 : bitsPerPixel,
                       bitsPerPixel: bitsPerPixel, bytesPerRow: pixels.count / height, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)!
    }

    /// Tags a file has before it is stamped, which stamping must keep.
    static var existing: [CFString: Any] { [
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "Test Artist"],
    ] }

    static func encode(_ image: CGImage, as type: UTType, properties: [CFString: Any] = existing) -> Data {
        let out = NSMutableData()
        let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return out as Data
    }

    /// A Group 4 TIFF, as the iX100 sends black and white.
    static func g4TIFF() -> Data {
        var properties = existing
        properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFArtist: "Test Artist",
                                                      kCGImagePropertyTIFFCompression: 4]
        return encode(bilevelImage(), as: .tiff, properties: properties)
    }
}

// MARK: The compressed image data, to show nothing was re-encoded

enum CompressedData {
    /// JPEG: everything from the start of scan on.
    static func jpeg(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        var i = 2
        while i + 4 <= bytes.count {
            guard bytes[i] == 0xFF else { return nil }
            if bytes[i + 1] == 0xDA { return Data(bytes[i...]) }
            i += 2 + (Int(bytes[i + 2]) << 8 | Int(bytes[i + 3]))
        }
        return nil
    }

    /// PNG: the IDAT chunks' data, joined.
    static func png(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        var i = 8, out = Data()
        while i + 8 <= bytes.count {
            let length = Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
            if String(decoding: bytes[(i + 4)..<(i + 8)], as: UTF8.self) == "IDAT" {
                out.append(contentsOf: bytes[(i + 8)..<(i + 8 + length)])
            }
            i += 12 + length
        }
        return out.isEmpty ? nil : out
    }

    /// TIFF: the first image's strips (StripOffsets 273, StripByteCounts 279), joined, and its compression (259).
    static func tiff(_ data: Data) -> (strips: Data, compression: Int)? {
        let bytes = [UInt8](data)
        guard bytes.count > 8 else { return nil }
        let little = bytes[0] == 0x49
        func u16(_ at: Int) -> Int { little ? Int(bytes[at]) | Int(bytes[at + 1]) << 8 : Int(bytes[at]) << 8 | Int(bytes[at + 1]) }
        func u32(_ at: Int) -> Int { little ? u16(at) | u16(at + 2) << 16 : u16(at) << 16 | u16(at + 2) }
        let ifd = u32(4)
        var offsets: [Int] = [], counts: [Int] = [], compression = 1
        for entry in 0..<u16(ifd) {
            let at = ifd + 2 + entry * 12
            let tag = u16(at), type = u16(at + 2), count = u32(at + 4)
            func values() -> [Int] {
                let size = type == 3 ? 2 : 4
                let start = count * size <= 4 ? at + 8 : u32(at + 8)
                return (0..<count).map { size == 2 ? u16(start + $0 * 2) : u32(start + $0 * 4) }
            }
            switch tag {
            case 259: compression = values()[0]
            case 273: offsets = values()
            case 279: counts = values()
            default: break
            }
        }
        guard !offsets.isEmpty, offsets.count == counts.count else { return nil }
        var strips = Data()
        for (offset, count) in zip(offsets, counts) { strips.append(contentsOf: bytes[offset..<(offset + count)]) }
        return (strips, compression)
    }
}

// MARK: Tests

@Suite struct ScanProvenanceTests {
    static let sydney = TimeZone(identifier: "Australia/Sydney")!
    /// 2026-11-30 10:15:00 in Sydney (+11:00, daylight saving) is 2026-11-29 23:15:00 UTC.
    static let when = Date(timeIntervalSince1970: 1_795_994_100)
    static let full = ScanProvenance(make: "Fujitsu", model: "ScanSnap iX500", firmwareVersion: "0U00", scannedAt: when,
                                     timeZone: sydney, resolution: 300, colorMode: "color", side: "back",
                                     software: "scansnip 1.0", sheetNumber: 2, pageNumber: 4)

    static func properties(_ data: Data) -> [CFString: Any] {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [CFString: Any]
    }

    static func xmp(_ data: Data, _ path: String) -> String? {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        guard let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
              let copy = CGImageMetadataCreateMutableCopy(metadata) else { return nil }
        ScanProvenance.registerAux(copy)
        return CGImageMetadataCopyStringValueWithPath(copy, nil, path as CFString) as String?
    }

    /// Every field `full` writes, read back from `data` (`width` x `height` pixels).
    /// ImageIO's TIFF writer drops EXIF `OffsetTime*` and `UserComment`; its PNG writer rewrites `xmp:CreateDate` from
    /// the digitized date, without the offset.
    /// `turned`: the file's orientation (6, from `Synthetic.existing`) turns it a quarter, so the summary gives the
    /// size as shown, height first; the pixel-size tags stay the stored image's.
    static func checkAllFields(_ data: Data, width: Int, height: Int, colorMode: String = "color", tiffFile: Bool = false,
                               pngFile: Bool = false, turned: Bool = true) {
        let props = properties(data)
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let summary = "Scanned on Fujitsu ScanSnap iX500 (firmware 0U00), 2026-11-30 10:15:00 +11:00, 300 dpi, "
            + "\(colorMode), back side, sheet 2, page 4, \(turned ? height : width) x \(turned ? width : height) px, by scansnip 1.0"
        #expect(tiff[kCGImagePropertyTIFFMake] as? String == "Fujitsu")
        #expect(tiff[kCGImagePropertyTIFFModel] as? String == "ScanSnap iX500")
        #expect(tiff[kCGImagePropertyTIFFSoftware] as? String == "scansnip 1.0")
        #expect(tiff[kCGImagePropertyTIFFDateTime] as? String == "2026:11:30 10:15:00")
        #expect((tiff[kCGImagePropertyTIFFXResolution] as? NSNumber)?.intValue == 300)
        #expect((tiff[kCGImagePropertyTIFFYResolution] as? NSNumber)?.intValue == 300)
        #expect((tiff[kCGImagePropertyTIFFResolutionUnit] as? NSNumber)?.intValue == 2)
        #expect((props[kCGImagePropertyDPIWidth] as? NSNumber)?.intValue == 300)
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:11:30 10:15:00")
        #expect(exif[kCGImagePropertyExifDateTimeDigitized] as? String == "2026:11:30 10:15:00")
        let offset: String? = tiffFile ? nil : "+11:00"
        #expect(exif[kCGImagePropertyExifOffsetTime] as? String == offset)
        #expect(exif[kCGImagePropertyExifOffsetTimeOriginal] as? String == offset)
        #expect(exif[kCGImagePropertyExifOffsetTimeDigitized] as? String == offset)
        #expect((exif[kCGImagePropertyExifPixelXDimension] as? NSNumber)?.intValue == width)
        #expect((exif[kCGImagePropertyExifPixelYDimension] as? NSNumber)?.intValue == height)
        #expect(exif[kCGImagePropertyExifUserComment] as? String == (tiffFile ? nil : summary))
        #expect(tiff[kCGImagePropertyTIFFImageDescription] as? String == summary)
        #expect(exif[kCGImagePropertyExifBodySerialNumber] == nil)  // not set, not written
        #expect(xmp(data, "dc:description") == summary)
        #expect(xmp(data, "xmp:CreatorTool") == "scansnip 1.0")
        #expect(xmp(data, "xmp:CreateDate") == (pngFile ? "2026-11-30T10:15:00" : "2026-11-30T10:15:00+11:00"))
        // ISO 8601 as XMP has it, not TIFF DateTime's "2026:11:30 10:15:00".
        #expect(xmp(data, "xmp:ModifyDate") == (pngFile ? "2026-11-30T10:15:00" : "2026-11-30T10:15:00+11:00"))
        // DateTimeOriginal's XMP twin, also ISO 8601: ImageIO once copied the EXIF string here (found on an iX100 page).
        #expect(xmp(data, "photoshop:DateCreated")?.hasPrefix("2026-11-30T10:15:00") == true)
        #expect(xmp(data, "aux:Firmware") == "0U00")
    }

    /// The tags `Synthetic.existing` put in before stamping.
    static func checkExistingTagsKept(_ data: Data) {
        let props = properties(data)
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        #expect(tiff[kCGImagePropertyTIFFArtist] as? String == "Test Artist")
        #expect((props[kCGImagePropertyOrientation] as? NSNumber)?.intValue == 6)
    }

    @Test func summaryLine() {
        #expect(Self.full.summary(width: 2480, height: 3508) == "Scanned on Fujitsu ScanSnap iX500 (firmware 0U00), "
                + "2026-11-30 10:15:00 +11:00, 300 dpi, color, back side, sheet 2, page 4, 2480 x 3508 px, by scansnip 1.0")
        #expect(ScanProvenance().summary() == "Scanned")
        #expect(ScanProvenance(model: "ScanSnap iX100", pixelWidth: 10, pixelHeight: 20).summary()
                == "Scanned on ScanSnap iX100, 10 x 20 px")
        // The serial never goes in the summary, which is also written to PDFs.
        var withSerial = Self.full
        withSerial.serialNumber = "TEST000000"
        #expect(!withSerial.summary().contains("TEST000000"))
    }

    @Test func jpegRoundTrip() throws {
        let original = Synthetic.encode(Synthetic.colorImage(), as: .jpeg)
        let stamped = try Self.full.write(to: original)
        #expect(CompressedData.jpeg(original) != nil)
        #expect(CompressedData.jpeg(stamped) == CompressedData.jpeg(original))  // not re-encoded
        Self.checkAllFields(stamped, width: 40, height: 24)
        Self.checkExistingTagsKept(stamped)
    }

    @Test func pngRoundTrip() throws {
        let original = Synthetic.encode(Synthetic.colorImage(), as: .png)
        let stamped = try Self.full.write(to: original)
        #expect(CompressedData.png(original) != nil)
        #expect(CompressedData.png(stamped) == CompressedData.png(original))
        Self.checkAllFields(stamped, width: 40, height: 24, pngFile: true)
        Self.checkExistingTagsKept(stamped)
    }

    @Test func tiffRoundTrip() throws {
        let original = Synthetic.encode(Synthetic.colorImage(), as: .tiff)
        let stamped = try Self.full.write(to: original)
        let before = try #require(CompressedData.tiff(original))
        #expect(CompressedData.tiff(stamped)?.strips == before.strips)
        Self.checkAllFields(stamped, width: 40, height: 24, tiffFile: true)
        Self.checkExistingTagsKept(stamped)
    }

    /// The iX100 sends black and white as a CCITT Group 4 TIFF; copying it must keep the G4 strips as they are.
    @Test func groupFourTIFFRoundTrip() throws {
        let original = Synthetic.g4TIFF()
        let before = try #require(CompressedData.tiff(original))
        #expect(before.compression == 4)
        let stamped = try Self.full.write(to: original)
        let after = try #require(CompressedData.tiff(stamped))
        #expect(after.compression == 4)
        #expect(after.strips == before.strips)
        Self.checkAllFields(stamped, width: 64, height: 32, tiffFile: true)
        Self.checkExistingTagsKept(stamped)
    }

    @Test func serialOnlyWhenSet() throws {
        var provenance = Self.full
        provenance.serialNumber = "TEST000000"
        let stamped = try provenance.write(to: Synthetic.encode(Synthetic.colorImage(), as: .jpeg))
        let exif = Self.properties(stamped)[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        #expect(exif[kCGImagePropertyExifBodySerialNumber] as? String == "TEST000000")
    }

    /// A JPEG with no tags at all, as the scanners send: ImageIO wrote `photoshop:DateCreated` in EXIF's format
    /// ("2026:12:01 20:01:07") into such a file, found on an iX100 page over Wi-Fi (2026-12-01).
    @Test func bareJPEGGetsXMPDatesInISOFormat() throws {
        let stamped = try Self.full.write(to: Synthetic.encode(Synthetic.colorImage(), as: .jpeg, properties: [:]))
        #expect(Self.xmp(stamped, "photoshop:DateCreated") == "2026-11-30T10:15:00+11:00")
        #expect(Self.xmp(stamped, "xmp:CreateDate") == "2026-11-30T10:15:00+11:00")
        #expect(Self.xmp(stamped, "xmp:ModifyDate") == "2026-11-30T10:15:00+11:00")
        let exif = Self.properties(stamped)[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:11:30 10:15:00")
    }

    @Test func photoPrintsKeepTheirOriginalDate() throws {
        var provenance = Self.full
        provenance.marksScanAsOriginal = false
        let stamped = try provenance.write(to: Synthetic.encode(Synthetic.colorImage(), as: .jpeg))
        let exif = Self.properties(stamped)[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] == nil)
        #expect(exif[kCGImagePropertyExifOffsetTimeOriginal] == nil)
        #expect(Self.xmp(stamped, "photoshop:DateCreated") == nil)
        #expect(exif[kCGImagePropertyExifDateTimeDigitized] as? String == "2026:11:30 10:15:00")
    }

    @Test func keepsAnExistingDescription() throws {
        var properties = Synthetic.existing
        properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFImageDescription: "Receipt, March"]
        let original = Synthetic.encode(Synthetic.colorImage(), as: .jpeg, properties: properties)
        #expect(Self.xmp(original, "dc:description") == "Receipt, March")
        let stamped = try Self.full.write(to: original)
        #expect(Self.xmp(stamped, "dc:description") == "Receipt, March")
    }

    @Test func emptyProvenanceWritesNothing() throws {
        let original = Synthetic.encode(Synthetic.colorImage(), as: .jpeg)
        #expect(ScanProvenance().isEmpty)
        #expect(try ScanProvenance().write(to: original) == original)
        #expect(!ScanProvenance(software: "x").isEmpty)
        #expect(!ScanProvenance(pageNumber: 1).isEmpty)
    }

    /// With no Make, Model or resolution, ImageIO dropped the TIFF tags it was given unless the orientation is restated.
    @Test(arguments: [UTType.jpeg, .png, .tiff]) func sparseProvenanceKeepsTIFFTags(_ type: UTType) throws {
        let sparse = ScanProvenance(scannedAt: Self.when, timeZone: Self.sydney, software: "scansnip")
        let stamped = try sparse.write(to: Synthetic.encode(Synthetic.colorImage(), as: type, properties: [:]))
        let tiff = Self.properties(stamped)[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        #expect(tiff[kCGImagePropertyTIFFSoftware] as? String == "scansnip")
        #expect(tiff[kCGImagePropertyTIFFDateTime] as? String == "2026:11:30 10:15:00")
        #expect((tiff[kCGImagePropertyTIFFOrientation] as? NSNumber)?.intValue == 1)
        #expect(Self.xmp(stamped, "xmp:ModifyDate")?.hasPrefix("2026-11-30T10:15:00") == true)
    }

    /// EXIF's UserComment holds ASCII only; the XMP description keeps the text as it is.
    @Test func userCommentInLatinLetters() throws {
        let provenance = ScanProvenance(software: "Prüfung 日本")
        let stamped = try provenance.write(to: Synthetic.encode(Synthetic.colorImage(), as: .jpeg, properties: [:]))
        let exif = Self.properties(stamped)[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let comment = try #require(exif[kCGImagePropertyExifUserComment] as? String)
        #expect(comment.hasPrefix("Scanned, 40 x 24 px, by Prufung "))
        #expect(comment.allSatisfy(\.isASCII) && !comment.contains("?"))
        #expect(Self.xmp(stamped, "dc:description") == "Scanned, 40 x 24 px, by Prüfung 日本")
    }

    /// EXIF dates are local time and an offset; behind UTC, and half an hour off the hour.
    @Test(arguments: [("America/New_York", "2026:11:29 18:15:00", "-05:00"), ("Asia/Kolkata", "2026:11:30 04:45:00", "+05:30")])
    func otherOffsets(_ zone: String, _ date: String, _ offset: String) throws {
        let provenance = ScanProvenance(scannedAt: Self.when, timeZone: TimeZone(identifier: zone)!)
        let stamped = try provenance.write(to: Synthetic.encode(Synthetic.colorImage(), as: .jpeg, properties: [:]))
        let exif = Self.properties(stamped)[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        #expect(exif[kCGImagePropertyExifDateTimeDigitized] as? String == date)
        #expect(exif[kCGImagePropertyExifOffsetTimeDigitized] as? String == offset)
    }

    /// The iX500's limits page goes down to 50 dpi; only exactly 72 is ImageIO's "none given".
    @Test func lowResolution() throws {
        let stamped = try ScanProvenance(resolution: 50).write(to: Synthetic.encode(Synthetic.colorImage(), as: .png, properties: [:]))
        let tiff = Self.properties(stamped)[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        #expect((tiff[kCGImagePropertyTIFFXResolution] as? NSNumber)?.intValue == 50)
        #expect(ScanProvenance.facts(of: stamped)?.resolution == 50)
    }

    @Test func notAnImage() {
        #expect(throws: ScanProvenanceError.unreadableImage) { try Self.full.write(to: Data([1, 2, 3, 4])) }
    }

    /// Raw pixels encoded on this device (a USB page) get the same tags at encode time.
    @Test func encodeTimePNG() throws {
        let out = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        Self.full.addImage(Synthetic.colorImage(width: 30, height: 20), to: destination)
        #expect(CGImageDestinationFinalize(destination))
        Self.checkAllFields(out as Data, width: 30, height: 20, pngFile: true, turned: false)
    }

    @Test func imageFacts() throws {
        let gray = Synthetic.image([UInt8](repeating: 128, count: 8 * 4), width: 8, height: 4, bitsPerPixel: 8,
                                   space: CGColorSpaceCreateDeviceGray())
        let png = Synthetic.encode(gray, as: .png, properties: [kCGImagePropertyDPIWidth: 200, kCGImagePropertyDPIHeight: 200])
        #expect(ScanProvenance.facts(of: png) == .init(width: 8, height: 4, resolution: 200, colorMode: "gray"))
        let jpeg = Synthetic.encode(Synthetic.colorImage(), as: .jpeg, properties: [:])
        #expect(ScanProvenance.facts(of: jpeg) == .init(width: 40, height: 24, resolution: nil, colorMode: "color"))
        #expect(ScanProvenance.facts(of: Synthetic.g4TIFF())?.colorMode == "black and white")
        #expect(ScanProvenance.facts(of: Data([0])) == nil)
    }
}

@Suite struct ScanProvenancePDFTests {
    /// A one-page PDF made with CoreGraphics, with a title and an author already set, and `extra` info.
    static func syntheticPDF(_ extra: [CFString: Any] = [:]) -> Data {
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 100)
        var info: [CFString: Any] = [kCGPDFContextTitle: "Existing title", kCGPDFContextAuthor: "Existing author"]
        info.merge(extra) { _, new in new }
        let context = CGContext(consumer: CGDataConsumer(data: out)!, mediaBox: &box, info as CFDictionary)!
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 10, y: 10, width: 50, height: 20))
        context.endPDFPage()
        context.closePDF()
        return out as Data
    }

    /// A text string in the PDF's Info dictionary; nil if it is missing or not a string.
    static func infoString(_ pdf: Data, _ key: String) -> String? {
        // The Info dictionary belongs to the document: keep the document alive while reading it.
        guard let provider = CGDataProvider(data: pdf as CFData), let document = CGPDFDocument(provider) else { return nil }
        return withExtendedLifetime(document) {
            guard let info = document.info else { return nil }
            var value: CGPDFStringRef?
            guard CGPDFDictionaryGetString(info, key, &value), let value else { return nil }
            return CGPDFStringCopyTextString(value) as String?
        }
    }

    @Test func documentInfoRoundTrip() throws {
        var provenance = ScanProvenanceTests.full
        provenance.serialNumber = "TEST000000"
        provenance.pixelWidth = 2480
        provenance.pixelHeight = 3508
        let written = try provenance.writePDF(to: Self.syntheticPDF(), author: "A. Tester")
        let document = try #require(PDFDocument(data: written))
        let attributes = document.documentAttributes ?? [:]
        let summary = "Scanned on Fujitsu ScanSnap iX500 (firmware 0U00), 2026-11-30 10:15:00 +11:00, 300 dpi, color, "
            + "back side, sheet 2, page 4, 2480 x 3508 px, by scansnip 1.0"
        #expect(attributes[PDFDocumentAttribute.titleAttribute] as? String == "Existing title")  // kept: no title given
        #expect(attributes[PDFDocumentAttribute.authorAttribute] as? String == "A. Tester")
        #expect(attributes[PDFDocumentAttribute.subjectAttribute] as? String == summary)
        #expect(attributes[PDFDocumentAttribute.creatorAttribute] as? String == "Fujitsu ScanSnap iX500 (firmware 0U00)")
        // macOS 27.2 writes Producer and the dates as given. macOS 26.7.2 (CI, 2026-11-30) writes its own: Producer
        // "macOS Version 26.7.2 (...) Quartz PDFContext" and the time of writing.
        if #available(macOS 27, iOS 27, *) {
            #expect(attributes[PDFDocumentAttribute.producerAttribute] as? String == "scansnip 1.0")
            #expect(attributes[PDFDocumentAttribute.creationDateAttribute] as? Date == ScanProvenanceTests.when)
            #expect(attributes[PDFDocumentAttribute.modificationDateAttribute] as? Date == ScanProvenanceTests.when)
        } else {
            #expect(attributes[PDFDocumentAttribute.producerAttribute] as? String != "scansnip 1.0")
        }
        #expect(attributes[PDFDocumentAttribute.keywordsAttribute] as? [String] == ["scan", "Fujitsu", "ScanSnap iX500", "color", "300 dpi"])
        // One text string in the file, as the PDF spec has Keywords, not an array (read through CoreGraphics: the
        // file's layout differs between macOS and iOS).
        #expect(Self.infoString(written, "Keywords") == "scan, Fujitsu, ScanSnap iX500, color, 300 dpi")
        // The serial is never written to a PDF.
        #expect(!String(decoding: written, as: UTF8.self).contains("TEST000000"))
        #expect(document.pageCount == 1)
    }

    @Test func stampsTheAppsDocument() throws {
        let document = try #require(PDFDocument(data: Self.syntheticPDF()))
        ScanProvenanceTests.full.write(to: document, title: "Scan")
        let attributes = document.documentAttributes ?? [:]
        #expect(attributes[PDFDocumentAttribute.titleAttribute] as? String == "Scan")
        #expect(attributes[PDFDocumentAttribute.authorAttribute] as? String == "Existing author")
        #expect(attributes[PDFDocumentAttribute.producerAttribute] as? String == "scansnip 1.0")
    }

    /// What the app already wrote stays: Subject and Creator are filled only when missing, Keywords are added to.
    @Test func keepsTheAppsSubjectCreatorAndKeywords() throws {
        let pdf = Self.syntheticPDF([kCGPDFContextSubject: "March receipts", kCGPDFContextCreator: "MyApp",
                                     kCGPDFContextKeywords: "receipt, scan"])
        let document = try #require(PDFDocument(data: try ScanProvenanceTests.full.writePDF(to: pdf)))
        let attributes = document.documentAttributes ?? [:]
        #expect(attributes[PDFDocumentAttribute.subjectAttribute] as? String == "March receipts")
        #expect(attributes[PDFDocumentAttribute.creatorAttribute] as? String == "MyApp")
        #expect(attributes[PDFDocumentAttribute.keywordsAttribute] as? [String]
                == ["receipt", "scan", "Fujitsu", "ScanSnap iX500", "color", "300 dpi"])
    }

    @Test func emptyProvenanceLeavesThePDFAlone() throws {
        let document = try #require(PDFDocument(data: Self.syntheticPDF()))
        let before = document.documentAttributes?.count
        ScanProvenance().write(to: document)
        #expect(document.documentAttributes?.count == before)
        #expect(document.documentAttributes?[PDFDocumentAttribute.subjectAttribute] == nil)
        #expect(ScanProvenance().pdfDocumentInfo().isEmpty)
        #expect(ScanProvenance().pdfDocumentInfo(title: "Scan").keys.map(\.rawValue) == [PDFDocumentAttribute.titleAttribute.rawValue])
    }

    @Test func unreadablePDF() {
        #expect(throws: ScanProvenanceError.unreadablePDF) {
            try ScanProvenanceTests.full.writePDF(to: Data("not a pdf".utf8))
        }
    }
}
