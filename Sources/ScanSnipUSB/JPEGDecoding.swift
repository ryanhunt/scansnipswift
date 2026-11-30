import CoreGraphics
import Foundation
import ImageIO

/// Turns the iX500's JPEG pages into grey pixels with Apple's ImageIO, for grey and black-and-white pages.
enum JPEGDecoding {
    /// 8-bit grey, `width` × `height` bytes (0 black, 255 white), or nil if the data does not decode to that size.
    static func gray(_ jpeg: [UInt8], width: Int, height: Int) -> [UInt8]? {
        guard let source = CGImageSourceCreateWithData(Data(jpeg) as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == width, image.height == height else { return nil }
        var pixels = [UInt8](repeating: 255, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }
}
