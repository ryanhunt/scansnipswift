import Foundation
import PDFKit

/// PDF has no EXIF: provenance goes in the document information dictionary (Preview's Inspector, Acrobat's Document
/// Properties, `mdls`, Spotlight). The keys are phastphotoswift's:
///
/// | field | PDF key |
/// |---|---|
/// | the summary line (scanner, date, dpi, colour, side, size) | `Subject` |
/// | scanner (make, model, firmware) | `Creator` (the device the document came from), else the software |
/// | software | `Producer` |
/// | scanned at | `CreationDate` and `ModDate` |
/// | make, model, colour, resolution, "scan" | `Keywords`, one comma-separated text string as the PDF spec has it |
/// | `title`, `author` arguments | `Title`, `Author` |
///
/// PDFKit writes these to the Info dictionary only: the saved PDF has no XMP metadata stream (checked on macOS 27.2,
/// 2026-11-30). Given an array for `Keywords` it writes a PDF array, which the spec does not allow there, so this
/// passes one string; PDFKit still reads it back as a list.
///
/// On macOS 26 PDFKit's writer keeps every key but three: `dataRepresentation()` writes its own `Producer` ("macOS
/// Version 26.7.2 ... Quartz PDFContext") and the time of writing as `CreationDate` and `ModDate` (macOS 26.7.2,
/// 2026-11-30). macOS 27.2 writes them as given. The document's `documentAttributes` hold them either way. Not
/// yet checked on iOS.
///
/// This only stamps a document the app has made: building PDFs from pages is the app's job (docs/ROADMAP.md). The
/// serial number is never written to a PDF, since documents are shared more than images are.
extension ScanProvenance {
    /// The attributes for `PDFDocument.documentAttributes`.
    public func pdfDocumentInfo(title: String? = nil, author: String? = nil) -> [PDFDocumentAttribute: Any] {
        var info: [PDFDocumentAttribute: Any] = [.subjectAttribute: summary()]
        if let title, !title.isEmpty { info[.titleAttribute] = title }
        if let author, !author.isEmpty { info[.authorAttribute] = author }
        if let creator = scannerDescription ?? software { info[.creatorAttribute] = creator }
        if let software, !software.isEmpty { info[.producerAttribute] = software }
        if let scannedAt {
            info[.creationDateAttribute] = scannedAt
            info[.modificationDateAttribute] = scannedAt
        }
        if !keywords.isEmpty { info[.keywordsAttribute] = keywords.joined(separator: ", ") }
        return info
    }

    /// Merges the provenance into `document`'s attributes; keys it does not set are kept. Write the document out
    /// as usual (`dataRepresentation()` or `write(to:)`).
    public func write(to document: PDFDocument, title: String? = nil, author: String? = nil) {
        var attributes = document.documentAttributes ?? [:]
        for (key, value) in pdfDocumentInfo(title: title, author: author) { attributes[key] = value }
        document.documentAttributes = attributes
    }

    /// Returns the PDF with the provenance merged into its document information.
    public func writePDF(to data: Data, title: String? = nil, author: String? = nil) throws -> Data {
        guard let document = PDFDocument(data: data) else { throw ScanProvenanceError.unreadablePDF }
        write(to: document, title: title, author: author)
        guard let out = document.dataRepresentation() else { throw ScanProvenanceError.writeFailed }
        return out
    }

    var keywords: [String] {
        var words = ["scan"]
        for value in [make, model, colorMode] { if let value, !value.isEmpty { words.append(value) } }
        if let resolution { words.append("\(resolution) dpi") }
        return words
    }
}
