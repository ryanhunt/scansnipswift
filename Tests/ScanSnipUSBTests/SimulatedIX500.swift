import CoreGraphics
import Foundation
import ImageIO
import ScanSnipProtocol
import ScanSnipScanner
import UniformTypeIdentifiers
@testable import ScanSnipUSB

/// An in-memory iX500 on USB that keeps the rules seen on hardware and in ScanSnap Home's captures (2026-11-29
/// and 30): INQUIRY names it; hardware status byte 3 bit 7 is set while the feeder is empty; a feed with none
/// answers 3/80/03; a sheet gives a JPEG for each side whose frame header has the window's length, not the
/// sheet's; each side's reads answer 3/80/13 a few times before data, then come in whole 64 KiB reads, and the last
/// is CHECK CONDITION with end of medium and incorrect length, the information field the bytes that are not image
/// (all of them on reads after the end); READ of data type 0x80 gives the window's and the sheet's size; halt with
/// sheets left ejects the one the scanner had started to pick. With `setPicking` it picks as the iX1500 does instead.
actor SimulatedIX500: SCSIChannel {
    /// Each sheet's lines. Every sheet's sides are uniform grey `frontGray` and `backGray`, or noise when `noisy`
    /// (a JPEG that takes many reads).
    private var sheets: [Int]
    private let frontGray: UInt8
    private let backGray: UInt8
    private let noisy: Bool
    /// Data reads of each side that answer "not ready" before its data starts.
    private let readsBeforeData: Int
    /// Every CDB run, in order.
    private(set) var cdbs: [[UInt8]] = []
    /// The data of each SEND DIAGNOSTIC, MODE SELECT, SET WINDOW and SEND, in order.
    private(set) var dataOut: [[UInt8]] = []
    /// Sheets halt or discharge threw out unscanned.
    private(set) var ejected = 0
    /// Each sheet's JPEGs as a client should get them back (with the sheet's real height).
    private(set) var expectedJPEGs: [[FujitsuUSB.Side: [UInt8]]] = []
    private var pendingSense: [UInt8]?
    private var sideData: [FujitsuUSB.Side: [UInt8]] = [:]
    private var notReadyLeft: [FujitsuUSB.Side: Int] = [:]
    private var ended: Set<FujitsuUSB.Side> = []
    private var window = FujitsuUSB.DuplexJPEGWindow(resolution: 150)
    /// Answer the page size with 8 bytes, too short.
    var shortPageSize = false
    /// Answer every image read GOOD with no data, a scanner that never ends a side.
    var emptyReads = false

    /// Hardware status byte 4 (the Scan button) for the next status reads, one value each; 0 once used up.
    private var panelState: UInt8 = 0x80
    func setPanelState(_ state: UInt8) { panelState = state }
    private var unplugged = false
    func unplug() { unplugged = true }
    private var buttonReads: [UInt8] = []
    /// Each SET WINDOW's length, in 1/1200 in.
    private(set) var windowLengths: [Int] = []

    /// Status reads to answer before the failures start, and how many fail (thrown, as a timed-out transfer).
    private var statusReadsBeforeFailing: Int?
    private var statusFailuresLeft = 0

    func failStatusReads(afterReads: Int, count: Int) {
        statusReadsBeforeFailing = afterReads
        statusFailuresLeft = count
    }

    func pressButton(_ reads: [UInt8]) {
        buttonReads += reads
    }

    func addSheets(_ more: [Int]) {
        sheets += more
    }

    /// Sheets that arrive just after a status read finds the feeder empty: a sheet put in for the next press, while a
    /// client would still be waiting for another. That read answers empty; the next one finds them.
    private var sheetsAfterEmptyRead: [Int] = []

    func putInAfterAnEmptyRead(_ more: [Int]) {
        sheetsAfterEmptyRead += more
    }

    func setFaults(shortPageSize: Bool = false, emptyReads: Bool = false) {
        self.shortPageSize = shortPageSize
        self.emptyReads = emptyReads
    }
    private var lines = 0
    /// Picks the next sheet while reading one, as the iX1500 does (on an iPad 2026-12-06, on a Mac 2026-12-09): the
    /// picked sheet has left the feeder sensor, which reads empty once no other is left, and byte 2 bit 7 marks it
    /// when `showsPickedSheet`. The next feed scans it. Halt ejects it but drags the next sheet part-way in (byte 2
    /// still set, a jam on the panel); a load then does nothing, and discharge (OBJECT POSITION 0) after a load ejects
    /// that sheet and drags in the next (firmware AB00, 2026-12-09). Discharge without a load did nothing.
    var picksNextSheet = false
    var showsPickedSheet = true
    /// The first of `sheets` has been picked.
    private var pickedSheet = false
    /// The picked sheet was dragged in by an eject: stuck part-way, the user would have to open the cover.
    private(set) var jammed = false
    private var jammedSheetLoaded = false

    func setPicking(nextSheet: Bool, showsPickedSheet: Bool) {
        picksNextSheet = nextSheet
        self.showsPickedSheet = showsPickedSheet
    }

    /// INQUIRY's product name and revision: an iX1500 (firmware AB00) answers the iX500's sequence the same way.
    private let product: String
    private let revision: String

    init(sheets: [Int], frontGray: UInt8 = 200, backGray: UInt8 = 60, noisy: Bool = false, readsBeforeData: Int = 2,
         product: String = "ScanSnap iX500", revision: String = "0U00") {
        self.product = product
        self.revision = revision
        self.sheets = sheets
        self.noisy = noisy
        self.frontGray = frontGray
        self.backGray = backGray
        self.readsBeforeData = readsBeforeData
    }

    var opcodes: [UInt8] { cdbs.map { $0[0] } }
    /// Sheets still in the feeder, a picked one included.
    var sheetsLeft: Int { sheets.count }

    struct Tile: Sendable {
        var id, name, userID: String
        /// The tile's `scan_info` document entry as the panel reports it (`color_mode`, `paper_handling`,
        /// `resolution`); none when empty.
        var scanInfo: [String: String] = [:]
    }

    /// A touch panel (the iX1500's), answering `SETUP PROF INFO`; nil for a scanner without one.
    private(set) var panel: SimulatedPanel?

    func setPanel(_ panel: SimulatedPanel?) {
        self.panel = panel
    }

    /// Scan tapped (`01`) or held (`21`) on a tile: byte 4 for the next status reads (`pressButton`), and the tile the
    /// panel then names.
    func tap(_ tile: Tile, reads: [UInt8] = [0x01]) {
        var tapped = SimulatedPanel.tile(id: tile.id, name: tile.name, userID: tile.userID)
        if !tile.scanInfo.isEmpty { tapped["scan_info"] = [tile.scanInfo.merging(["doc_type": "document"]) { $1 }] }
        panel?.tapped = tapped
        pressButton(reads)
    }

    /// Another user, or this one, chosen on the panel: the scanner drops the tiles until that user's host writes them.
    func choose(hostID: String) {
        panel?.chosen = hostID
        panel?.profiles = []
    }

    func refusePanelCall(_ call: UInt16) { panel?.refusing.insert(call) }

    private var onPanelConnect: (@Sendable () async -> Void)?
    func whenConnecting(_ action: @escaping @Sendable () async -> Void) { onPanelConnect = action }

    /// Every panel call's code, in order.
    var panelCalls: [UInt16] { panel?.calls ?? [] }
    /// Every profile list written to the panel, as JSON.
    var panelWrites: [Data] { (panel?.writes ?? []).map { try! JSONSerialization.data(withJSONObject: $0) } }

    /// The first byte of each MODE SELECT page `2C`, in order.
    var panelModes: [UInt8] { dataOut.filter { $0.count > 6 && $0[4] == 0x2C }.map { $0[6] } }

    func run(_ cdb: [UInt8], output: [UInt8], inputLength: Int, timeout: Duration) async throws -> SCSIResult {
        if unplugged { throw ScannerError.connectionClosed("USB unplugged") }
        cdbs.append(cdb)
        switch cdb[0] {
        case 0x03:
            let sense = pendingSense ?? SimulatedUSBScanner.sense(key: 0)
            pendingSense = nil
            return good(Array(sense.prefix(inputLength)))
        case 0x12 where cdb[1] & 1 == 0:
            var data = [UInt8](repeating: 0x20, count: 0x60)
            // Vendor at 8 (8 bytes), product at 16 (16), revision at 32 (4), each padded with spaces.
            let padded = { (text: String, width: Int) in Array(text.utf8) + [UInt8](repeating: 0x20, count: width - text.utf8.count) }
            data.replaceSubrange(8..<36, with: padded("FUJITSU", 8) + padded(product, 16) + padded(revision, 4))
            return good(Array(data.prefix(inputLength)))
        case 0xC2:
            if let before = statusReadsBeforeFailing {
                if before == 0, statusFailuresLeft > 0 {
                    statusFailuresLeft -= 1
                    throw ScannerError.network("USB read of 32 bytes: Unable to send IO. (0xe00002d6)")
                }
                statusReadsBeforeFailing = max(0, before - 1)
            }
            var status = [UInt8](repeating: 0, count: 0x20)
            // A dragged sheet still covers the feeder sensor: the last one alone read `00 00 80 00`.
            status[3] = sheets.count == (pickedSheet && !jammed ? 1 : 0) ? 0x80 : 0
            if pickedSheet && showsPickedSheet { status[2] = 0x80 }
            if sheets.isEmpty { sheets += sheetsAfterEmptyRead; sheetsAfterEmptyRead = [] }
            status[4] = buttonReads.isEmpty ? 0 : buttonReads.removeFirst()
            status[5] = 1
            status[16] = panelState
            if inputLength >= 0x30 {
                status += [UInt8](repeating: 0, count: inputLength - status.count)
                if let panel { status.replaceSubrange(32..<40, with: panel.chosenHostIDBytes) }
            }
            return good(status)
        case 0x1D where panel != nil:
            dataOut.append(output)
            let count = panelCalls.count
            _ = panel?.send(output)
            if panelCalls.count > count, panelCalls.last == 0x0700 { await onPanelConnect?() }
            return good([])
        case 0x1C where panel?.pendingAnswer != nil:
            return good(Array((panel?.takeAnswer() ?? []).prefix(inputLength)))
        case 0x1D, 0x15, 0x2A:
            dataOut.append(output)
            return good([])
        case 0x24:
            dataOut.append(output)
            let resolution = Int(output[10]) << 8 | Int(output[11])
            let length = output[(8 + 0x12)..<(8 + 0x16)].reduce(0) { $0 << 8 | Int($1) }
            windowLengths.append(length)
            window = FujitsuUSB.DuplexJPEGWindow(resolution: resolution, longPage: length > 20000)
            return good([])
        case 0x31 where cdb[1] == 0x01 && jammed:
            jammedSheetLoaded = true
            return good([])
        case 0x31 where cdb[1] == 0x01:
            guard !sheets.isEmpty else { return check(SimulatedUSBScanner.sense(key: 3, code: 0x80, qualifier: 0x03)) }
            lines = sheets.removeFirst()
            pickedSheet = picksNextSheet && !sheets.isEmpty
            var expected: [FujitsuUSB.Side: [UInt8]] = [:]
            for side in FujitsuUSB.Side.allCases {
                let jpeg = Self.jpeg(width: window.widthPixels, height: lines, gray: side == .front ? frontGray : backGray,
                                     noisy: noisy)
                expected[side] = jpeg
                sideData[side] = FujitsuUSB.settingJPEGHeight(jpeg, to: window.maximumLines - 1)
                notReadyLeft[side] = readsBeforeData
            }
            expectedJPEGs.append(expected)
            ended = []
            return good([])
        case 0x31 where cdb[1] == 0x04:
            if picksNextSheet {
                if pickedSheet && !jammed { ejectPickedSheet() }
            } else if !sheets.isEmpty {
                sheets.removeFirst()
                ejected += 1
            }
            return good([])
        case 0x31 where cdb[1] == 0x00:
            if jammed && jammedSheetLoaded { ejectPickedSheet() }
            return good([])
        case 0x28 where cdb[2] == 0x80:
            let size = (shortPageSize ? [window.widthPixels, lines]
                : [window.widthPixels, window.maximumLines - 1, window.widthPixels, lines])
            return good(Array(size.flatMap { VENS.bigEndian(UInt32($0)) }.prefix(inputLength)))
        case 0x28:
            if emptyReads { return good([]) }
            let side = FujitsuUSB.Side(rawValue: cdb[5])!
            let filler = [UInt8](repeating: 0x55, count: inputLength)
            if ended.contains(side) {
                return check(SimulatedUSBScanner.sense(key: 0, endOfMedium: true, incorrectLength: true,
                                                       information: UInt32(inputLength)), data: filler)
            }
            if notReadyLeft[side, default: 0] > 0 {
                notReadyLeft[side, default: 0] -= 1
                return check(SimulatedUSBScanner.sense(key: 3, code: 0x80, qualifier: 0x13), data: filler)
            }
            let data = sideData[side] ?? []
            if data.count > inputLength {
                sideData[side] = Array(data.dropFirst(inputLength))
                return good(Array(data.prefix(inputLength)))
            }
            ended.insert(side)
            sideData[side] = []
            let missing = inputLength - data.count
            return check(SimulatedUSBScanner.sense(key: 0, endOfMedium: true, incorrectLength: true,
                                                   information: UInt32(missing)),
                         data: data + filler.prefix(missing))
        default:
            return good([])
        }
    }

    func close() async {}

    /// Ejects the picked sheet, dragging the next part-way in.
    private func ejectPickedSheet() {
        sheets.removeFirst()
        ejected += 1
        pickedSheet = !sheets.isEmpty
        jammed = pickedSheet
        jammedSheetLoaded = false
    }

    private func good(_ data: [UInt8]) -> SCSIResult {
        SCSIResult(data: data, status: SimulatedUSBScanner.status(FujitsuUSB.StatusPacket.good))
    }

    private func check(_ sense: [UInt8], data: [UInt8] = []) -> SCSIResult {
        pendingSense = sense
        return SCSIResult(data: data, status: SimulatedUSBScanner.status(FujitsuUSB.StatusPacket.checkCondition))
    }

    /// A real colour JPEG, `width` × `height`, every pixel the grey `gray` (or noise), encoded by ImageIO at full
    /// quality.
    static func jpeg(width: Int, height: Int, gray: UInt8, noisy: Bool = false) -> [UInt8] {
        var seed: UInt32 = UInt32(gray) | 1
        let pixels = (0..<(width * height * 3)).map { _ -> UInt8 in
            guard noisy else { return gray }
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return UInt8(seed >> 24)
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: width * 3,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return [UInt8](data as Data)
    }
}
