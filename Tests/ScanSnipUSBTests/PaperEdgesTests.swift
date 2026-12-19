import Testing
@testable import ScanSnipUSB

/// Finding white paper on the iX1500's light grey backing, made-up pages: backing 237 (0.93), paper 250 with dark
/// print, at 100 dpi so the runs (0.1 in) and the 1 in minimum are 10 and 100 columns.
struct PaperEdgesTests {
    /// A page `width` wide with paper from `left` to `right` (inclusive) and a line of print every 7th line.
    private func page(width: Int = 400, height: Int = 300, left: Int, right: Int, paper: UInt8 = 250,
                      backing: UInt8 = 237) -> [UInt8] {
        var gray = [UInt8](repeating: backing, count: width * height)
        for y in 0..<height {
            for x in left...right { gray[y * width + x] = (y % 7 == 0 && x % 3 == 0) ? 20 : paper }
        }
        return gray
    }

    @Test func findsThePaperAndWidensBy1Percent() {
        let gray = page(left: 60, right: 300)
        // One column wider each side (100 dpi / 100).
        #expect(PaperEdges.columns(gray: gray, width: 400, height: 300, resolution: 100) == 59...301)
    }

    @Test func keepsTheWholeWidthWhenUnsure() {
        // Paper no brighter than the backing.
        #expect(PaperEdges.columns(gray: page(left: 60, right: 300, paper: 240), width: 400, height: 300,
                                   resolution: 100) == nil)
        // Paper to the left side: no backing there.
        #expect(PaperEdges.columns(gray: page(left: 0, right: 300), width: 400, height: 300, resolution: 100) == nil)
        // Under 1 in of paper.
        #expect(PaperEdges.columns(gray: page(left: 150, right: 220), width: 400, height: 300, resolution: 100) == nil)
    }

    /// A dark mark on the backing narrower than 0.1 in, or a bright speck, is not the paper's edge.
    @Test func ignoresNarrowSpecksOnTheBacking() {
        var gray = page(left: 60, right: 300)
        for y in 0..<300 { for x in 40..<45 { gray[y * 400 + x] = 255 } }
        #expect(PaperEdges.columns(gray: gray, width: 400, height: 300, resolution: 100) == 59...301)
    }

    @Test func cropsLineByLine() {
        let gray: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        #expect(PaperEdges.cropped(gray: gray, width: 4, columns: 1...2) == [2, 3, 6, 7])
    }
}
