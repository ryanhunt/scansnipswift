import ScanSnipProtocol
import ScanSnipScanner
@testable import ScanSnipUSB

/// An in-memory iX100 on USB that keeps the rules seen on hardware (2026-11-29): a sheet is loaded (status
/// byte 2 bit 7) a few polls after it is put in; a feed with no sheet answers 3/80/03; in ScanSnap Cloud mode
/// every feed answers 3/80/33 and the hardware status shows it (byte 16 bit 2), until MODE SELECT page `2C`
/// (`cloudWaitCanEnd` false keeps it on), and `2C` with 7 starts it again; image reads are whole lines, and the last one comes back full length with CHECK
/// CONDITION, end of medium and incorrect length, the information field giving the bytes that are padding;
/// samples are inverted, lines in the order fed; SET WINDOW's composition 2 gets one grey byte a pixel; the
/// limits INQUIRY (page `F0`) answers as the iX100's did.
actor SimulatedUSBScanner: SCSIChannel {
    /// Line counts of the sheets the user will put in, in order.
    private var sheets: [Int]
    /// Status reads between a sheet going in and it being loaded.
    private let pollsBeforeLoaded: Int
    private var pollsForCurrentSheet = 0
    var cloudMode = false
    var cloudWaitCanEnd = true
    /// The data of each SEND DIAGNOSTIC and MODE SELECT, in order.
    private(set) var dataOut: [[UInt8]] = []
    /// Transfers that fail before the scanner answers (it can miss the first after waking).
    private var failuresLeft: Int
    /// The first byte of each CDB run, in order.
    private(set) var opcodes: [UInt8] = []
    /// Each CDB run, in order.
    private(set) var commands: [[UInt8]] = []
    private var pendingSense: [UInt8]?
    private var pageData: [UInt8] = []
    private var width = 0
    /// The composition the last SET WINDOW asked for (5 colour, 2 grey).
    private(set) var composition: UInt8 = 5
    /// Each page's upright image as the test expects it back.
    private(set) var uprightPages: [[UInt8]] = []
    /// Hold the next hardware status poll until `releaseStatus()`, so a test can act while the client waits on it.
    private var holdStatus = false
    private var heldStatus: CheckedContinuation<Void, Never>?
    var isHoldingStatus: Bool { heldStatus != nil }
    /// Sheets the user has put in and not yet fed.
    var sheetsLeft: Int { sheets.count }

    init(sheets: [Int], pollsBeforeLoaded: Int = 2, failuresBeforeAnswering: Int = 0) {
        self.sheets = sheets
        self.pollsBeforeLoaded = pollsBeforeLoaded
        failuresLeft = failuresBeforeAnswering
    }

    /// Hardware status byte 4 (the Scan button) for the next status reads, one value each; 0 once used up.
    private var buttonReads: [UInt8] = []

    func pressButton(_ reads: [UInt8]) {
        buttonReads += reads
    }

    func setCloudMode(_ on: Bool, canEnd: Bool = true) {
        cloudMode = on
        cloudWaitCanEnd = canEnd
    }

    /// Sense left pending, as by a command an earlier session cut short; REQUEST SENSE returns it once.
    func setPendingSense(_ sense: [UInt8]) {
        pendingSense = sense
    }

    func holdNextStatus() {
        holdStatus = true
    }

    /// Answers a poll held by `holdNextStatus()`, with the sensor as it is now.
    func releaseStatus() {
        heldStatus?.resume()
        heldStatus = nil
    }

    /// Puts a sheet in that is already loaded: the next poll reads it ready.
    func loadSheet(lines: Int) {
        sheets.append(lines)
        pollsForCurrentSheet = pollsBeforeLoaded
    }

    func run(_ cdb: [UInt8], output: [UInt8], inputLength: Int, timeout: Duration) async throws -> SCSIResult {
        if failuresLeft > 0 {
            failuresLeft -= 1
            throw ScannerError.network("USB write: Unable to send IO.")
        }
        opcodes.append(cdb[0])
        commands.append(cdb)
        switch cdb[0] {
        case 0x03:
            let sense = pendingSense ?? Self.sense(key: 0)
            pendingSense = nil
            return good(Array(sense.prefix(inputLength)))
        case 0xC2:
            if holdStatus {
                holdStatus = false
                await withCheckedContinuation { heldStatus = $0 }
            }
            var status = [UInt8](repeating: 0, count: 0x20)
            if !sheets.isEmpty {
                pollsForCurrentSheet += 1
                if pollsForCurrentSheet > pollsBeforeLoaded { status[2] = 0x80 }
            }
            status[4] = buttonReads.isEmpty ? 0 : buttonReads.removeFirst()
            status[16] = cloudMode ? 0x84 : 0x80
            return good(status)
        case 0x1D:
            dataOut.append(output)
            return good([])
        case 0x1C where dataOut.last == FujitsuUSB.PageCount.request:
            return good(Array(Self.pageCountReply.prefix(inputLength)))
        case 0x15:
            dataOut.append(output)
            // Page 2C: 7 starts the wait again, the other values Home sends end it.
            if output.count > 6, output[4] == 0x2C {
                if output[6] == 7 { cloudMode = true } else if cloudWaitCanEnd { cloudMode = false }
            }
            return good([])
        case 0x24:
            // The descriptor's width in 1/1200 in, at 0x0E after the 8-byte header.
            let width1200 = Int(output[22]) << 24 | Int(output[23]) << 16 | Int(output[24]) << 8 | Int(output[25])
            let resolution = Int(output[10]) << 8 | Int(output[11])
            width = width1200 * resolution / 1200
            composition = output[8 + 0x19]
            return good([])
        case 0x31 where cdb[1] == 0x01:
            if cloudMode { return check(Self.sense(key: 3, code: 0x80, qualifier: 0x33)) }
            guard !sheets.isEmpty, pollsForCurrentSheet > pollsBeforeLoaded else {
                return check(Self.sense(key: 3, code: 0x80, qualifier: 0x03))
            }
            let lines = sheets.removeFirst()
            pollsForCurrentSheet = 0
            // Pixel i is (i % 251, i % 241, i % 239) in colour, i % 251 in grey. The scanner sends each sample
            // inverted.
            let upright: [UInt8] = composition == 2
                ? (0..<(width * lines)).map { UInt8($0 % 251) }
                : (0..<(width * lines)).flatMap { i in [UInt8(i % 251), UInt8(i % 241), UInt8(i % 239)] }
            uprightPages.append(upright)
            pageData = upright.map { 255 - $0 }
            return good([])
        case 0x12 where cdb[1] & 1 != 0 && cdb[2] == 0xF0:
            return good(Array(Self.limitsPage.prefix(inputLength)))
        case 0x28 where cdb[2] == 0x80:
            return good(VENS.bigEndian(UInt32(width)) + VENS.bigEndian(UInt32(14 * 150)) + [UInt8](repeating: 0, count: 24))
        case 0x28:
            if pageData.count > inputLength {
                let chunk = Array(pageData.prefix(inputLength))
                pageData.removeFirst(inputLength)
                return good(chunk)
            }
            let missing = inputLength - pageData.count
            let chunk = pageData + [UInt8](repeating: 0, count: missing)
            pageData = []
            return check(Self.sense(key: 0, endOfMedium: true, incorrectLength: true, information: UInt32(missing)), data: chunk)
        default:
            return good([])
        }
    }

    func close() async {}

    /// `READ COUNT`'s answer as the iX500 gave it to ScanSnap Home (capture, 2026-12-03): 3419 (`0x0D5B`) as a
    /// little-endian u32, then twice as a 24-bit count, then six bytes left from an earlier reply ("JITSU ").
    static let pageCountReply: [UInt8] = [0x5B, 0x0D, 0x00, 0x00, 0x5B, 0x0D, 0x00, 0x5B, 0x0D, 0x00] + Array("JITSU ".utf8)

    /// The iX100's page `F0` up to its paper-handling byte (from ScanSnap Home's capture, 2026-11-29), then
    /// zeros to 0x90 bytes: 600 dpi basic and maximum, 50 minimum, standard bits `ff fc`, 5184 × 21153 at most,
    /// compositions `8f`, paper handling `82`.
    static let limitsPage: [UInt8] = {
        let head: [UInt8] = [0x06, 0xF0, 0x02, 0x00, 0x8B, 0x02, 0x58, 0x02, 0x58, 0x11, 0x02, 0x58, 0x02, 0x58, 0x00,
                             0x32, 0x00, 0x32, 0xFF, 0xFC, 0x00, 0x00, 0x14, 0x40, 0x00, 0x00, 0x52, 0xA1, 0x8F, 0x00,
                             0x00, 0x00, 0x82]
        return head + [UInt8](repeating: 0, count: 0x90 - head.count)
    }()

    private func good(_ data: [UInt8]) -> SCSIResult {
        SCSIResult(data: data, status: Self.status(FujitsuUSB.StatusPacket.good))
    }

    private func check(_ sense: [UInt8], data: [UInt8] = []) -> SCSIResult {
        pendingSense = sense
        return SCSIResult(data: data, status: Self.status(FujitsuUSB.StatusPacket.checkCondition))
    }

    static func status(_ scsiStatus: UInt8) -> FujitsuUSB.StatusPacket {
        var bytes = [0x53] + [UInt8](repeating: 0, count: 12)
        bytes[9] = scsiStatus
        return FujitsuUSB.StatusPacket(bytes)!
    }

    /// 18 bytes of fixed-format sense.
    static func sense(key: UInt8, code: UInt8 = 0, qualifier: UInt8 = 0, endOfMedium: Bool = false,
                      incorrectLength: Bool = false, information: UInt32 = 0) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 18)
        bytes[0] = 0x70
        bytes[2] = key | (endOfMedium ? 0x40 : 0) | (incorrectLength ? 0x20 : 0)
        bytes.replaceSubrange(3..<7, with: VENS.bigEndian(information))
        bytes[7] = 10
        bytes[12] = code
        bytes[13] = qualifier
        return bytes
    }
}
