extension SSNR {
    /// The touch panel's JSON calls over USB, as ScanSnap Home 4.2 for Windows sends them to the iX1500 (firmware AB00,
    /// USB captures of 2026-12-07; docs/PROTOCOL-iX1500-WiFi.md, "Over USB"). Each call is five SEND DIAGNOSTIC /
    /// RECEIVE DIAGNOSTIC pairs whose SEND data is `"SETUP PROF INFO "`, a 16-byte header (the step in byte 0, a
    /// length big-endian in bytes 10-11, the rest zero) and, in the request step, the body:
    ///
    /// | Step | Header length | Body | RECEIVE DIAGNOSTIC |
    /// |---|---|---|---|
    /// | `begin` | the request body's | none | 8 zero bytes |
    /// | `request` | the same | `requestBody` | 8 zero bytes |
    /// | `replyLength` | 0 | none | 8 bytes, the reply's length L in bytes 6-7 (big-endian) |
    /// | `reply` | L + 8 | none | L + 16 bytes: 8 zero bytes, the reply (`Reply`), 8 bytes left over |
    /// | `end` | 0 | none | 8 zero bytes |
    ///
    /// The bodies are the Wi-Fi ones (`jsonBody`) without their leading length. Over USB a profile write needed no
    /// pairing step. `USBScanner` sent the same calls to an iX1500 from a Mac and each was answered (2026-12-08).
    public enum USBPanel {
        /// The SEND DIAGNOSTIC data's first 16 bytes.
        public static let name: [UInt8] = Array("SETUP PROF INFO ".utf8)
        /// Every RECEIVE DIAGNOSTIC but the reply's is this long.
        public static let answerLength = 8
        /// Bytes around the reply in the `reply` step's answer: 8 before, 8 after.
        public static let replyPadding = 16
        /// The longest request body a SEND DIAGNOSTIC carries (its length is 16 bits, after the name and header).
        public static let maximumBodyLength = 0xFFFF - 32

        public enum Step: UInt8, Sendable, CaseIterable {
            case begin = 0, request = 1, replyLength = 2, reply = 3, end = 4
        }

        /// One step's SEND DIAGNOSTIC data: the name, the header with `step` and `length`, then `body`.
        public static func sendData(_ step: Step, length: Int, body: [UInt8] = []) -> [UInt8] {
            precondition(length >= 0 && length <= 0xFFFF, "A step's length is 16 bits")
            var header = [UInt8](repeating: 0, count: 16)
            header[0] = step.rawValue
            header[10] = UInt8(length >> 8)
            header[11] = UInt8(length & 0xFF)
            return name + header + body
        }

        /// A call's request body: `u16 call | 10 B zero | u32 LE JSON length | JSON`, 16 bytes with no JSON.
        public static func requestBody(_ call: JSONCall, json: [UInt8] = []) -> [UInt8] {
            Array(SSNR.jsonBody(call, json: json).dropFirst(4))
        }

        /// The reply's length from the `replyLength` step's answer: bytes 6-7, big-endian. Nil for a short answer.
        public static func replyLength(_ answer: [UInt8]) -> Int? {
            answer.count >= answerLength ? Int(answer[6]) << 8 | Int(answer[7]) : nil
        }

        /// A call's reply: `u16 call | 2 B | u32 status | 4 B | u32 LE JSON length | JSON`, the Wi-Fi reply's body
        /// without its leading length. A refused call has status `ff ff ff ff`, as over Wi-Fi.
        public struct Reply: Sendable, Equatable {
            public let call: UInt16
            public let status: UInt32
            /// What follows the 16-byte header, or nil if nothing does. `JSONCall.usbConnect` and `usbReconnect` put
            /// 4 bytes here that are not JSON.
            public let json: [UInt8]?

            /// From the `reply` step's whole answer, given the length the `replyLength` step gave.
            public init(answer: [UInt8], length: Int) throws(VENSError) {
                guard length >= 16 else { throw .truncated(expected: 16, actual: length) }
                guard answer.count >= 8 + length else { throw .truncated(expected: 8 + length, actual: answer.count) }
                let reply = Array(answer[8..<8 + length])
                call = VENS.readUInt16(reply, at: 0)
                status = VENS.readUInt32(reply, at: 4)
                let count = Int(reply[12]) | Int(reply[13]) << 8 | Int(reply[14]) << 16 | Int(reply[15]) << 24
                guard count > 0 else {
                    json = nil
                    return
                }
                guard reply.count >= 16 + count else { throw .truncated(expected: 16 + count, actual: reply.count) }
                json = Array(reply[16..<16 + count])
            }

            /// Status `ff ff ff ff`, as a refused call answers.
            public var isRefused: Bool { status == 0xFFFF_FFFF }
        }
    }
}
