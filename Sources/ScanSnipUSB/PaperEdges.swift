/// The paper's left and right edges in a scan that has the whole window's width, the scanner's backing beside the
/// paper: for black and white made on the device, which loses the edge once thresholded (the backing is a light grey,
/// about 0.93, that turns white). The iX1500 over USB at 600 dpi cuts only the length (2026-12-12).
///
/// Each column's 90th-percentile brightness over a sample of lines: paper has white in it, brighter than the backing,
/// while the backing's columns are all alike. The backing's level comes from the outermost columns. Paper starts
/// where a run of columns at least `resolution / 10` wide (0.1 in) is brighter than it by `margin`. Nil when that is
/// not clear (no backing at the sides, the backing uneven, paper as dark as the backing, or under 1 in found): keep
/// the whole width rather than risk cutting print.
///
/// Measured on the iX1500 over USB at 600 dpi (2026-12-13, a white sheet about 104 mm wide): the backing's columns
/// 219 to 226 (varying by up to 4 across the outer 1%), white paper 247 to 253, and a shadow of about 190 to 200 at
/// the paper's edges; both sides found the same width to a pixel.
public enum PaperEdges {
    /// The columns the paper covers, widened by 1/100 in each side; nil to keep the whole width.
    public static func columns(gray: [UInt8], width: Int, height: Int, resolution: Int,
                               margin: Int = 8) -> ClosedRange<Int>? {
        guard width > 0, height > 0, gray.count >= width * height, resolution > 0 else { return nil }
        let level = percentileLevels(gray: gray, width: width, height: height)
        let outer = max(8, width / 100)
        guard width > outer * 4 else { return nil }
        let leftOuter = level[0..<outer], rightOuter = level[(width - outer)..<width]
        // Uneven outer columns: paper reaching the side, or something on the backing.
        func even(_ slice: ArraySlice<Int>) -> Bool { (slice.max()! - slice.min()!) <= margin }
        guard even(leftOuter), even(rightOuter) else { return nil }
        let backing = max(leftOuter.max()!, rightOuter.max()!)
        let paper = level.map { $0 >= backing + margin }
        let run = max(1, resolution / 10)
        func paperRun(at x: Int, step: Int) -> Bool {
            (0..<run).allSatisfy { i in let c = x + i * step; return c >= 0 && c < width && paper[c] }
        }
        guard let left = (outer..<width).first(where: { paperRun(at: $0, step: 1) }),
              let right = (0..<(width - outer)).reversed().first(where: { paperRun(at: $0, step: -1) }),
              right - left + 1 >= resolution else { return nil }
        let widen = max(1, resolution / 100)
        return max(0, left - widen)...min(width - 1, right + widen)
    }

    /// The 90th-percentile brightness of each column over about 400 lines, leaving out 2% at the top and bottom.
    static func percentileLevels(gray: [UInt8], width: Int, height: Int) -> [Int] {
        let skip = height / 50
        let lines = Array(stride(from: skip, to: max(skip + 1, height - skip), by: max(1, (height - 2 * skip) / 400)))
            .filter { $0 < height }
        var histogram = [UInt32](repeating: 0, count: width * 256)
        for line in lines {
            let base = line * width
            for x in 0..<width { histogram[x * 256 + Int(gray[base + x])] += 1 }
        }
        let rank = UInt32(max(1, lines.count * 9 / 10))
        return (0..<width).map { x in
            var seen: UInt32 = 0
            for value in 0..<256 {
                seen += histogram[x * 256 + value]
                if seen >= rank { return value }
            }
            return 255
        }
    }

    /// `gray` cut to `columns`, line by line.
    public static func cropped(gray: [UInt8], width: Int, columns: ClosedRange<Int>) -> [UInt8] {
        let lines = gray.count / width
        var out = [UInt8]()
        out.reserveCapacity(columns.count * lines)
        for line in 0..<lines { out += gray[(line * width + columns.lowerBound)...(line * width + columns.upperBound)] }
        return out
    }
}
