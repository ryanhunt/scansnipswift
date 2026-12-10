import Foundation
import ScanSnipProtocol
import ScanSnipScanner
@testable import ScanSnipUSB

/// An in-memory S1500 (or S510) on USB, built from the S1500 command transcripts in holgerkrupp/Scan (commit f3ea75a)
/// and SANE's facts, not from a scanner of ours: a 12-byte hardware status, byte 3 bit 7 set while the feeder is empty;
/// a feed with none answers 3/80/03; TEST UNIT READY answers "not ready" once after each feed; READ of data type 0x80
/// gives a side's width and lines; each side's samples come inverted, in the colour layout the window asked for, and
/// a side that ends early (automatic page length) ends with end of medium and incorrect length.
actor SimulatedS1500: SCSIChannel {
    /// Each sheet: the lines its pixel size reports, and the lines it really has (fewer when it ends early).
    struct Sheet: Sendable {
        var lines: Int
        var realLines: Int
        init(_ lines: Int, realLines: Int? = nil) {
            self.lines = lines
            self.realLines = realLines ?? lines
        }
    }

    private var sheets: [Sheet]
    private let product: String
    /// The colour layouts (window bytes 0x2A and 0x2B) SET WINDOW accepts; others are refused (5/26/00).
    private let acceptedOrders: Set<[UInt8]>
    /// Refuses MODE SELECT page `3A`, as the S510M did.
    private let refusesBufferingPage: Bool
    /// Each front pixel, and each back pixel, as R, G, B (before the scanner inverts it).
    static let frontRGB: [UInt8] = [10, 20, 30]
    static let backRGB: [UInt8] = [200, 100, 50]

    private(set) var cdbs: [[UInt8]] = []
    /// The data of each MODE SELECT, SET WINDOW and SEND, in order (refused ones too).
    private(set) var dataOut: [[UInt8]] = []
    private(set) var statusLengths: [Int] = []
    private var pendingSense: [UInt8]?
    private var notReadyAfterFeed = false
    private var windowWidth = 0
    private var composition = FujitsuUSB.Composition.color
    private var order: [UInt8] = [1, 0]
    private var sheet: Sheet?
    private var sideData: [FujitsuUSB.Side: [UInt8]] = [:]
    /// Hardware status byte 4 (the Scan button) for the next status reads, one value each; 0 once used up.
    private var buttonReads: [UInt8] = []

    func pressButton(_ reads: [UInt8]) {
        buttonReads += reads
    }

    init(sheets: [Sheet], product: String = "ScanSnap S1500", acceptedOrders: Set<[UInt8]> = [[1, 0]],
         refusesBufferingPage: Bool = false) {
        self.sheets = sheets
        self.product = product
        self.acceptedOrders = acceptedOrders
        self.refusesBufferingPage = refusesBufferingPage
    }

    var opcodes: [UInt8] { cdbs.map { $0[0] } }
    /// The data of each SET WINDOW, in order.
    var windows: [[UInt8]] { dataOut.filter { $0.count >= 72 && $0[7] == 64 } }

    func run(_ cdb: [UInt8], output: [UInt8], inputLength: Int, timeout: Duration) async throws -> SCSIResult {
        cdbs.append(cdb)
        switch cdb[0] {
        case 0x03:
            let sense = pendingSense ?? SimulatedUSBScanner.sense(key: 0)
            pendingSense = nil
            return good(Array(sense.prefix(inputLength)))
        case 0x00:
            if notReadyAfterFeed {
                notReadyAfterFeed = false
                return check(SimulatedUSBScanner.sense(key: 2, code: 0x04, qualifier: 0x01))
            }
            return good([])
        case 0x12:
            var data = [UInt8](repeating: 0x20, count: 0x60)
            let padded = { (text: String, width: Int) in Array(text.utf8) + [UInt8](repeating: 0x20, count: width - text.utf8.count) }
            data.replaceSubrange(8..<36, with: padded("FUJITSU", 8) + padded(product, 16) + padded("0M00", 4))
            return good(Array(data.prefix(inputLength)))
        case 0xC2:
            statusLengths.append(inputLength)
            var status = [UInt8](repeating: 0, count: 12)
            status[3] = sheets.isEmpty ? 0x80 : 0
            status[4] = buttonReads.isEmpty ? 0 : buttonReads.removeFirst()
            return good(Array(status.prefix(inputLength)))
        case 0x15:
            dataOut.append(output)
            if refusesBufferingPage, output[4] == 0x3A {
                return check(SimulatedUSBScanner.sense(key: 5, code: 0x26, qualifier: 0))
            }
            return good([])
        case 0x24:
            dataOut.append(output)
            let descriptor = Array(output[8..<72])
            composition = descriptor[0x19] == 2 ? .gray : .color
            if composition == .color {
                let asked = [descriptor[0x2A], descriptor[0x2B]]
                guard acceptedOrders.contains(asked) else {
                    return check(SimulatedUSBScanner.sense(key: 5, code: 0x26, qualifier: 0))
                }
                order = asked
            }
            let resolution = Int(descriptor[2]) << 8 | Int(descriptor[3])
            let width1200 = descriptor[0x0E..<0x12].reduce(0) { $0 << 8 | Int($1) }
            windowWidth = width1200 * resolution / 1200
            return good([])
        case 0x2A:
            dataOut.append(output)
            return good([])
        case 0x31 where cdb[1] == 0x01:
            guard !sheets.isEmpty else { return check(SimulatedUSBScanner.sense(key: 3, code: 0x80, qualifier: 0x03)) }
            let fed = sheets.removeFirst()
            sheet = fed
            notReadyAfterFeed = true
            for side in FujitsuUSB.Side.allCases {
                sideData[side] = samples(side == .front ? Self.frontRGB : Self.backRGB, lines: fed.realLines)
            }
            return good([])
        case 0x28 where cdb[2] == 0x80:
            let size = [windowWidth, sheet?.lines ?? 0]
            return good(Array(size.flatMap { VENS.bigEndian(UInt32($0)) }.prefix(inputLength)))
        case 0x28:
            let side = FujitsuUSB.Side(rawValue: cdb[5])!
            let data = sideData[side] ?? []
            if data.count >= inputLength {
                sideData[side] = Array(data.dropFirst(inputLength))
                return good(Array(data.prefix(inputLength)))
            }
            sideData[side] = []
            let missing = inputLength - data.count
            return check(SimulatedUSBScanner.sense(key: 0, endOfMedium: true, incorrectLength: true,
                                                   information: UInt32(missing)),
                         data: data + [UInt8](repeating: 0x55, count: missing))
        default:
            return good([])
        }
    }

    func close() async {}

    /// `lines` lines of the window's width, every pixel `rgb` (or its grey), inverted, in the accepted layout.
    private func samples(_ rgb: [UInt8], lines: Int) -> [UInt8] {
        let inverted = rgb.map { 255 - $0 }
        guard composition == .color else {
            // Split up: as one expression it timed out the type checker on CI.
            let red: Int = Int(rgb[0]) * 299
            let green: Int = Int(rgb[1]) * 587
            let blue: Int = Int(rgb[2]) * 114
            let gray = UInt8((red + green + blue) / 1000)
            return [UInt8](repeating: 255 - gray, count: windowWidth * lines)
        }
        var line: [UInt8]
        switch order {
        case [1, 5]: line = (0..<windowWidth).flatMap { _ in inverted.reversed() }
        case [0, 0]: line = inverted.flatMap { [UInt8](repeating: $0, count: windowWidth) }
        default: line = (0..<windowWidth).flatMap { _ in inverted }
        }
        return (0..<lines).flatMap { _ in line }
    }

    private func good(_ data: [UInt8]) -> SCSIResult {
        SCSIResult(data: data, status: SimulatedUSBScanner.status(FujitsuUSB.StatusPacket.good))
    }

    private func check(_ sense: [UInt8], data: [UInt8] = []) -> SCSIResult {
        pendingSense = sense
        return SCSIResult(data: data, status: SimulatedUSBScanner.status(FujitsuUSB.StatusPacket.checkCondition))
    }
}
