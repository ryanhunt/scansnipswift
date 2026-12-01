import CoreGraphics
import Foundation
import ImageIO

/// Failures of the metadata writers.
public enum ScanProvenanceError: Error, Equatable, Sendable {
    /// The data is not an image ImageIO can open.
    case unreadableImage
    /// The data is not a PDF PDFKit can open.
    case unreadablePDF
    /// ImageIO or PDFKit could not write the file back.
    case writeFailed
    /// The page is raw pixels, not an image file: encode it with `ScanProvenance.addImage(_:to:properties:)`.
    case notAnImageFile
}

/// Where and how a page was scanned: scanner, firmware, time, resolution, size, colour, side. Off unless asked for:
/// nothing in this package writes it unless the app calls ``write(to:)`` (or `scansnip ... --metadata`).
///
/// The same shape as `ScanProvenance` in the maintainer's phastphotoswift (same field names, tags and PDF keys), so
/// files from either read the same; the differences are noted where they are. Written as standard tags, so Finder's
/// Get Info, Preview, Photos, Lightroom and `exiftool` show it:
///
/// | field | tag |
/// |---|---|
/// | make, model | TIFF `Make`, `Model` |
/// | software | TIFF `Software`, XMP `xmp:CreatorTool` |
/// | scanned at | XMP `xmp:ModifyDate` (ImageIO writes TIFF `DateTime` from it), EXIF `DateTimeDigitized` + `OffsetTimeDigitized`, `OffsetTime`, XMP `xmp:CreateDate`; and EXIF `DateTimeOriginal` + `OffsetTimeOriginal` with XMP `photoshop:DateCreated` unless ``marksScanAsOriginal`` is false |
/// | resolution | TIFF `XResolution`, `YResolution`, `ResolutionUnit` (inches) |
/// | pixel size | EXIF `PixelXDimension`, `PixelYDimension`, read from the image itself |
/// | firmware | XMP `aux:Firmware` (Adobe's camera namespace) |
/// | serial number | EXIF `BodySerialNumber`, only when set: it identifies the scanner (and, on Wi-Fi, its last four characters are the factory password) |
/// | everything | EXIF `UserComment`, one readable line (``summary(width:height:)``) in ASCII (other letters spelt in Latin, as EXIF has it); also XMP `dc:description`, as written, when the file has none |
///
/// The compressed image data is copied, not re-encoded, and every tag already in the file that this does not set
/// is kept, but the file is no longer byte for byte what the scanner sent. Fields left nil are not written, and an
/// empty provenance writes nothing. The summary gives the size as the image is shown (orientations 5 to 8 swap it);
/// the pixel-size tags stay the stored image's. TIFF `Orientation` is restated as it was (1 if absent), because
/// without Make, Model or resolution ImageIO dropped the other TIFF tags. ImageIO also copies the summary into TIFF
/// `ImageDescription`.
///
/// Two limits of ImageIO's writers (macOS 27.2, 2026-11-30): a TIFF file gets no EXIF `OffsetTime*` or `UserComment`
/// (the offset is still in `xmp:CreateDate`, the summary in `ImageDescription` and `dc:description`); in a PNG
/// ImageIO rewrites `xmp:CreateDate` and `xmp:ModifyDate` without the offset (still in `OffsetTimeDigitized`).
public struct ScanProvenance: Equatable, Sendable {
    /// Scanner maker: `Fujitsu` for the ScanSnaps this package knows (what their INQUIRY answers and their badge says).
    public var make: String?
    /// Scanner model, such as `ScanSnap iX500`.
    public var model: String?
    /// The firmware revision INQUIRY reports, such as `0U00`.
    public var firmwareVersion: String?
    /// The scanner's serial number. It identifies the scanner, and on Wi-Fi its last four characters are the
    /// factory password: set it only when the user asked for it.
    public var serialNumber: String?
    /// When the page was scanned.
    public var scannedAt: Date?
    /// The time zone `scannedAt` is shown in (EXIF dates are local time plus an offset).
    public var timeZone: TimeZone
    /// Scan resolution in dots per inch.
    public var resolution: Int?
    /// `color`, `gray` or `black and white`, as people read it.
    public var colorMode: String?
    /// Which side of the sheet: `front` or `back`.
    public var side: String?
    /// The program that made the file, such as `scansnip`.
    public var software: String?
    /// The page's size in pixels, for the summary when no image is at hand (a PDF page). Image files are stamped
    /// with their own size.
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    /// The sheet in the scan, counting from 1; a duplex sheet's two sides share it.
    public var sheetNumber: Int?
    /// The page in the scan, counting from 1.
    public var pageNumber: Int?
    /// Also write the scan time as EXIF `DateTimeOriginal`: for a document the scan is the original. Set false for
    /// photo prints, whose original date is when the photo was taken (phastphotoswift never writes it).
    public var marksScanAsOriginal: Bool

    public init(make: String? = nil, model: String? = nil, firmwareVersion: String? = nil, serialNumber: String? = nil,
                scannedAt: Date? = nil, timeZone: TimeZone = .current, resolution: Int? = nil,
                colorMode: String? = nil, side: String? = nil, software: String? = nil,
                pixelWidth: Int? = nil, pixelHeight: Int? = nil, sheetNumber: Int? = nil, pageNumber: Int? = nil,
                marksScanAsOriginal: Bool = true) {
        self.make = make
        self.model = model
        self.firmwareVersion = firmwareVersion
        self.serialNumber = serialNumber
        self.scannedAt = scannedAt
        self.timeZone = timeZone
        self.resolution = resolution
        self.colorMode = colorMode
        self.side = side
        self.software = software
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.sheetNumber = sheetNumber
        self.pageNumber = pageNumber
        self.marksScanAsOriginal = marksScanAsOriginal
    }

    /// The scanner as people name it: `Fujitsu ScanSnap iX500 (firmware 0U00)`, or nil when neither make nor model
    /// is known.
    public var scannerDescription: String? {
        let name = [make, model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        guard !name.isEmpty else { return nil }
        return firmwareVersion.map { "\(name) (firmware \($0))" } ?? name
    }

    /// True when no field is set: such a provenance writes nothing (``write(to:)`` returns the file unchanged).
    public var isEmpty: Bool {
        let texts = [make, model, firmwareVersion, serialNumber, colorMode, side, software]
        let numbers = [resolution, pixelWidth, pixelHeight, sheetNumber, pageNumber]
        return scannedAt == nil && texts.allSatisfy { ($0 ?? "").isEmpty } && numbers.allSatisfy { $0 == nil }
    }

    /// One readable line with every known field except the serial number: `Scanned on Fujitsu ScanSnap iX500
    /// (firmware 0U00), 2026-11-30 10:15:00 +11:00, 300 dpi, color, back side, sheet 2, page 4, 2480 x 3508 px, by
    /// scansnip`. `width` and `height` default to ``pixelWidth`` and ``pixelHeight``.
    public func summary(width: Int? = nil, height: Int? = nil) -> String {
        var parts: [String] = []
        parts.append(scannerDescription.map { "Scanned on \($0)" } ?? "Scanned")
        if let scannedAt { parts.append(Self.readableDate(scannedAt, timeZone)) }
        if let resolution { parts.append("\(resolution) dpi") }
        if let colorMode, !colorMode.isEmpty { parts.append(colorMode) }
        if let side, !side.isEmpty { parts.append("\(side) side") }
        if let sheetNumber { parts.append("sheet \(sheetNumber)") }
        if let pageNumber { parts.append("page \(pageNumber)") }
        if let width = width ?? pixelWidth, let height = height ?? pixelHeight, width > 0, height > 0 {
            parts.append("\(width) x \(height) px")
        }
        if let software, !software.isEmpty { parts.append("by \(software)") }
        return parts.joined(separator: ", ")
    }

    // MARK: Images

    /// Returns `data` (a JPEG, PNG or TIFF file, the Group 4 TIFFs of the iX100 included) with the provenance
    /// written in. The compressed image is copied as it is and the file keeps its other tags, but the file is no
    /// longer byte for byte what the scanner sent. An empty provenance returns `data` unchanged. HEIC is not checked.
    ///
    /// Only for encoded files: a `USBScanner.Page` in a raw pixel format is not one; encode it with
    /// ``addImage(_:to:properties:)``.
    public func write(to data: Data) throws -> Data {
        guard !isEmpty else { return data }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let type = CGImageSourceGetType(source) else {
            throw ScanProvenanceError.unreadableImage
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        let existing = CGImageSourceCopyMetadataAtIndex(source, 0, nil)
        let hasDescription = existing.flatMap { CGImageMetadataCopyTagWithPath($0, nil, "dc:description" as CFString) } != nil
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue
        let patch = metadata(width: width, height: height, orientation: orientation, describing: !hasDescription)

        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, type, 1, nil) else {
            throw ScanProvenanceError.writeFailed
        }
        let options: [CFString: Any] = [kCGImageDestinationMetadata: patch, kCGImageDestinationMergeMetadata: true]
        guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil) else {
            throw ScanProvenanceError.writeFailed
        }
        return out as Data
    }

    /// Writes the provenance into the image file in place (atomically).
    public func write(toFileAt url: URL) throws {
        try write(to: Data(contentsOf: url)).write(to: url, options: .atomic)
    }

    /// Adds `image` to `destination` with the provenance as its metadata, for pages encoded on this device (a
    /// `USBScanner.Page` of raw pixels saved as PNG or TIFF). `properties` are ImageIO's destination options, such as
    /// the compression; the resolution comes from ``resolution``.
    public func addImage(_ image: CGImage, to destination: CGImageDestination, properties: [CFString: Any] = [:]) {
        guard !isEmpty else { return CGImageDestinationAddImage(destination, image, properties as CFDictionary) }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue
        let patch = metadata(width: image.width, height: image.height, orientation: orientation, describing: true)
        CGImageDestinationAddImageAndMetadata(destination, image, patch, properties as CFDictionary)
    }

    /// The tags as XMP, which ImageIO also writes as the matching EXIF and TIFF tags. `width` and `height` are the
    /// stored image's; `orientation` is the file's EXIF orientation, if any.
    func metadata(width: Int?, height: Int?, orientation: Int?, describing: Bool) -> CGMutableImageMetadata {
        let patch = CGImageMetadataCreateMutable()
        func set(_ path: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            CGImageMetadataSetValueWithPath(patch, nil, path as CFString, value as CFString)
        }
        /// An EXIF or TIFF tag, through ImageIO's own mapping to XMP, so each format's writer finds it.
        func set(_ dictionary: CFString, _ key: CFString, _ value: Any?) {
            guard let value else { return }
            if let text = value as? String, text.isEmpty { return }
            CGImageMetadataSetValueMatchingImageProperty(patch, dictionary, key, value as CFTypeRef)
        }
        let tiff = kCGImagePropertyTIFFDictionary, exif = kCGImagePropertyExifDictionary
        // With no Make, Model or resolution in the patch, a JPEG or PNG lost every TIFF tag in it (Software,
        // DateTime; macOS 27.2): restating the orientation keeps them.
        set(tiff, kCGImagePropertyTIFFOrientation, (orientation ?? 1) as NSNumber)
        set(tiff, kCGImagePropertyTIFFMake, make)
        set(tiff, kCGImagePropertyTIFFModel, model)
        set(tiff, kCGImagePropertyTIFFSoftware, software)
        set("xmp:CreatorTool", software)
        if let resolution, resolution > 0 {
            set(tiff, kCGImagePropertyTIFFXResolution, resolution as NSNumber)
            set(tiff, kCGImagePropertyTIFFYResolution, resolution as NSNumber)
            set(tiff, kCGImagePropertyTIFFResolutionUnit, 2 as NSNumber)
        }
        if let scannedAt {
            let date = Self.exifDate(scannedAt, timeZone), offset = Self.offset(scannedAt, timeZone)
            // Not TIFF DateTime: ImageIO copied that string, in EXIF's format, into xmp:ModifyDate, where XMP wants
            // ISO 8601. Given xmp:ModifyDate it writes DateTime itself, in EXIF's format.
            set("xmp:ModifyDate", Self.isoDate(scannedAt, timeZone))
            set(exif, kCGImagePropertyExifDateTimeDigitized, date)
            set(exif, kCGImagePropertyExifOffsetTimeDigitized, offset)
            set(exif, kCGImagePropertyExifOffsetTime, offset)
            if marksScanAsOriginal {
                set(exif, kCGImagePropertyExifDateTimeOriginal, date)
                set(exif, kCGImagePropertyExifOffsetTimeOriginal, offset)
                // ImageIO keeps DateTimeOriginal as XMP photoshop:DateCreated, with EXIF's string, which a TIFF and a
                // JPEG with no tags yet (as the scanners send) kept (macOS 27.2, 2026-12-01). Restate it in ISO 8601,
                // after DateTimeOriginal, which would overwrite it.
                set("photoshop:DateCreated", Self.isoDate(scannedAt, timeZone))
            }
            set("xmp:CreateDate", Self.isoDate(scannedAt, timeZone))
        }
        if let width, let height, width > 0, height > 0 {
            set(exif, kCGImagePropertyExifPixelXDimension, width as NSNumber)
            set(exif, kCGImagePropertyExifPixelYDimension, height as NSNumber)
        }
        set(exif, kCGImagePropertyExifBodySerialNumber, serialNumber)
        if let firmwareVersion, !firmwareVersion.isEmpty {
            Self.registerAux(patch)
            set("aux:Firmware", firmwareVersion)
        }
        // The size as the image is shown: orientations 5 to 8 turn it a quarter.
        let turned = (5...8).contains(orientation ?? 1)
        let line = summary(width: turned ? height : width, height: turned ? width : height)
        // EXIF writes UserComment as ASCII (ü and Japanese came back as ?), so spell it in Latin letters there.
        set(exif, kCGImagePropertyExifUserComment, line.applyingTransform(StringTransform("Any-Latin; Latin-ASCII"),
                                                                           reverse: false) ?? line)
        if describing { set("dc:description", line) }
        return patch
    }

    static func registerAux(_ metadata: CGMutableImageMetadata) {
        CGImageMetadataRegisterNamespaceForPrefix(metadata, "http://ns.adobe.com/exif/1.0/aux/" as CFString,
                                                  "aux" as CFString, nil)
    }

    // MARK: Reading an image's own facts

    /// What an encoded page says about itself, for filling in a provenance: its pixel size, its resolution (nil when
    /// the file gives none, which ImageIO reports as 72) and its colour.
    package struct ImageFacts: Equatable, Sendable {
        package var width: Int?
        package var height: Int?
        package var resolution: Int?
        /// `color`, `gray` or `black and white`.
        package var colorMode: String?
    }

    package static func facts(of data: Data) -> ImageFacts? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        func int(_ key: CFString) -> Int? { (properties[key] as? NSNumber)?.intValue }
        var facts = ImageFacts(width: int(kCGImagePropertyPixelWidth), height: int(kCGImagePropertyPixelHeight))
        if let dpi = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue, dpi > 0, dpi != 72 {
            facts.resolution = Int(dpi.rounded())
        }
        let model = properties[kCGImagePropertyColorModel] as? String
        // ImageIO reports a Group 4 TIFF as 8-bit grey; its compression (CCITT 2, 3 or 4) says it is 1 bit.
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let compression = (tiff?[kCGImagePropertyTIFFCompression] as? NSNumber)?.intValue
        if int(kCGImagePropertyDepth) == 1 || [2, 3, 4].contains(compression) {
            facts.colorMode = "black and white"
        } else if model == (kCGImagePropertyColorModelGray as String) {
            facts.colorMode = "gray"
        } else if model == (kCGImagePropertyColorModelRGB as String) {
            facts.colorMode = "color"
        }
        return facts
    }

    // MARK: Dates

    static func formatter(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    /// `2026:11:30 10:15:00`, local time in `timeZone`.
    static func exifDate(_ date: Date, _ timeZone: TimeZone) -> String {
        formatter("yyyy:MM:dd HH:mm:ss", timeZone).string(from: date)
    }

    /// `+11:00`.
    static func offset(_ date: Date, _ timeZone: TimeZone) -> String {
        formatter("xxx", timeZone).string(from: date)
    }

    /// `2026-11-30T10:15:00+11:00`.
    static func isoDate(_ date: Date, _ timeZone: TimeZone) -> String {
        formatter("yyyy-MM-dd'T'HH:mm:ssxxx", timeZone).string(from: date)
    }

    static func readableDate(_ date: Date, _ timeZone: TimeZone) -> String {
        formatter("yyyy-MM-dd HH:mm:ss xxx", timeZone).string(from: date)
    }
}
