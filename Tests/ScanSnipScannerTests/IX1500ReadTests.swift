import Foundation
import Testing
@testable import ScanSnipScanner
import ScanSnipProtocol

/// `IX1500Scanner.readInfo()` and `readStatus()` against a scripted iX1500: a greeting on each connection, SCSI
/// answers on the scan channel and the profile list on the control channel. Neither read registers.
@Suite struct IX1500ReadTests {
    /// INQUIRY as the iX1500 (firmware AB00) answered it, and its `D9` page counters laid out as it sent them (one count three times), with a made-up count.
    static let inquiry: [UInt8] = {
        var data = [UInt8](repeating: 0, count: 0x60)
        data.replaceSubrange(8..<16, with: Array("FUJITSU ".utf8))
        data.replaceSubrange(16..<32, with: Array("ScanSnap iX1500 ".utf8))
        data.replaceSubrange(32..<36, with: Array("AB00".utf8))
        return data
    }()
    static let counters: [UInt8] = [0, 0, 0x04, 0xD2, 0, 0, 0x04, 0xD2, 0, 0, 0x04, 0xD2] + [UInt8](repeating: 0, count: 20)

    /// Hardware status with the panel idle (`80`), the feeder empty (byte 3 bit 7) and `chosen` at 32-39.
    static func status(chosen: [UInt8]) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 0x30)
        data[3] = 0x80
        data[16] = 0x80
        data.replaceSubrange(32..<40, with: chosen)
        return data
    }

    @Test func infoReadsInquiryAndCountersWithoutRegistering() async throws {
        let scanner = FakeIX1500(status: Self.status(chosen: [UInt8](repeating: 0, count: 8)), profileList: nil)
        let info = try await IX1500Scanner(transport: scanner).readInfo()
        #expect(info.inquiry?.product == "ScanSnap iX1500")
        #expect(info.inquiry?.revision == "AB00")
        #expect(info.counters?.pages == 1234)
        #expect(info.counters?.others == [1234, 1234])
        #expect(info.status == nil)
        #expect(scanner.controlCommands.isEmpty)
        #expect(scanner.cdbOpcodes == [0x12, 0xD9])
    }

    @Test func statusNamesTheChosenUserAndThisOne() async throws {
        let identity = IX1500Scanner.Identity(mac: [0x02, 0x53, 0x53, 0, 0, 1], userID: String(repeating: "A", count: 32),
                                              hostPort: 55266, name: "ScanSnip")
        let ours = SSNR.hostID(mac: identity.mac)
        let list = """
            {"profiles": [], "version": 3, "conn_user": {"select": {"id": "\(SSNR.hostIDText(mac: identity.mac))", "kind": 1},
             "users": [{"name": "Home Mac", "host_id": "0102030405060708", "color_id": 1},
                       {"name": "ScanSnip", "host_id": "\(SSNR.hostIDText(mac: identity.mac))", "color_id": 8}]}}
            """
        let scanner = FakeIX1500(status: Self.status(chosen: ours), profileList: Array(list.utf8))
        let client = IX1500Scanner(transport: scanner, configuration: .init(identity: identity, profiles: []))
        let status = try await client.readStatus()
        #expect(status.panel == .idle)
        #expect(status.hopperHasPaper == false)
        #expect(status.users.map(\.name) == ["Home Mac", "ScanSnip"])
        #expect(status.chosenUser?.name == "ScanSnip")
        #expect(status.thisUser?.name == "ScanSnip")
        #expect(status.isThisUserChosen)
        // Only the profile list was asked for: no registration.
        #expect(scanner.controlCommands == [SSNR.ControlCommand.json.rawValue])
    }

    @Test func statusWithAnotherUserChosen() async throws {
        let list = """
            {"profiles": [], "version": 3, "conn_user": {"select": {"id": "0102030405060708", "kind": 1},
             "users": [{"name": "Home Mac", "host_id": "0102030405060708"}]}}
            """
        let scanner = FakeIX1500(status: Self.status(chosen: [1, 2, 3, 4, 5, 6, 7, 8]), profileList: Array(list.utf8))
        let status = try await IX1500Scanner(transport: scanner).readStatus()
        #expect(status.chosenUser?.name == "Home Mac")
        #expect(status.thisUser == nil)
        #expect(!status.isThisUserChosen)
    }

    @Test func statusWithNobodyChosenAndNoUserList() async throws {
        let scanner = FakeIX1500(status: Self.status(chosen: [UInt8](repeating: 0, count: 8)),
                                 profileList: Array(#"{"profiles": [], "version": 3}"#.utf8))
        let status = try await IX1500Scanner(transport: scanner).readStatus()
        #expect(status.chosenHostID == nil)
        #expect(status.chosenUser == nil)
        #expect(status.users.isEmpty)
    }
}

private func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
}

/// A scripted iX1500: answers INQUIRY, `D9` and hardware status on the scan channel, and the profile list (sub
/// `0x0100`) on the control channel; records what it was sent.
final class FakeIX1500: VENSTransport, @unchecked Sendable {
    private let status: [UInt8]
    private let profileList: [UInt8]?
    private let lock = NSLock()
    private var opcodes: [UInt8] = []
    private var commands: [UInt32] = []
    private var bodies: [[UInt8]] = []
    private var notices: [[UInt8]]

    /// `notices` are handed to the notice listener once each, in order.
    /// Sheets in the feeder: each `E0` takes one; with none left it answers CHECK CONDITION, sense 3/80/03.
    private var sheets: Int
    private var sense = [UInt8](repeating: 0, count: 18)  // no sense: key 0
    private var sidesRead = Set<Int>()
    /// Called (awaited) when the scanner is asked for the front of each sheet, before it answers: the image index.
    private let onFrontRead: (@Sendable (Int) async -> Void)?

    /// Hardware status reads (`C2`) to leave unanswered, from the first: the reply never comes.
    private var statusRepliesToDrop: Int
    /// Each side's image (after the 2-byte chunk header).
    private let image: [UInt8]
    /// The answer to the image information read after each sheet (0x20 bytes, or none).
    private let imageInfo: [UInt8]

    init(status: [UInt8], profileList: [UInt8]?, notices: [[UInt8]] = [], sheets: Int = 0,
         statusRepliesToDrop: Int = 0, image: [UInt8] = FakeIX1500.jpeg, imageInfo: [UInt8] = [],
         onFrontRead: (@Sendable (Int) async -> Void)? = nil) {
        self.statusRepliesToDrop = statusRepliesToDrop
        self.image = image
        self.imageInfo = imageInfo
        self.status = status
        self.profileList = profileList
        self.notices = notices
        self.sheets = sheets
        self.onFrontRead = onFrontRead
    }

    /// The image read for each side: its index and chunk number, then this.
    static let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xD9]

    /// Sheets the scanner fed (`E0` answered good).
    var sheetsFed: Int { lock.withLock { feeds } }
    private var feeds = 0

    var cdbOpcodes: [UInt8] { lock.withLock { opcodes } }
    /// Each scan-channel command's CDB (its first 10 bytes).
    var cdbs: [[UInt8]] { lock.withLock { commandBlocks } }
    private var commandBlocks: [[UInt8]] = []
    /// The data each scan-channel command carried, keyed by opcode (the last one sent).
    var dataOut: [UInt8: [UInt8]] { lock.withLock { outputs } }
    private var outputs: [UInt8: [UInt8]] = [:]
    var controlCommands: [UInt32] { lock.withLock { commands } }
    /// Each control command's body (after the 32-byte client header).
    var controlBodies: [[UInt8]] { lock.withLock { bodies } }

    func noticeListener(port: UInt16) async throws -> any VENSNoticeListener { Listener(scanner: self, port: port) }

    fileprivate func nextNotice() -> [UInt8]? {
        lock.withLock { notices.isEmpty ? nil : notices.removeFirst() }
    }

    func connect(port: UInt16) async throws -> any VENSStream { Stream(scanner: self, port: port) }
    func datagramSocket(port: UInt16) async throws -> any VENSDatagramSocket { Socket() }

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
                    guard statusRepliesToDrop > 0 else { return false }
                    statusRepliesToDrop -= 1
                    return true
                }
                if drop { return [] }
            default:
                break
            }
            let data: [UInt8] = switch opcode {
            case 0x12: IX1500ReadTests.inquiry
            case 0xD9: IX1500ReadTests.counters
            case 0xC2: status
            default: []
            }
            // 40-byte header (status at 12), then the data.
            return Self.frame([UInt8](repeating: 0, count: 24) + data)
        }
        lock.withLock {
            commands.append(command)
            bodies.append(Array(request.dropFirst(32)))
        }
        guard command == SSNR.ControlCommand.json.rawValue, let profileList else { return Self.frame([0, 0, 0, 0]) }
        return Self.frame(Array(SSNR.jsonBody(.readProfiles, json: profileList)))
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
            }
        }

        func receive(exactly count: Int, timeout: Duration) async throws -> [UInt8] {
            guard pending.count >= count else { throw ScannerError.timedOut("fake iX1500") }
            defer { pending.removeFirst(count) }
            return Array(pending[0..<count])
        }

        func close() async {}
    }

    private struct Listener: VENSNoticeListener {
        let scanner: FakeIX1500
        let port: UInt16
        func receive(timeout: Duration) async throws -> (bytes: [UInt8], sender: [UInt8])? {
            if let notice = scanner.nextNotice() { return (notice, [192, 0, 2, 20]) }
            try await Task.sleep(for: timeout)
            return nil
        }
        func close() async {}
    }

    private struct Socket: VENSDatagramSocket {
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
