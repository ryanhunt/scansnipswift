import Foundation
import ScanSnipProtocol
import ScanSnipScanner

/// An in-memory iX100 that behaves as the real one did on 2026-11-27: a greeting on every connection,
/// control commands only after registering, mobile registration with the factory password, a new sheet
/// touching the slot for a few reads before it is loaded, blank sheets (an empty sheet image) read back with no image, and a
/// release mid-job leaving it busy until reset. A sheet fed before it is loaded scans nothing here; the real
/// iX100's read then did not answer within 15 s.
///
/// With `model` "ScanSnap iX500" and `duplexSheets` it follows ScanSnack's iX500 notes instead (not checked
/// against hardware): the feeder sensor is hardware status byte 3 bit 7, each sheet gives a front (image index
/// 2n) and a back (2n + 1) in one read each, ending with CHECK CONDITION and end of medium, and `D6` is answered
/// only on another connection, once the one that started the job is closed.
///
/// In an app's tests: find it with `ScannerDiscovery.find(using: scanner.transport, ...)` and give that transport
/// and the scanner found to a `WiFiScanner`. Load sheets (`loadSheet`, or `setModel("ScanSnap iX500")` and
/// `setDuplexSheets`), stand by, then `pressScanButton(held:)`; `events`, `heartbeats` and `registeredMAC` say what
/// the client did (`registeredMAC` is nil again after a release). Its wire behaviour follows the protocol notes and
/// the hardware runs named in them, not every firmware.
public actor SimulatedScanner {
    /// What the client did, in order: "register", "status", "release", SCSI opcodes as "D8", "D4(128)",
    /// "28#0" (read page 0) and so on. Hardware-status polls are counted, not listed.
    public private(set) var events: [String] = []
    private(set) var statusPolls = 0
    private(set) var scanConnections = 0
    /// Scan connections opened while another was still open (the real scanners serve one at a time).
    private(set) var overlappingScanConnections = 0
    private var openScanStreams: [SimulatedStream] = []
    private(set) var datagramSockets = 0
    public private(set) var heartbeats = 0
    public private(set) var registeredMAC: [UInt8]?
    /// The holder's address and hold status, as the discovery reply gives them (status 3 for a mobile registration).
    private var holderIP: [UInt8] = [0, 0, 0, 0]
    private var holderStatus: UInt8 = 3
    /// The notification port the last accepted registration named.
    public private(set) var notificationPort: UInt16?
    /// Notice listeners the client has bound, by port.
    private var noticeListeners: [UInt16: SimulatedNoticeListener] = [:]
    private var nextEphemeralPort: UInt16 = 61000
    /// Every UDP port a client has bound for notices, in the order bound (port 0 as the free port it was given).
    public private(set) var boundNoticePorts: [UInt16] = []
    private var noticeCounter: UInt8 = 0
    public private(set) var jobOpen = false
    /// Set by a release while a job is open: every later registration gets -4, as on the real iX100.
    private(set) var stuck = false

    var model = "ScanSnap iX100"
    /// The automatic power-off bytes `E6` reads and writes: the iX500's 4-hour default as seen (2026-12-03); the iX100
    /// answered zeros.
    private(set) var powerOff: [UInt8] = [0x10, 0x1E, 0, 0]
    var batteryPercent: UInt8 = 0x64
    var pagesScanned: UInt32 = 206
    var serial = "A0XX012345"
    var password = "2345"
    /// The host table: a paired-host registration (reserve mode 0) is accepted only with one of these IDs (else
    /// -7), and then shows in discovery with hold status 4.
    var pairedHostIDs: [[UInt8]] = []
    /// Does not answer discovery (switched off, or not at this address).
    var silent = false
    private var macAddress: [UInt8] = [0x02, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE]
    private var ipAddress: [UInt8] = [192, 0, 2, 20]
    /// Sheets the user will put in, one after another.
    var sheets: [[UInt8]] = []
    /// Slips fed beside a sheet, by the sheet's position in `sheets`: the feed takes both, and the scanner holds
    /// the slip as the job's next image. After the read the status still reads loaded, `E0` starts the held image
    /// with no wait, and `D6` drops it (as on the iX100, 2026-12-01).
    var slipsBeside: [Int: [UInt8]] = [:]
    private var sheetsTaken = 0
    private var heldImage: [UInt8]?
    /// The image index the next read must ask for, counting from 0 in each job.
    private var nextImageIndex = 0
    /// Reads that asked for an image index other than the job's next one.
    private(set) var wrongImageIndexReads = 0
    /// An iX500's sheets, front and back.
    var duplexSheets: [(front: [UInt8], back: [UInt8])] = []
    private var duplexImages: (front: [UInt8], back: [UInt8]) = ([], [])
    /// Held, not just identified: a freed connection's address can be reused by the next one.
    private var jobConnection: SimulatedStream?
    /// Every `D6` the scanner did not answer because it came on the job's own connection.
    private(set) var unansweredEndJobs = 0
    /// The image indexes of the reads, in order, "F0" for the front of index 0, "B1" for the back of index 1.
    private(set) var duplexReads: [String] = []
    /// What the iX500 answers to the image information read after each sheet (0x20 bytes); zeros when nil.
    var duplexImageInfo: [UInt8]?
    private var isIX500: Bool { model == "ScanSnap iX500" }
    /// How many of the last `duplexSheets` the iX500 has already picked: they have left its feeder sensor, which
    /// reads empty once only those are left, though a feed still scans them (iX500 over Wi-Fi, 2026-12-04).
    var sheetsPickedAhead = 0
    private var picksAfterStatus = false

    /// The feeder sensor clears between the first status after a sheet and the next command.
    func pickRemainingAfterStatus() {
        picksAfterStatus = true
    }
    /// The iX500's next feed answers 3/80/01 (a jam).
    var jamOnFeed = false
    /// Hardware status byte 4 on the iX500: `01` after a press of the Scan button, `21` after a hold.
    var buttonByte: UInt8 = 0
    /// The last `D4` data the client sent.
    public private(set) var lastParameters: [UInt8] = []

    public func setButtonByte(_ byte: UInt8) {
        buttonByte = byte
    }

    public func setJamOnFeed(_ jam: Bool) {
        jamOnFeed = jam
    }
    /// Close the scan connection instead of answering this page's read.
    var failReadOfPage: Int?
    /// Answer reads only after this many later commands have arrived (a late reply, as on hardware).
    var lateReads = false
    /// Close the status request's connection without answering (a failure right after registering).
    var dropStatus = false
    /// Answer end-of-job with CHECK CONDITION, as if the job could not be ended.
    var failEndJob = false
    /// Close each datagram socket from the scanner's side after this many heartbeats on it.
    var closeSocketsAfterHeartbeats: Int?
    /// The settings file the Wi-Fi setup read (control command 0x40, opcode 2) returns.
    var setupSettings = "[system]\nScannerName=test\nWifiMode=0\n[conn]\nPwdMode=0\n"
    /// Answer 0x40 in the USB busy reply's shape (`01`, then zeros), which has not been seen over Wi-Fi.
    var busyWiFiTool = false
    private var lateReply: (() -> Void)?
    /// Hold the next iX100 hardware status poll until `releaseStatus()`, so a test can act while the client
    /// waits on it.
    private var holdStatus = false
    private var heldStatus: (() -> Void)?
    var isHoldingStatus: Bool { heldStatus != nil }

    /// Reads left while the next sheet touches the slot but is not loaded yet.
    private var touchingReads = 3
    private var currentImage: [UInt8] = []
    /// What is left of the current image to send, as the iX100 splits pages larger than one read.
    private var pendingImage: [UInt8] = []
    private var continuing = false
    private var lastSense = [UInt8](repeating: 0, count: 18)

    public init(sheets: [[UInt8]] = []) {
        self.sheets = sheets
    }

    public func setModel(_ model: String) {
        self.model = model
    }

    public func setDuplexSheets(_ sheets: [(front: [UInt8], back: [UInt8])]) {
        duplexSheets = sheets
    }

    func setDuplexImageInfo(_ info: [UInt8]?) {
        duplexImageInfo = info
    }

    func setSheetsPickedAhead(_ count: Int) {
        sheetsPickedAhead = count
    }

    public func setSerial(_ serial: String) {
        self.serial = serial
    }

    /// Its Wi-Fi MAC address, which `ScannerIdentity` holds. Give each of several scanners its own.
    public func setMACAddress(_ mac: [UInt8]) {
        macAddress = mac
    }

    /// The IPv4 address it announces and sends notices from. Give each of several scanners its own.
    public func setIPAddress(_ ip: [UInt8]) {
        ipAddress = ip
    }

    /// Answers no discovery probe, as when it is off or on another network.
    public func setSilent(_ silent: Bool) {
        self.silent = silent
    }

    func setFailReadOfPage(_ page: Int?) {
        failReadOfPage = page
    }

    func setLateReads(_ late: Bool) {
        lateReads = late
    }

    /// Answers a read held back by `lateReads` now.
    func releaseLateReply() {
        if let late = lateReply {
            lateReply = nil
            late()
        }
    }

    func holdNextStatus() {
        holdStatus = true
    }

    /// Answers a poll held by `holdNextStatus()`, with the sensor as it is now.
    func releaseStatus() {
        if let held = heldStatus {
            heldStatus = nil
            held()
        }
    }

    func setSlipBeside(sheet: Int, _ image: [UInt8]) {
        slipsBeside[sheet] = image
    }

    /// Puts a sheet in that is already loaded: the next poll reads it ready.
    public func loadSheet(_ image: [UInt8]) {
        sheets.append(image)
        touchingReads = 0
    }

    public func setBattery(_ percent: UInt8) {
        batteryPercent = percent
    }

    func setDropStatus(_ drop: Bool) {
        dropStatus = drop
    }

    func setHeldOverUSB(_ held: Bool) { heldOverUSB = held }

    func setPairedHostIDs(_ ids: [[UInt8]]) { pairedHostIDs = ids }

    func setBusyWiFiTool(_ busy: Bool) {
        busyWiFiTool = busy
    }

    func setFailEndJob(_ fail: Bool) {
        failEndJob = fail
    }

    func setCloseSocketsAfterHeartbeats(_ count: Int?) {
        closeSocketsAfterHeartbeats = count
    }

    func openedDatagramSocket() {
        datagramSockets += 1
    }

    // MARK: Connections

    func accept(_ stream: SimulatedStream) {
        if stream.port == VENS.scanPort {
            scanConnections += 1
            openScanStreams.removeAll { $0.isClosed }
            if !openScanStreams.isEmpty { overlappingScanConnections += 1 }
            openScanStreams.append(stream)
        }
        stream.inbound.append(VENS.bigEndian(UInt32(16)) + VENS.magic + [UInt8](repeating: 0, count: 8))
    }

    func handle(_ frame: [UInt8], from stream: SimulatedStream) {
        let command = UInt32(frame[8]) << 24 | UInt32(frame[9]) << 16 | UInt32(frame[10]) << 8 | UInt32(frame[11])
        let mac = Array(frame[16..<22])
        if stream.port == VENS.controlPort {
            control(command, mac: mac, body: Array(frame[32...]), stream: stream)
        } else if mac != registeredMAC {
            stream.closeFromScanner()
        } else {
            scsi(frame, stream: stream)
        }
    }

    private func control(_ command: UInt32, mac: [UInt8], body: [UInt8], stream: SimulatedStream) {
        switch command {
        case VENS.ControlCommand.register.rawValue:
            events.append("register")
            let reserveMode = body.count >= 8 ? body[7] : 0
            let expected = (try? VENS.encodedPassword(password)) ?? []
            let status: Int32
            // A mobile registration takes the scanner from a paired host (iX500, 2026-12-01).
            let takesFromPairedHost = reserveMode == 1 && holderStatus == 4
            if stuck || (registeredMAC != nil && registeredMAC != mac && !takesFromPairedHost) {
                status = -4
            } else if reserveMode == 0, !pairedHostIDs.contains(Array(body[76..<84])) {
                status = pairedHostIDs.isEmpty ? -6 : -7
            } else if reserveMode > 1 {
                status = -6
            } else if Array(body[20..<(20 + expected.count)]) != expected || body[20 + expected.count] != 0 {
                status = -3
            } else {
                registeredMAC = mac
                holderIP = Array(body[12..<16])
                holderStatus = reserveMode == 0 ? 4 : 3
                notificationPort = UInt16(body[18]) << 8 | UInt16(body[19])
                status = 0
            }
            stream.inbound.append(VENS.bigEndian(UInt32(20)) + VENS.magic + VENS.bigEndian(status)
                                  + [0, 6, 0, 0, 0, 0, 0, 0])
        case _ where mac != registeredMAC:
            if command == VENS.ControlCommand.release.rawValue { events.append("release, not the holder") }
            stream.closeFromScanner()
        case VENS.ControlCommand.release.rawValue:
            events.append("release")
            if jobOpen { stuck = true }
            registeredMAC = nil
            holderIP = [0, 0, 0, 0]
            stream.inbound.append(VENS.bigEndian(UInt32(16)) + VENS.magic + [UInt8](repeating: 0, count: 8))
        case VENS.ControlCommand.status.rawValue:
            events.append("status")
            if dropStatus { return stream.closeFromScanner() }
            stream.inbound.append(VENS.bigEndian(UInt32(32)) + VENS.magic + [UInt8](repeating: 0, count: 8)
                                  + [0, 0, 0, 3, 2, 0, batteryPercent < 10 ? 0xC0 : 0x80, batteryPercent]
                                  + [UInt8](repeating: 0, count: 8))
        case VENS.ControlCommand.wifiTool.rawValue:
            let opcode = body.count >= 8 ? body[4] : 0
            events.append(String(format: "wifi-tool %02X", opcode))
            guard let reply = wifiToolReply(opcode: opcode, body: body) else { return stream.closeFromScanner() }
            stream.inbound.append(VENS.bigEndian(UInt32(16 + reply.count)) + VENS.magic + [UInt8](repeating: 0, count: 8)
                                  + reply)
        default:
            stream.closeFromScanner()
        }
    }

    /// The body of the answer to a 0x40 read, as the iX100 answers opcode 0x0A: `00 00 10 00`, the opcode, 8 zero
    /// bytes, the data length, then the data, zero-padded to 4100 bytes. Nil (no answer) for other opcodes.
    private func wifiToolReply(opcode: UInt8, body: [UInt8]) -> [UInt8]? {
        guard body.count == VENS.WiFiTool.bodyLength else { return nil }
        if busyWiFiTool { return [1] + [UInt8](repeating: 0, count: VENS.WiFiTool.bodyLength - 1) }
        let asked = Int(body[16]) | Int(body[17]) << 8
        func padded(_ bytes: [UInt8]) -> [UInt8] { bytes + [UInt8](repeating: 0, count: max(0, asked - bytes.count)) }
        let settings = Array(setupSettings.utf8)
        let data: [UInt8]
        switch opcode {
        case 0x0A: data = padded(Array("02.02".utf8))
        case 0x01: data = [UInt8(settings.count & 0xFF), UInt8(settings.count >> 8), 0, 0]
        case 0x02: data = padded(settings)
        case 0x07:
            var state = [UInt8](repeating: 0, count: 560)
            state[116] = 1
            data = state
        case 0x06:
            var entry = [UInt8](repeating: 0, count: 60)
            entry.replaceSubrange(0..<4, with: Array("home".utf8))
            entry.replaceSubrange(36..<40, with: Array("WPA2".utf8))
            entry.replaceSubrange(44..<47, with: Array("AES".utf8))
            entry.replaceSubrange(52..<56, with: [0xC4, 0xFF, 0xFF, 0xFF]) // -60
            entry[56] = 2
            data = padded([1, 0, 0, 0, 1, 0, 0, 0] + entry)
        default: return nil
        }
        let header: [UInt8] = [0, 0, 0x10, 0, opcode, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                               UInt8(data.count & 0xFF), UInt8(data.count >> 8), 0, 0]
        return header + data + [UInt8](repeating: 0, count: VENS.WiFiTool.bodyLength - header.count - data.count)
    }

    private func scsi(_ frame: [UInt8], stream: SimulatedStream) {
        // A read held back by `lateReads` is answered when the next command arrives, ahead of that
        // command's own reply, as the real iX100 did after a 70 s read.
        if let late = lateReply {
            lateReply = nil
            late()
        }
        let cdbLength = Int(frame[35])
        let cdb = Array(frame[48..<(48 + cdbLength)])
        let output = Array(frame[64...])
        func reply(_ status: UInt32, _ data: [UInt8] = []) {
            let header = VENS.bigEndian(UInt32(40 + data.count)) + VENS.magic + [0, 0, 0, 0] + VENS.bigEndian(status)
            stream.inbound.append(header + [UInt8](repeating: 0, count: 24) + data)
        }
        func checkCondition(key: UInt8, code: UInt8, qualifier: UInt8) {
            var sense = [UInt8](repeating: 0, count: 18)
            sense[0] = 0xF0
            sense[2] = key
            sense[12] = code
            sense[13] = qualifier
            lastSense = sense
            reply(2)
        }
        switch cdb[0] {
        case 0xD8:
            events.append("D8")
            reply(0)
        case 0xD4:
            events.append("D4(\(output.count))")
            lastParameters = output
            reply(0)
        case 0xD5:
            events.append("D5")
            jobOpen = true
            jobConnection = stream
            nextImageIndex = 0
            reply(0, [UInt8](repeating: 0, count: 8))
        case 0xC2 where isIX500:
            statusPolls += 1
            var status = [UInt8](repeating: 0, count: 32)
            status[3] = duplexSheets.count > sheetsPickedAhead ? 0 : 0x80
            if picksAfterStatus, jobOpen, !duplexReads.isEmpty {
                sheetsPickedAhead = duplexSheets.count
                picksAfterStatus = false
            }
            status[4] = buttonByte
            reply(0, status)
        case 0xE9:
            events.append("E9(\(output.count))")
            reply(0)
        case 0xE0 where isIX500:
            events.append("E0")
            if jamOnFeed { return checkCondition(key: 3, code: 0x80, qualifier: 1) }
            guard !duplexSheets.isEmpty else { return checkCondition(key: 3, code: 0x80, qualifier: 3) }
            duplexImages = duplexSheets.removeFirst()
            reply(0)
        case 0x28 where isIX500 && cdb[2] == 0x80:
            events.append("info#\(cdb[10])")
            reply(0, duplexImageInfo ?? [UInt8](repeating: 0, count: 0x20))
        case 0x28 where isIX500:
            let index = cdb[10]
            let back = cdb[5] == 0x80
            duplexReads.append("\(back ? "B" : "F")\(index)")
            events.append("28#\(index)")
            if Int(index) == failReadOfPage {
                stream.closeFromScanner()
                return
            }
            var sense = [UInt8](repeating: 0, count: 18)
            sense[0] = 0xF0
            sense[2] = 0x40  // end of medium
            lastSense = sense
            reply(2, [index, 0] + (back ? duplexImages.back : duplexImages.front))
        case 0xC2:
            statusPolls += 1
            let answer = {
                var status = [UInt8](repeating: 0, count: 32)
                switch self.sensor() {
                case .empty: status[3] = 0x80
                case .touching: break
                case .loaded: status[2] = 0x80
                }
                reply(0, status)
            }
            if holdStatus {
                holdStatus = false
                heldStatus = answer
            } else {
                answer()
            }
        case 0xE0:
            events.append("E0")
            if let held = heldImage {
                heldImage = nil
                currentImage = held
                pendingImage = held
                continuing = false
                return reply(0)
            }
            guard !sheets.isEmpty else { return checkCondition(key: 3, code: 0x80, qualifier: 3) }
            // Fed before it was loaded, the real iX100 scanned nothing.
            currentImage = touchingReads > 0 ? [] : sheets.first!
            pendingImage = currentImage
            continuing = false
            sheets.removeFirst()
            touchingReads = 3
            heldImage = slipsBeside[sheetsTaken]
            sheetsTaken += 1
            reply(0)
        case 0x28:
            let page = Int(cdb[10])
            events.append("28#\(page)")
            if !continuing {
                if page != nextImageIndex { wrongImageIndexReads += 1 }
                nextImageIndex += 1
            }
            if page == failReadOfPage {
                stream.closeFromScanner()
                return
            }
            // A read carries the chunk header, then (after the first) two bytes and a copy of the image's
            // leading segments, then as much of the image as fits; GOOD if more is left, else end of medium.
            let length = Int(cdb[6]) << 16 | Int(cdb[7]) << 8 | Int(cdb[8])
            var data: [UInt8] = [UInt8(page & 0xFF), 0]
            if continuing {
                // Worked out here, not with the client's own helper, so the test can catch a wrong helper.
                data += [0x13, 0x8F] + currentImage[2..<Self.leadingSegmentsEnd(currentImage)]
            }
            let take = min(pendingImage.count, length - data.count)
            data += pendingImage.prefix(take)
            pendingImage.removeFirst(take)
            continuing = true
            guard pendingImage.isEmpty else { return reply(0, data) }
            var sense = [UInt8](repeating: 0, count: 18)
            sense[0] = 0xF0
            sense[2] = 0x60  // end of medium, incorrect length
            lastSense = sense
            if lateReads {
                lateReply = { reply(2, data) }
            } else {
                reply(2, data)
            }
        case 0x03:
            events.append("03")
            reply(0, lastSense)
        case 0x12:
            events.append("INQUIRY")
            var data = [UInt8](repeating: 0x20, count: 96)
            data.replaceSubrange(0..<8, with: [0x06, 0, 0x02, 0x02, 0x5B, 0, 0, 0x10])
            data.replaceSubrange(8..<16, with: Array("FUJITSU ".utf8))
            let product = Array((model + "                ").utf8.prefix(16))
            data.replaceSubrange(16..<32, with: product)
            data.replaceSubrange(32..<36, with: Array("0V00".utf8))
            reply(0, data)
        case 0xE6 where cdb.count >= 8 && cdb[2] == 1:
            events.append("E6 read")
            reply(0, isIX500 ? powerOff : [0, 0, 0, 0])
        case 0xE6 where cdb.count >= 8 && cdb[2] == 0 && output.count == 4:
            events.append("E6 write")
            powerOff = output
            reply(0)
        case 0xD9:
            events.append("D9")
            let count = VENS.bigEndian(pagesScanned)
            reply(0, count + count + count + [UInt8](repeating: 0, count: 20))
        case 0xD6 where isIX500 && jobConnection != nil && (jobConnection === stream || jobConnection?.isClosed == false):
            unansweredEndJobs += 1
        case 0xD6:
            events.append("D6")
            if failEndJob { return checkCondition(key: 5, code: 0x2C, qualifier: 0) }
            heldImage = nil
            jobOpen = false
            jobConnection = nil
            reply(0)
        default:
            events.append(String(format: "%02X?", cdb[0]))
            checkCondition(key: 5, code: 0x20, qualifier: 0)
        }
    }

    /// Where the JPEG's leading APPn and comment segments end (43 for the iX100's pages).
    static func leadingSegmentsEnd(_ jpeg: [UInt8]) -> Int {
        var offset = 2
        while offset + 4 <= jpeg.count, jpeg[offset] == 0xFF, jpeg[offset + 1] >= 0xE0, jpeg[offset + 1] != 0xFF,
              jpeg[offset + 1] <= 0xEF || jpeg[offset + 1] == 0xFE {
            offset += 2 + Int(jpeg[offset + 2]) * 256 + Int(jpeg[offset + 3])
        }
        return offset
    }

    enum Sensor { case empty, touching, loaded }

    /// No sheet reads empty; the next sheet then touches the slot for three reads before it is loaded.
    private func sensor() -> Sensor {
        if heldImage != nil { return .loaded }
        guard !sheets.isEmpty else { return .empty }
        if touchingReads > 0 {
            touchingReads -= 1
            return .touching
        }
        return .loaded
    }

    // MARK: Notices

    func bindNoticeListener(port: UInt16) throws -> SimulatedNoticeListener {
        var port = port
        if port == 0 {
            port = nextEphemeralPort
            nextEphemeralPort += 1
        }
        guard noticeListeners[port] == nil else { throw ScannerError.network("UDP port \(port) is in use") }
        let listener = SimulatedNoticeListener(port: port)
        noticeListeners[port] = listener
        boundNoticePorts.append(port)
        return listener
    }

    /// Sends a notice three times, as the scanner does: the Scan button and lid closed to the registered host's
    /// notification port, lid opened to the start-up port.
    /// `reason` is byte 17, which only event `0x11` uses. `sender` is the scanner's own address unless given.
    public func sendNotice(_ event: UInt32, from sender: [UInt8]? = nil, reason: UInt8 = 0) {
        noticeCounter &+= 1
        let port = event == 0x21 ? VENS.startupNoticePort : notificationPort
        guard let port, let listener = noticeListeners[port] else { return }
        var notice = VENS.bigEndian(UInt32(48)) + VENS.magic + VENS.bigEndian(event) + [0, 0, 0, 0, noticeCounter, reason]
        notice += [UInt8](repeating: 0, count: 48 - notice.count)
        for _ in 0..<3 { listener.queue.push(notice + (sender ?? ipAddress)) }
    }

    /// Another client takes the scanner from the registered host, which gets event `0x11` with `reason` (`01` for a
    /// mobile registration), as the iX500 sends it (2026-12-03).
    public func takeOver(reason: UInt8) {
        holdForAnotherClient(ip: [192, 0, 2, 30])
        sendNotice(0x11, reason: reason)
    }

    /// The scanner was turned off and on: the registration is gone.
    public func powerCycle() {
        registeredMAC = nil
        holderIP = [0, 0, 0, 0]
        notificationPort = nil
    }

    // MARK: Datagrams

    func datagram(_ bytes: [UInt8], from socket: SimulatedDatagramSocket) {
        guard bytes.count == 32, Array(bytes[0..<4]) == VENS.magic else { return }
        let flag = UInt16(bytes[24]) << 8 | UInt16(bytes[25])
        if flag == VENS.discoveryFlag {
            guard !silent else { return }
            socket.queue.push(announcement())
        } else if flag == VENS.heartbeatFlag {
            heartbeats += 1
            socket.heartbeats += 1
            socket.queue.push(VENS.magic + [0x80, 0x01, 0, 0, 0, 0, 0, 0])
            if let limit = closeSocketsAfterHeartbeats, socket.heartbeats >= limit { socket.queue.close() }
        }
    }

    /// Another client holds the scanner: a mobile registration, or a paired host (ScanSnap Home, hold status 4).
    /// `ip` nil holds it without naming anyone, as a computer on USB does.
    public func holdForAnotherClient(ip: [UInt8]?, pairedHost: Bool = false) {
        registeredMAC = [0x02, 0x99, 0x99, 0x99, 0x99, 0x99]
        holderIP = ip ?? [0, 0, 0, 0]
        holderStatus = ip == nil ? 5 : pairedHost ? 4 : 3
    }

    /// A computer holds the scanner over USB (hold status 2, no Wi-Fi holder); Wi-Fi registrations are still accepted.
    var heldOverUSB = false

    func announcement() -> [UInt8] {
        var reply = [UInt8](repeating: 0, count: 132)
        reply.replaceSubrange(0..<4, with: VENS.magic)
        reply.replaceSubrange(8..<12, with: [0, 6, 0, 0x30])
        reply.replaceSubrange(16..<20, with: ipAddress)
        reply.replaceSubrange(28..<34, with: macAddress)
        reply[39] = registeredMAC != nil ? holderStatus : heldOverUSB ? 2 : 1
        reply.replaceSubrange(120..<124, with: holderIP)
        let name = Array("\(model.split(separator: " ").last ?? "")-\(serial)".utf8)
        reply.replaceSubrange(40..<(40 + name.count), with: name)
        let modelBytes = Array(model.utf8)
        reply.replaceSubrange(104..<(104 + modelBytes.count), with: modelBytes)
        reply.replaceSubrange(124..<132, with: [UInt8](repeating: 0xFF, count: 8))
        return reply
    }
}

struct SimulatedTransport: VENSTransport {
    let scanner: SimulatedScanner

    func connect(port: UInt16) async throws -> any VENSStream {
        let stream = SimulatedStream(port: port, scanner: scanner)
        await scanner.accept(stream)
        return stream
    }

    func datagramSocket(port: UInt16) async throws -> any VENSDatagramSocket {
        await scanner.openedDatagramSocket()
        return SimulatedDatagramSocket(scanner: scanner)
    }

    func noticeListener(port: UInt16) async throws -> any VENSNoticeListener {
        try await scanner.bindNoticeListener(port: port)
    }
}

/// Each queued message is a notice followed by its 4-byte sender address.
final class SimulatedNoticeListener: VENSNoticeListener, @unchecked Sendable {
    let port: UInt16
    let queue = MessageQueue()

    init(port: UInt16) {
        self.port = port
    }

    func receive(timeout: Duration) async throws -> (bytes: [UInt8], sender: [UInt8])? {
        guard let message = try await queue.next(timeout: timeout) else { return nil }
        return (Array(message.dropLast(4)), Array(message.suffix(4)))
    }

    func close() async {
        queue.close()
    }
}

final class SimulatedStream: VENSStream, @unchecked Sendable {
    let port: UInt16
    let scanner: SimulatedScanner
    let inbound = ByteBuffer()
    private let lock = NSLock()
    private var outbound: [UInt8] = []
    private var closed = false

    init(port: UInt16, scanner: SimulatedScanner) {
        self.port = port
        self.scanner = scanner
    }

    func send(_ bytes: [UInt8]) async throws {
        // Like a cancelled NWConnection, a closed stream sends nothing.
        guard let frames = takeFrames(adding: bytes) else { throw ScannerError.connectionClosed("closed") }
        for frame in frames {
            await scanner.handle(frame, from: self)
        }
    }

    private func takeFrames(adding bytes: [UInt8]) -> [[UInt8]]? {
        lock.lock()
        defer { lock.unlock() }
        if closed { return nil }
        outbound += bytes
        var frames: [[UInt8]] = []
        while outbound.count >= 4 {
            let length = Int(outbound[0]) << 24 | Int(outbound[1]) << 16 | Int(outbound[2]) << 8 | Int(outbound[3])
            guard outbound.count >= length else { break }
            frames.append(Array(outbound.prefix(length)))
            outbound.removeFirst(length)
        }
        return frames
    }

    func receive(exactly count: Int, timeout: Duration) async throws -> [UInt8] {
        try await inbound.read(count, timeout: timeout, operation: "reply")
    }

    func close() async {
        markClosed()
        inbound.close(.connectionClosed("closed"))
    }

    /// The scanner closed the connection: nothing more arrives, and later sends fail, as on a real socket.
    func closeFromScanner() {
        markClosed()
        inbound.close(.connectionClosed("closed by the scanner"))
    }

    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    private func markClosed() {
        lock.lock()
        closed = true
        lock.unlock()
    }
}

final class SimulatedDatagramSocket: VENSDatagramSocket, @unchecked Sendable {
    let localIPv4: [UInt8] = [192, 0, 2, 10]
    let localPort: UInt16 = 55264
    let queue = MessageQueue()
    let scanner: SimulatedScanner
    /// Touched only by the scanner actor.
    nonisolated(unsafe) var heartbeats = 0

    init(scanner: SimulatedScanner) {
        self.scanner = scanner
    }

    func send(_ bytes: [UInt8]) async throws {
        // Like a cancelled NWConnection, a closed socket sends nothing.
        guard !queue.isClosed else { throw ScannerError.connectionClosed("socket closed") }
        await scanner.datagram(bytes, from: self)
    }

    func receive(timeout: Duration) async throws -> [UInt8]? {
        try await queue.next(timeout: timeout)
    }

    func close() async {
        queue.close()
    }
}
