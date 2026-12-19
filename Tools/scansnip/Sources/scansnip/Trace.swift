import Foundation
import ScanSnipProtocol
import ScanSnipScanner
import ScanSnipUSB

/// Wraps a transport and prints every frame's shape: commands, reply sizes, statuses and the first data bytes.
/// Registration bodies (which carry the encoded password) and image data are not printed. With a dump directory,
/// image reads and control replies' JSON (without ScanSnap Cloud details) are saved there.
struct TracingTransport: VENSTransport {
    let base: any VENSTransport
    /// Where to save the data of each large scan-channel reply (image reads), if anywhere.
    let dumpDirectory: URL?
    let start = Date()

    func connect(port: UInt16) async throws -> any VENSStream {
        let stream = try await base.connect(port: port)
        trace("connect \(port)")
        return TracingStream(base: stream, port: port, start: start, dumpDirectory: dumpDirectory)
    }

    func datagramSocket(port: UInt16) async throws -> any VENSDatagramSocket {
        try await base.datagramSocket(port: port)
    }

    func noticeListener(port: UInt16) async throws -> any VENSNoticeListener {
        let listener = try await base.noticeListener(port: port)
        trace("listening on UDP \(listener.port)")
        return listener
    }

    func trace(_ line: String) {
        print(String(format: "  [%7.2f] ", Date().timeIntervalSince(start)) + line)
    }
}

final class TracingStream: VENSStream, @unchecked Sendable {
    let base: any VENSStream
    let port: UInt16
    let start: Date
    let dumpDirectory: URL?
    private let lock = NSLock()
    private var pendingHead: [UInt8]?
    private static let counter = Counter()

    init(base: any VENSStream, port: UInt16, start: Date, dumpDirectory: URL?) {
        self.base = base
        self.port = port
        self.start = start
        self.dumpDirectory = dumpDirectory
    }

    private func trace(_ line: String) {
        print(String(format: "  [%7.2f] ", Date().timeIntervalSince(start)) + "\(port) " + line)
    }

    func send(_ bytes: [UInt8]) async throws {
        let command = bytes.count >= 12 ? UInt32(bytes[11]) : 0
        if port == VENS.scanPort, bytes.count >= 64 {
            let cdbLength = Int(bytes[35])
            let cdb = bytes[48..<(48 + cdbLength)].map { String(format: "%02x", $0) }.joined(separator: " ")
            trace("→ cdb \(cdb), \(bytes.count - 64) bytes out")
        } else {
            trace("→ control 0x\(String(command, radix: 16)), \(bytes.count) bytes")
        }
        try await base.send(bytes)
    }

    func receive(exactly count: Int, timeout: Duration) async throws -> [UInt8] {
        let bytes = try await base.receive(exactly: count, timeout: timeout)
        let head = swapHead(count == 8 ? bytes : nil)
        if count != 8, let head {
            let frame = head + bytes
            let status = frame.count >= 16
                ? UInt32(frame[12]) << 24 | UInt32(frame[13]) << 16 | UInt32(frame[14]) << 8 | UInt32(frame[15]) : 0
            let dataStart = port == VENS.scanPort ? 40 : 12
            let data = frame.count > dataStart ? Array(frame[dataStart...]) : []
            let preview = data.prefix(data.count <= 32 ? 32 : 16).map { String(format: "%02x", $0) }.joined(separator: " ")
            trace("← \(frame.count) bytes, status \(status), data \(data.count): \(preview)")
            if let dumpDirectory, port == VENS.scanPort, data.count > 1000 {
                let url = dumpDirectory.appendingPathComponent(String(format: "read-%02d.bin", Self.counter.next()))
                try? Data(data).write(to: url)
                trace("  saved \(url.lastPathComponent)")
            }
            if let dumpDirectory, port != VENS.scanPort, let json = Self.jsonWithoutCloud(data) {
                let url = dumpDirectory.appendingPathComponent(String(format: "json-%02d.json", Self.counter.next()))
                try? json.write(to: url)
                trace("  saved \(url.lastPathComponent)")
            }
        } else if count == 8, bytes.count == 8, (UInt32(bytes[3]) | UInt32(bytes[2]) << 8) == 8 {
            trace("← 8-byte frame")
        }
        return bytes
    }

    /// A control reply's JSON (the iX1500's profile list or tile), pretty-printed with every `scloud_info` removed:
    /// that object holds ScanSnap Cloud tokens and passwords. Nil if the reply holds no JSON object.
    static func jsonWithoutCloud(_ data: [UInt8]) -> Data? {
        guard let start = data.firstIndex(of: UInt8(ascii: "{")),
              let object = try? JSONSerialization.jsonObject(with: Data(data[start...].prefix { $0 != 0 })) else {
            return nil
        }
        func strip(_ value: Any) -> Any {
            if let dictionary = value as? [String: Any] {
                return dictionary.filter { $0.key != "scloud_info" }.mapValues(strip)
            }
            if let array = value as? [Any] { return array.map(strip) }
            return value
        }
        return try? JSONSerialization.data(withJSONObject: strip(object), options: [.prettyPrinted, .sortedKeys])
    }

    private func swapHead(_ new: [UInt8]?) -> [UInt8]? {
        lock.lock()
        defer { lock.unlock() }
        let old = pendingHead
        pendingHead = new
        return old
    }

    func close() async {
        await base.close()
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

/// Wraps a USB channel and prints every command: its CDB, the bytes sent and asked for, how long it took, then the
/// status and bytes read, or the error. Small replies (INQUIRY, hardware status, sense, sizes) show their first
/// bytes; RECEIVE DIAGNOSTIC replies (the Wi-Fi setup, which holds the scanner's secrets) and image data do not.
struct TracingSCSIChannel: SCSIChannel {
    let base: any SCSIChannel
    var connectedModel: ScanSnapModel? { base.connectedModel }
    let start = Date()

    func run(_ cdb: [UInt8], output: [UInt8], inputLength: Int, timeout: Duration) async throws -> SCSIResult {
        let began = Date()
        var head = hex(cdb) + " out \(output.count) in \(inputLength)"
        // The touch panel's calls over USB: name the step and, in the request, the call (no JSON, which names users).
        if cdb.first == 0x1D, output.count >= 32, Array(output.prefix(16)) == SSNR.USBPanel.name,
           let step = SSNR.USBPanel.Step(rawValue: output[16]) {
            head += " (SETUP PROF INFO \(step)"
                + (step == .request && output.count >= 34 ? String(format: " %02x%02x", output[32], output[33]) : "") + ")"
        } else if cdb.first == 0x15, output.count > 6, output[4] == 0x2C {
            head += String(format: " (page 2C %02x)", output[6])
        }
        do {
            let result = try await base.run(cdb, output: output, inputLength: inputLength, timeout: timeout)
            var line = head + " -> status " + String(format: "%02x", result.status.scsiStatus) + ", \(result.data.count) bytes"
            if inputLength <= 0x90, cdb.first != 0x1C, !result.data.isEmpty { line += ": " + hex(result.data.prefix(32)) }
            trace(line + String(format: " (%.2f s)", Date().timeIntervalSince(began)))
            return result
        } catch {
            trace(head + " -> \(error)" + String(format: " (%.2f s)", Date().timeIntervalSince(began)))
            throw error
        }
    }

    func close() async { await base.close() }

    func flush() async -> Int {
        let dropped = await base.flush()
        trace("flush -> \(dropped) bytes dropped")
        return dropped
    }

    private func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    private func trace(_ line: String) {
        print(String(format: "  [%7.2f] ", Date().timeIntervalSince(start)) + line)
    }
}
