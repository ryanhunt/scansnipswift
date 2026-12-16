import Foundation

extension FujitsuUSB {
    /// Home 4.2.0's extended SET WINDOW for types 0x33 and 0x34 (SSDevCtl5110::MakeWindowDescriptor,
    /// SSDevCtlS500::DoSetWindowInfo). Also the iX2500 web API's two stream descriptors.
    /// Ordinary paper, colour, both sides. Not yet checked on hardware.
    package struct RicohWindow {
        package let resolution: Int

        package init(resolution: Int) {
            self.resolution = resolution == 600 ? 600 : 300
        }

        // SSDevCtlS2500::DoBatch, USB only. No profile ID. The iX1500 uses a shorter page.
        package func batchPage(start: Bool) -> [UInt8] {
            Window.modePage(0x2C, [start ? 4 : 5] + Array(repeating: 0, count: 17))
        }

        package static let selectFeeder: [UInt8] = [0xF1, 0, 0, 0, 1, 0, 0, 0, 0, 0]

        package var descriptors: [[UInt8]] {
            var front = [UInt8](repeating: 0, count: 96)
            let dpi = VENS.bigEndian(UInt16(resolution))
            front[2..<6] = (dpi + dpi)[...]
            let size: [UInt8] = [0, 0, 0x28, 0x80, 0, 0, 0x44, 0x10]
            front[14..<22] = size[...]
            front[25] = 5
            front[26] = 8
            front[32] = 0x82
            front[33] = 4
            front[64..<68] = [0xC1, 0x80, 0x01, 0x05]
            front[77] = 0xC0
            front[78..<86] = size[...]
            var back = front
            back[0] = 0x80
            return [front, back]
        }

        package var windowData: [UInt8] { [0, 0, 0, 0, 0, 0, 0, 96] + descriptors.flatMap { $0 } }

        // SSDevCtlS2500::DoScanModeSetting, ordinary feed. No counter clear.
        package var modePages: [[UInt8]] {
            [
                Window.modePage(0x3C, [0, 0x80, 0, 0xC0, 0, 0]),
                Window.modePage(0x38, [0xD0, 0, 0, 0x0C, 0, 0]),
                Window.modePage(0x35, [0, 0x81, 0, 0, 0, 0]),
                Window.modePage(0x3A, [0xC0, 0, 0, 0, 0x80, 0]),
                Window.modePage(0x2B, [0x80, 0xC0, resolution == 300 ? 0x90 : 0x80] + Array(repeating: 0, count: 13)),
            ]
        }

        package var gamma: [UInt8] {
            Array(Window.linearGamma.prefix(10)) + (0...255).map { UInt8((pow(Double($0) / 255, 1 / 1.8) * 255).rounded()) }
        }
    }
}
