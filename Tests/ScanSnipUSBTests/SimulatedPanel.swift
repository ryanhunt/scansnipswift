import Foundation
import ScanSnipProtocol

/// The iX1500's touch panel as ScanSnap Home for Windows' USB captures show it (2026-12-07), for `SimulatedIX500`:
/// each JSON call comes as five `SETUP PROF INFO` SEND / RECEIVE DIAGNOSTIC pairs (`SSNR.USBPanel`); the scanner
/// keeps the users, the chosen one and the chosen user's tiles; a write needs no pairing; `panelProfile` names the
/// tile last tapped; hardware status bytes 32-39 are the chosen user's host ID. Facts not in the captures (what a
/// call does when the user is not chosen) are left out.
struct SimulatedPanel {
    struct User {
        var name: String
        var hostID: String
        var colorID: Int = 1
    }

    var users: [User]
    /// The chosen user's host ID, 16 hexadecimal digits.
    var chosen: String
    /// The chosen user's tiles as the scanner holds them: each a JSON object.
    var profiles: [[String: Any]] = []
    /// Every call's code, in order.
    private(set) var calls: [UInt16] = []
    /// Every profile list written (`0x0110`), parsed.
    private(set) var writes: [[String: Any]] = []
    /// The tile `panelProfile` names: set by `tap`.
    var tapped: [String: Any]?
    /// Refuse every call with this code (status `ff ff ff ff`).
    var refusing: Set<UInt16> = []

    private var request: [UInt8] = []
    private var reply: [UInt8] = []
    /// What the next RECEIVE DIAGNOSTIC answers.
    private(set) var pendingAnswer: [UInt8]?

    init(users: [User], chosen: String) {
        self.users = users
        self.chosen = chosen
    }

    /// The chosen user's host ID as hardware status bytes 32-39 carry it.
    var chosenHostIDBytes: [UInt8] {
        stride(from: 0, to: chosen.count, by: 2).map {
            let start = chosen.index(chosen.startIndex, offsetBy: $0)
            return UInt8(chosen[start..<chosen.index(start, offsetBy: 2)], radix: 16)!
        }
    }

    static func tile(id: String, name: String, userID: String) -> [String: Any] {
        ["prof_id": id, "prof_name": name, "user_id": userID, "icon_id": 7, "color_id": 1, "disp_order": 1]
    }

    /// Takes a SEND DIAGNOSTIC's data; false if it is not a panel step.
    mutating func send(_ data: [UInt8]) -> Bool {
        guard data.count >= 32, Array(data.prefix(16)) == SSNR.USBPanel.name,
              let step = SSNR.USBPanel.Step(rawValue: data[16]) else { return false }
        let zeros = [UInt8](repeating: 0, count: SSNR.USBPanel.answerLength)
        switch step {
        case .begin, .end:
            pendingAnswer = zeros
        case .request:
            request = Array(data.dropFirst(32))
            reply = answer(request)
            pendingAnswer = zeros
        case .replyLength:
            pendingAnswer = [0, 0, 0, 0, 0, 0, UInt8(reply.count >> 8), UInt8(reply.count & 0xFF)]
        case .reply:
            // Eight zeros, the reply, then the start of the request's JSON, left in the scanner's buffer.
            let leftover = Array(request.dropFirst(16).prefix(8))
            pendingAnswer = zeros + reply + leftover + [UInt8](repeating: 0, count: 8 - leftover.count)
        }
        return true
    }

    /// Takes the answer for a RECEIVE DIAGNOSTIC, if a panel step left one.
    mutating func takeAnswer() -> [UInt8]? {
        defer { pendingAnswer = nil }
        return pendingAnswer
    }

    private mutating func answer(_ body: [UInt8]) -> [UInt8] {
        let call = UInt16(body[0]) << 8 | UInt16(body[1])
        calls.append(call)
        let count = Int(body[12]) | Int(body[13]) << 8 | Int(body[14]) << 16 | Int(body[15]) << 24
        let json = Array(body.dropFirst(16).prefix(count))
        if refusing.contains(call) { return Self.reply(call, status: 0xFFFF_FFFF) }
        switch call {
        case 0x0700: return Self.reply(call, payload: [1, 0, 0, 0])
        case 0x0a00: return Self.reply(call, payload: [0, 0, 0, 0])
        case 0x0100: return Self.reply(call, payload: Self.data(list))
        case 0x0110:
            guard let written = (try? JSONSerialization.jsonObject(with: Data(json))) as? [String: Any] else {
                return Self.reply(call, status: 0xFFFF_FFFF)
            }
            writes.append(written)
            let connUser = written["conn_user"] as? [String: Any]
            users = (connUser?["users"] as? [[String: Any]] ?? []).map {
                User(name: $0["name"] as? String ?? "", hostID: $0["host_id"] as? String ?? "",
                     colorID: $0["color_id"] as? Int ?? 1)
            }
            profiles = written["profiles"] as? [[String: Any]] ?? []
            return Self.reply(call)
        case 0x0200: return Self.reply(call, payload: Self.data(["profiles": tapped.map { [$0] } ?? []]))
        default: return Self.reply(call)
        }
    }

    /// The profile list as `readProfiles` gives it.
    var list: [String: Any] {
        ["version": 3,
         "conn_user": ["select": ["id": chosen, "kind": 1],
                       "users": users.map { ["name": $0.name, "host_id": $0.hostID, "color_id": $0.colorID] }],
         "profiles": profiles]
    }

    private static func data(_ object: Any) -> [UInt8] {
        Array(try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
    }

    /// `u16 call | 2 B | u32 status | 4 B | u32 LE length | payload`.
    private static func reply(_ call: UInt16, status: UInt32 = 0, payload: [UInt8] = []) -> [UInt8] {
        let count = UInt32(payload.count)
        return VENS.bigEndian(call) + [0, 0] + VENS.bigEndian(status) + [0, 0, 0, 0]
            + [UInt8(count & 0xFF), UInt8(count >> 8 & 0xFF), UInt8(count >> 16 & 0xFF), UInt8(count >> 24)] + payload
    }
}
