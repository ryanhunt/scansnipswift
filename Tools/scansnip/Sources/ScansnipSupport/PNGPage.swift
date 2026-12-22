import CoreGraphics
import Foundation
import ImageIO
import ScanSnipMetadata
import ScanSnipUSB
import UniformTypeIdentifiers

/// Raw USB pixels as a PNG file's bytes (colour, grey, or 1-bit black and white), with `provenance` in it when given.
/// Encoded in memory, so a page that cannot be encoded leaves no file behind.
public func pngData(_ pixels: Data, width: Int, height: Int, resolution: Int, format: USBScanner.PixelFormat,
                    provenance: ScanProvenance?) throws -> Data {
    let (bitsPerPixel, space): (Int, CGColorSpace) = switch format {
    case .rgb8: (24, CGColorSpaceCreateDeviceRGB())
    case .gray8: (8, CGColorSpaceCreateDeviceGray())
    case .blackAndWhite1: (1, CGColorSpaceCreateDeviceGray())
    case .jpeg: throw CocoaError(.fileWriteUnknown)
    }
    // In the page 1 is black; in a 1-bit grey PNG 1 is white. The PNG encoder writes the raw bits and ignores a
    // decode array (checked 2026-11-29: a page saved with decode [1, 0] came out inverted), so flip the bits.
    let data = format == .blackAndWhite1 ? Data(pixels.map { ~$0 }) : pixels
    let encoded = NSMutableData()
    guard width > 0, height > 0, data.count >= format.bytesPerLine(width: width) * height,
          let provider = CGDataProvider(data: data as CFData),
          let image = CGImage(width: width, height: height, bitsPerComponent: bitsPerPixel == 24 ? 8 : bitsPerPixel,
                              bitsPerPixel: bitsPerPixel, bytesPerRow: format.bytesPerLine(width: width),
                              space: space, bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil,
                              shouldInterpolate: false, intent: .defaultIntent),
          let destination = CGImageDestinationCreateWithData(encoded, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    let dpi = Double(resolution)
    let properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
    if let provenance {
        provenance.addImage(image, to: destination, properties: properties)
    } else {
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    }
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return encoded as Data
}
