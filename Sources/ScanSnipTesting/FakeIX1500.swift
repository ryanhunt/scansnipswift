import Foundation
import ScanSnipProtocol
import ScanSnipScanner

/// A scripted iX1500: answers INQUIRY, `D9` and hardware status on the scan channel, and the profile list (sub
/// `0x0100`) on the control channel; records what it was sent. Pass it as the transport of an `IX1500Scanner`.
///
/// For the Scan button in `.scanButton` mode: `notices: [FakeIX1500.scanNotice(counter: 1)]`, `sheets` for the
/// feeder, and a `status` whose byte 4 says how Scan was let go (`01` a press, `21` a hold), for example
/// `var status = FakeIX1500.status(chosen: [UInt8](repeating: 0, count: 8)); status[4] = 0x21`. Each sheet gives a
/// front and a back of `image`; with none left a feed answers "no paper" (3/80/03), which ends the scan. The
/// properties below say what the client sent: `sheetsFed`, the scan settings (`dataOut[0xD4]`) and so on.
///
/// For a panel user (`.panelUser` mode): a `profileList` naming the chosen user, a `status` with that user's host ID
/// (`status(chosen:)`), and `choose(_:profileList:)` for a user chosen on the panel later. A profile-list write
/// (`0x0110`) becomes the list the scanner reads and is kept in `profileWrites`; the other JSON calls are acknowledged.
/// With `waitsForPanel` a non-pairing registration from a host whose user is not chosen is refused (`fffffff9`).
///
/// With `model: .iX1600` it names itself an iX1600; `pressScan()` then presses Scan as that scanner was seen to report
/// it: in the hardware status, with no notice.
public final class FakeIX1500: VENSTransport, @unchecked Sendable {
    private var status: [UInt8]
    private let inquiryReply: [UInt8]
    private var profileList: [UInt8]?
    private let waitsForPanel: Bool
    private var writes: [[UInt8]] = []
    private let lock = NSLock()
    private var opcodes: [UInt8] = []
    private var commands: [UInt32] = []
    private var bodies: [[UInt8]] = []
    private var notices: [[UInt8]]
    func queueNotice(_ notice: [UInt8]) { lock.withLock { notices.append(notice) } }
    var pendingNoticeCount: Int { lock.withLock { notices.count } }
    private var senders: [[UInt8]] = []
    private var registrationHook: (@Sendable () async throws -> Void)?
    var onRegister: (@Sendable () async throws -> Void)? {
        get { lock.withLock { registrationHook } }
        set { lock.withLock { registrationHook = newValue } }
    }
    private var losesReservation = false
    func loseReservationOnNotice() { lock.withLock { losesReservation = true } }
    private var registrationMode: SSNR.RegistrationMode?
    var isMobileRegistered: Bool { lock.withLock { registrationMode == .scanButton } }
    private var closedChannels = 0
    private var listeners = 0
    var scanChannelsClosed: Int { lock.withLock { closedChannels } }
    var noticeListenersOpened: Int { lock.withLock { listeners } }
    private var refuseStart = false
    var refusesStartJob: Bool {
        get { lock.withLock { refuseStart } }
        set { lock.withLock { refuseStart = newValue } }
    }

    /// `notices` are handed to the notice listener once each, in order.
    /// Sheets in the feeder: each `E0` takes one; with none left it answers CHECK CONDITION, sense 3/80/03.
    private var sheets: Int
    private var sense = [UInt8](repeating: 0, count: 18)  // no sense: key 0
    private var sidesRead = Set<Int>()
    /// Called (awaited) when the scanner is asked for the front of each sheet, before it answers: the image index.
    private let onFrontRead: (@Sendable (Int) async -> Void)?

    /// Skip the specified number of status reads before dropping replies to simulate timeouts.
    private var statusReadsBeforeDrop: Int
    private var statusRepliesToDrop: Int
    /// Each side's image (after the 2-byte chunk header).
    private let image: [UInt8]
    /// The answer to the image information read after each sheet (0x20 bytes, or none).
    private let imageInfo: [UInt8]

    public init(status: [UInt8], profileList: [UInt8]?, notices: [[UInt8]] = [], sheets: Int = 0,
                statusRepliesToDrop: Int = 0, statusReadsBeforeDrop: Int = 0, image: [UInt8] = FakeIX1500.jpeg, imageInfo: [UInt8] = [],
                waitsForPanel: Bool = false, noticeSenders: [[UInt8]] = [],
                onFrontRead: (@Sendable (Int) async -> Void)? = nil, model: ScanSnapModel = .iX1500) {
        var inquiry = Self.inquiry
        let name = Array("ScanSnap \(model.name)".utf8.prefix(16))
        inquiry.replaceSubrange(16..<32, with: name + [UInt8](repeating: 0x20, count: 16 - name.count))
        self.inquiryReply = inquiry
        self.waitsForPanel = waitsForPanel
        self.statusReadsBeforeDrop = statusReadsBeforeDrop
        self.statusRepliesToDrop = statusRepliesToDrop
        self.image = image
        self.imageInfo = imageInfo
        self.status = status
        self.profileList = profileList
        self.notices = notices
        self.senders = noticeSenders
        self.sheets = sheets
        self.onFrontRead = onFrontRead
    }

    /// INQUIRY as the iX1500 (firmware AB00) answered it, and its `D9` page counters laid out as it sent them (one count three times), with a made-up count.
    public static let inquiry: [UInt8] = {
        var data = [UInt8](repeating: 0, count: 0x60)
        data.replaceSubrange(8..<16, with: Array("FUJITSU ".utf8))
        data.replaceSubrange(16..<32, with: Array("ScanSnap iX1500 ".utf8))
        data.replaceSubrange(32..<36, with: Array("AB00".utf8))
        return data
    }()
    public static let counters: [UInt8] = [0, 0, 0x04, 0xD2, 0, 0, 0x04, 0xD2, 0, 0, 0x04, 0xD2] + [UInt8](repeating: 0, count: 20)

    /// Hardware status with the panel idle (`80`), the feeder empty (byte 3 bit 7) and `chosen` at 32-39.
    public static func status(chosen: [UInt8]) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 0x30)
        data[3] = 0x80
        data[16] = 0x80
        data.replaceSubrange(32..<40, with: chosen)
        return data
    }

    /// The 48-byte Scan notice, as the iX1500 sends it: kind 1 at 8, the counter at 16.
    public static func scanNotice(counter: UInt8) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 48)
        bytes.replaceSubrange(0..<4, with: [0, 0, 0, 48])
        bytes.replaceSubrange(4..<8, with: SSNR.magic)
        bytes[11] = 1
        bytes[16] = counter
        return bytes
    }

    /// The image read for each side: its index and chunk number, then this.
    public static let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xD9]

    /// Another user chosen on the touch panel: its host ID goes into the hardware status (32-39) and `profileList`, if
    /// given, becomes the list the scanner reads (it should name that user in `conn_user.select`; the scanner holds no
    /// tiles for a newly chosen user until its host writes them).
    public func choose(_ hostID: [UInt8], profileList: [UInt8]? = nil) {
        lock.withLock {
            status.replaceSubrange(32..<40, with: hostID)
            if let profileList { self.profileList = profileList }
        }
    }

    /// Scan pressed on an iX1600's panel: hardware status byte 14 bit 5 is set until a job ends (`D6`). No notice.
    public func pressScan() { lock.withLock { status[14] |= 0x20 } }

    /// The profile lists the client wrote (JSON call `0x0110`), in order.
    public var profileWrites: [[UInt8]] { lock.withLock { writes } }

    /// Sheets the scanner fed (`E0` answered good).
    public var sheetsFed: Int { lock.withLock { feeds } }
    private var feeds = 0

    public var cdbOpcodes: [UInt8] { lock.withLock { opcodes } }
    /// Each scan-channel command's CDB (its first 10 bytes).
    public var cdbs: [[UInt8]] { lock.withLock { commandBlocks } }
    private var commandBlocks: [[UInt8]] = []
    /// The data each scan-channel command carried, keyed by opcode (the last one sent).
    public var dataOut: [UInt8: [UInt8]] { lock.withLock { outputs } }
    private var outputs: [UInt8: [UInt8]] = [:]
    public var controlCommands: [UInt32] { lock.withLock { commands } }
    /// Each control command's body (after the 32-byte client header).
    public var controlBodies: [[UInt8]] { lock.withLock { bodies } }

    public func noticeListener(port: UInt16) async throws -> any VENSNoticeListener {
        lock.withLock { listeners += 1 }
        return Listener(scanner: self, port: port)
    }

    fileprivate func nextNotice() -> ([UInt8], [UInt8])? {
        lock.withLock {
            guard !notices.isEmpty else { return nil }
            if losesReservation {
                registrationMode = nil
                status[16] = 0xE0
            }
            return (notices.removeFirst(), senders.isEmpty ? [192, 0, 2, 20] : senders.removeFirst())
        }
    }

    public func connect(port: UInt16) async throws -> any VENSStream { Stream(scanner: self, port: port) }
    public func datagramSocket(port: UInt16) async throws -> any VENSDatagramSocket { Socket() }

    static func frame(_ body: [UInt8], status: UInt32 = 0) -> [UInt8] {
        VENS.bigEndian(UInt32(16 + body.count)) + SSNR.magic + [0, 0, 0, 0] + VENS.bigEndian(status) + body
    }

    fileprivate func answer(_ request: [UInt8], port: UInt16) -> [UInt8] {
        let command = u32(request, 8)
        if port == VENS.scanPort {
            let opcode = request[48]
            lock.withLock {
                opcodes.append(opcode)
                commandBlocks.append(Array(request[48..<min(58, request.count)]))
                if request.count > 64 { outputs[opcode] = Array(request.dropFirst(64)) }
            }
            func sense(_ bytes: [UInt8]) -> [UInt8] {
                lock.withLock { self.sense = bytes }
                return Self.frame([UInt8](repeating: 0, count: 24), status: VENS.SCSIReply.checkCondition)
            }
            // 18 bytes of fixed sense: key (and end of medium, 0x40) at 2, code and qualifier at 12 and 13.
            func senseData(_ byte2: UInt8, _ code: UInt8 = 0, _ qualifier: UInt8 = 0) -> [UInt8] {
                var data = [UInt8](repeating: 0, count: 18)
                (data[0], data[2], data[12], data[13]) = (0xF0, byte2, code, qualifier)
                return data
            }
            switch opcode {
            case 0xD5:
                if refusesStartJob { return Self.frame([UInt8](repeating: 0, count: 24), status: 8) }
                lock.withLock { sidesRead.removeAll() }
            case 0xD6:
                lock.withLock { status[14] &= ~0x20 }
            case 0xE0:
                let fed: Bool = lock.withLock {
                    guard sheets > 0 else { return false }
                    sheets -= 1
                    feeds += 1
                    return true
                }
                if !fed { return sense(senseData(0x03, 0x80, 0x03)) }
            case 0x28 where request[48 + 2] == 0:
                // A side: its image in one good read, then CHECK CONDITION with end of medium.
                let index = Int(request[48 + 10])
                let first = lock.withLock { sidesRead.insert(index).inserted }
                if !first { return sense(senseData(0x40)) }
                return Self.frame([UInt8](repeating: 0, count: 24) + [UInt8(index), 0] + image)
            case 0x28 where request[48 + 2] == 0x80:
                return Self.frame([UInt8](repeating: 0, count: 24) + imageInfo)
            case 0x03:
                return Self.frame([UInt8](repeating: 0, count: 24) + lock.withLock { self.sense })
            case 0xC2:
                let drop: Bool = lock.withLock {
                    if statusReadsBeforeDrop > 0 {
                        statusReadsBeforeDrop -= 1
                        return false
                    }
                    guard statusRepliesToDrop > 0 else { return false }
                    statusRepliesToDrop -= 1
                    return true
                }
                if drop { return [] }
            default:
                break
            }
            let data: [UInt8] = switch opcode {
            case 0x12: inquiryReply
            case 0xD9: Self.counters
            case 0xC2: lock.withLock {
                var reply = status
                if reply.count > 16 {
                    switch registrationMode {
                    case .pair: reply[16] = 0xE1
                    case .scanButton: reply[16] = 0xC0
                    default: break
                    }
                }
                return reply
            }
            default: []
            }
            // 40-byte header (status at 12), then the data.
            return Self.frame([UInt8](repeating: 0, count: 24) + data)
        }
        let body = Array(request.dropFirst(32))
        lock.withLock {
            commands.append(command)
            bodies.append(body)
        }
        if command == SSNR.ControlCommand.register.rawValue, body.count == 352 {
            let mode = SSNR.RegistrationMode(rawValue: u32(body, 4))
            if waitsForPanel, mode != .pair {
                let chosen = lock.withLock { Array(status[32..<40]) }
                if Array(body[76..<84]) != chosen { return Self.frame([0, 0, 0, 0], status: 0xFFFF_FFF9) }
            }
            lock.withLock { registrationMode = mode }
        } else if command == SSNR.ControlCommand.cancel.rawValue {
            lock.withLock { registrationMode = nil }
        }
        // A JSON call: `u32 length | u16 call | 10 B zero | u32 LE JSON length | JSON` (`SSNR.jsonBody`).
        guard command == SSNR.ControlCommand.json.rawValue, body.count >= 20,
              let call = SSNR.JSONCall(rawValue: UInt16(body[4]) << 8 | UInt16(body[5])) else {
            return Self.frame([0, 0, 0, 0])
        }
        switch call {
        case .readProfiles:
            guard let list = lock.withLock({ profileList }) else { return Self.frame([0, 0, 0, 0]) }
            return Self.frame(SSNR.jsonBody(.readProfiles, json: list))
        case .writeProfiles:
            let json = Array(body.dropFirst(20))
            lock.withLock {
                writes.append(json)
                profileList = json
            }
            return Self.frame(SSNR.jsonBody(call))
        default:
            return Self.frame(SSNR.jsonBody(call))
        }
    }

    private actor Stream: VENSStream {
        let scanner: FakeIX1500
        let port: UInt16
        var pending: [UInt8] = FakeIX1500.frame([])  // the 16-byte greeting
        var sent: [UInt8] = []

        init(scanner: FakeIX1500, port: UInt16) {
            self.scanner = scanner
            self.port = port
        }

        func send(_ bytes: [UInt8]) async throws {
            sent += bytes
            while sent.count >= 8 {
                let length = Int(u32(sent, 0))
                guard sent.count >= length else { return }
                let request = Array(sent[0..<length])
                sent.removeFirst(length)
                // A front read (`28`, side byte 5 clear, not the image information's byte 2 `80`).
                if port == VENS.scanPort, request.count > 58, request[48] == 0x28, request[50] == 0, request[53] == 0,
                   let hook = scanner.onFrontRead {
                    await hook(Int(request[58]))
                }
                pending += scanner.answer(request, port: port)
                if port == VENS.controlPort, u32(request, 8) == SSNR.ControlCommand.register.rawValue {
                    try await scanner.onRegister?()
                }
            }
        }

        func receive(exactly count: Int, timeout: Duration) async throws -> [UInt8] {
            guard pending.count >= count else { throw ScannerError.timedOut("fake iX1500") }
            defer { pending.removeFirst(count) }
            return Array(pending[0..<count])
        }

        func close() async {
            if port == VENS.scanPort { scanner.lock.withLock { scanner.closedChannels += 1 } }
        }
    }

    private struct Listener: VENSNoticeListener {
        let scanner: FakeIX1500
        let port: UInt16
        func receive(timeout: Duration) async throws -> (bytes: [UInt8], sender: [UInt8])? {
            if let notice = scanner.nextNotice() { return notice }
            try await Task.sleep(for: timeout)
            return nil
        }
        func close() async {}
    }

    private struct Socket: VENSDatagramSocket {
        let remoteIPv4: [UInt8]? = [192, 0, 2, 20]
        let localIPv4: [UInt8] = [192, 0, 2, 10]
        let localPort: UInt16 = 50000
        func send(_ bytes: [UInt8]) async throws {}
        /// No answer, after the timeout, as a real socket: one that returned at once let the heartbeat spin.
        func receive(timeout: Duration) async throws -> [UInt8]? {
            try await Task.sleep(for: timeout)
            return nil
        }
        func close() async {}
    }
}

private func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
}
