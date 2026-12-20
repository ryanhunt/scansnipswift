import Testing
@testable import ScanSnipProtocol

// Expected bytes from docs/PROTOCOL-iX1500-WiFi.md, "Over USB" (ScanSnap Home for Windows' captures, 2026-12-07),
// worked out by hand.

private func bytes(_ hex: String) -> [UInt8] {
    let digits = Array(hex.filter { !$0.isWhitespace })
    return stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16)! }
}

private let name = Array("SETUP PROF INFO ".utf8)

@Suite struct SSNRUSBPanelTests {
    @Test func eachStepIsTheNameAHeaderAndTheBody() {
        #expect(SSNR.USBPanel.sendData(.begin, length: 0x0123)
                == name + bytes("00000000 00000000 00000123 00000000"))
        #expect(SSNR.USBPanel.sendData(.reply, length: 0x0108)
                == name + bytes("03000000 00000000 00000108 00000000"))
        #expect(SSNR.USBPanel.sendData(.end, length: 0) == name + bytes("04000000 00000000 00000000 00000000"))
        #expect(SSNR.USBPanel.sendData(.request, length: 18, body: [0xAA, 0xBB])
                == name + bytes("01000000 00000000 00000012 00000000 aabb"))
    }

    @Test func aRequestBodyIsTheWiFiBodyWithoutItsLength() {
        // The sub code big-endian, ten zeros, the JSON's length little-endian, the JSON.
        #expect(SSNR.USBPanel.requestBody(.announce, json: Array("{}".utf8))
                == bytes("0210 00000000 00000000 0000 02000000 7b7d"))
        #expect(SSNR.USBPanel.requestBody(.panelProfile) == bytes("0200 00000000 00000000 0000 00000000"))
        #expect(SSNR.USBPanel.requestBody(.usbConnect).prefix(2) == [0x07, 0x00])
        #expect(SSNR.USBPanel.requestBody(.usbReconnect).prefix(2) == [0x0A, 0x00])
    }

    @Test func theReplyLengthIsBytesSixAndSeven() {
        #expect(SSNR.USBPanel.replyLength(bytes("00000000 0000 012c")) == 300)
        #expect(SSNR.USBPanel.replyLength([0, 0, 0]) == nil)
    }

    @Test func aReplyComesBetweenEightBytesEachSide() throws {
        // L = 16 + 3: the header (call 0x0100, status 0, JSON length 3), then the JSON; 8 bytes left over after it.
        let answer = bytes("""
            00000000 00000000
            0100 0000 00000000 00000000 03000000 616263
            7b0a2020 22636f6e
            """)
        let reply = try SSNR.USBPanel.Reply(answer: answer, length: 19)
        #expect(reply.call == 0x0100)
        #expect(reply.status == 0)
        #expect(reply.json == Array("abc".utf8))
        #expect(!reply.isRefused)
    }

    @Test func aRefusedReplyHasNoJSON() throws {
        let answer = bytes("0000000000000000 0110 0000 ffffffff 00000000 00000000 0000000000000000")
        let reply = try SSNR.USBPanel.Reply(answer: answer, length: 16)
        #expect(reply.call == 0x0110)
        #expect(reply.json == nil)
        #expect(reply.isRefused)
    }

    @Test func aShortReplyIsAnError() {
        #expect(throws: VENSError.self) { try SSNR.USBPanel.Reply(answer: [UInt8](repeating: 0, count: 20), length: 19) }
        // The JSON length says 9, but only 3 bytes follow.
        let answer = bytes("0000000000000000 0100 0000 00000000 00000000 09000000 616263 0000000000000000")
        #expect(throws: VENSError.self) { try SSNR.USBPanel.Reply(answer: answer, length: 19) }
    }

    @Test func ix1500BatchDisplayModePage() {
        #expect(FujitsuUSB.iX1500BatchDisplayPage == bytes("00000000 2f06 01 0000000000"))
        #expect(FujitsuUSB.Command.modeSelect(length: 12) == bytes("15 10 00 00 0c 00"))
    }

    @Test func thePanelModePageIsPage2CWithTheValueFirst() {
        #expect(FujitsuUSB.panelModePage(.writing) == bytes("00000000 2c06 16 0000000000"))
        #expect(FujitsuUSB.panelModePage(.ready) == bytes("00000000 2c06 06 0000000000"))
        // Home's quit page, which also restarts an iX100's wait for ScanSnap Cloud.
        #expect(FujitsuUSB.panelModePage(.leaving) == FujitsuUSB.resumeCloudWaitModePage)
        #expect(FujitsuUSB.PanelMode.allCases.map(\.rawValue) == [0x06, 0x04, 0x05, 0x07, 0x16, 0x17])
    }
}
