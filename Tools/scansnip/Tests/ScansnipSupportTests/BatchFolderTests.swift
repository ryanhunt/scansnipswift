import Foundation
import ImageIO
import ScanSnipMetadata
import Testing
@testable import ScansnipSupport

/// A new directory for one test, removed with it.
final class Scratch {
    let url = FileManager.default.temporaryDirectory.appending(path: "scansnip-tests-\(UUID().uuidString)")
    deinit { try? FileManager.default.removeItem(at: url) }

    var contents: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }
}

private let utc = TimeZone(identifier: "UTC")!
/// 22 December 2026, 22:15:00 UTC.
private let moment = Date(timeIntervalSince1970: 1_797_977_700)

@Suite struct BatchFolderTests {
    let scratch = Scratch()

    private func batch() throws -> BatchFolder {
        try BatchFolder.create(in: scratch.url, date: moment, timeZone: utc)
    }

    @Test func aSecondBatchInTheSameSecondKeepsTheFirst() throws {
        let first = try batch()
        let page = try first.save(Data("first".utf8), as: "scan-001.jpg")
        let second = try batch()
        try second.save(Data("second".utf8), as: "scan-001.jpg")
        #expect(first.url.lastPathComponent == "scan-20261222-221500")
        #expect(second.url.lastPathComponent == "scan-20261222-221500-2")
        #expect(try Data(contentsOf: page) == Data("first".utf8))
        #expect(scratch.contents == ["scan-20261222-221500", "scan-20261222-221500-2"])
    }

    @Test func aFileOrFolderWithTheNameIsLeftAlone() throws {
        try FileManager.default.createDirectory(at: scratch.url, withIntermediateDirectories: true)
        let taken = scratch.url.appending(path: "scan-20261222-221500")
        try Data("mine".utf8).write(to: taken)
        #expect(try batch().url.lastPathComponent == "scan-20261222-221500-2")
        #expect(try Data(contentsOf: taken) == Data("mine".utf8))
    }

    @Test func racingBatchesEachGetTheirOwnFolder() async throws {
        let directory = scratch.url
        let names = try await withThrowingTaskGroup(of: String.self) { group in
            for index in 0..<40 {
                group.addTask {
                    let batch = try BatchFolder.create(in: directory, date: moment, timeZone: utc)
                    try batch.save(Data("\(index)".utf8), as: "scan-001.jpg")
                    let saved = try Data(contentsOf: batch.url.appending(path: "scan-001.jpg"))
                    #expect(saved == Data("\(index)".utf8))
                    return batch.url.lastPathComponent
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(Set(names).count == 40)
    }

    @Test func aFileIsNeverReplaced() throws {
        let batch = try batch()
        // Only the back is there: the front still saves, and the back is refused.
        let back = try batch.save(Data("back".utf8), as: "scan-001-back.jpg")
        try batch.save(Data("front".utf8), as: "scan-001.jpg")
        #expect(throws: BatchFolder.SaveError.self) { try batch.save(Data("other".utf8), as: "scan-001-back.jpg") }
        #expect(try Data(contentsOf: back) == Data("back".utf8))
    }

    @Test func aFailedWriteLeavesNoPartOfItselfAndKeepsEarlierPages() throws {
        // The volume fills up part-way through the second page.
        let batch = try BatchFolder.create(in: scratch.url, prefix: "scan", date: moment, timeZone: utc) { data, descriptor in
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
            guard data.count < 100 else {
                try handle.write(contentsOf: data.prefix(100))
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try handle.write(contentsOf: data)
        }
        let front = try batch.save(Data("front".utf8), as: "scan-001.jpg")
        let error = #expect(throws: BatchFolder.SaveError.self) {
            try batch.save(Data(repeating: 7, count: 200), as: "scan-001-back.jpg")
        }
        #expect(error?.file.hasSuffix("scan-001-back.jpg") == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: batch.url.path) == ["scan-001.jpg"])
        #expect(try Data(contentsOf: front) == Data("front".utf8))
    }

    @Test func onlyAnEmptyFolderIsRemoved() throws {
        let empty = try batch(), used = try batch()
        try used.save(Data("page".utf8), as: "scan-001.jpg")
        empty.removeIfEmpty()
        used.removeIfEmpty()
        #expect(scratch.contents == ["scan-20261222-221500-2"])
    }

    @Test func checkingTheOutputLeavesNothingBehind() throws {
        try BatchFolder.check(scratch.url)
        #expect(scratch.contents.isEmpty)
        let file = scratch.url.appending(path: "file")
        try Data().write(to: file)
        #expect(throws: (any Error).self) { try BatchFolder.check(file.appending(path: "out")) }
    }

    @Test func savedPathsStayRelativeToTheDirectoryGiven() throws {
        // What the tool prints: as the user gave it, without the home folder's name.
        let base = URL(filePath: scratch.url.path, directoryHint: .isDirectory)
        let batch = try BatchFolder.create(in: URL(fileURLWithPath: "scans", relativeTo: base), date: moment, timeZone: utc)
        let file = try batch.save(Data("page".utf8), as: "scan-001.jpg")
        #expect(file.relativePath == "scans/scan-20261222-221500/scan-001.jpg")
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}

@Suite struct PNGPageTests {
    /// The PNG's size, resolution and pixels, drawn as 8-bit grey (0 black, 255 white) whatever its own depth.
    private func decoded(_ png: Data) throws -> (width: Int, height: Int, dpi: Int?, pixels: [UInt8]) {
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == "public.png")
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var pixels = [UInt8](repeating: 0x55, count: image.width * image.height)
        let space = try #require(image.colorSpace)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                                 bitsPerComponent: 8, bytesPerRow: image.width, space: space, bitmapInfo: 0))
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return (image.width, image.height, (properties?[kCGImagePropertyDPIWidth] as? NSNumber)?.intValue, pixels)
    }

    @Test func greyAndBlackAndWhitePagesEncode() throws {
        let grey = try decoded(pngData(Data([10, 200, 30, 40]), width: 2, height: 2, resolution: 300, format: .gray8,
                                       provenance: nil))
        #expect(grey.width == 2 && grey.height == 2 && grey.dpi == 300)
        #expect(grey.pixels == [10, 200, 30, 40])
        // In the page 1 is black: 1010 0000 is black, white, black, then white.
        let mono = try decoded(pngData(Data([0b1010_0000]), width: 8, height: 1, resolution: 300, format: .blackAndWhite1,
                                       provenance: nil))
        #expect(mono.width == 8 && mono.height == 1)
        #expect(mono.pixels == [0, 255, 0, 255, 255, 255, 255, 255])
    }

    @Test func aColourPageKeepsItsPixels() throws {
        // Red then blue, and green then white; three bytes a pixel, no padding.
        let pixels: [UInt8] = [255, 0, 0, 0, 0, 255, 0, 255, 0, 255, 255, 255]
        let png = try pngData(Data(pixels), width: 2, height: 2, resolution: 600, format: .rgb8, provenance: nil)
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 2 && image.height == 2)
        // Decoded, a pixel can have a fourth byte, for padding.
        let data = try #require(image.dataProvider?.data as Data?)
        let step = image.bitsPerPixel / 8
        let decoded = [(0, 0), (1, 0), (0, 1), (1, 1)].flatMap { x, y in
            [UInt8](data[(y * image.bytesPerRow + x * step)...].prefix(3))
        }
        #expect(decoded == pixels)
    }

    @Test func scanInformationGoesInWithoutChangingThePage() throws {
        let page = Data([10, 200, 30, 40])
        let provenance = ScanProvenance(model: "ScanSnap iX100", resolution: 300, software: "scansnip")
        let png = try pngData(page, width: 2, height: 2, resolution: 300, format: .gray8, provenance: provenance)
        #expect(try decoded(png).pixels == [10, 200, 30, 40])
        #expect(try decoded(png).dpi == 300)
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let tiff = properties?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        #expect(tiff?[kCGImagePropertyTIFFModel] as? String == "ScanSnap iX100")
        #expect(tiff?[kCGImagePropertyTIFFSoftware] as? String == "scansnip")
    }

    @Test func aPageThatCannotBeEncodedThrows() {
        #expect(throws: CocoaError.self) {  // a JPEG is not pixels
            try pngData(Data([1]), width: 1, height: 1, resolution: 300, format: .jpeg, provenance: nil)
        }
        #expect(throws: CocoaError.self) {  // fewer bytes than the size needs
            try pngData(Data([1, 2, 3]), width: 2, height: 2, resolution: 300, format: .gray8, provenance: nil)
        }
        #expect(throws: CocoaError.self) {
            try pngData(Data(), width: 0, height: 0, resolution: 300, format: .rgb8, provenance: nil)
        }
    }
}
