import Testing
import ScanSnipProtocol
import ScanSnipScanner
@testable import ScanSnipUSB

/// A scanner left mid-read by a killed session: until its queued bytes are read (`flush()`), every command fails as
/// writes time out, as on the iPad (2026-11-29). Afterwards it is `SimulatedUSBScanner`.
actor StuckScanner: SCSIChannel {
    let base = SimulatedUSBScanner(sheets: [])
    var queued: Int
    private(set) var log: [String] = []

    init(queued: Int) { self.queued = queued }

    func run(_ cdb: [UInt8], output: [UInt8], inputLength: Int, timeout: Duration) async throws -> SCSIResult {
        log.append(String(format: "%02x", cdb[0]))
        guard queued == 0 else { throw ScannerError.network("USB write: timed out") }
        return try await base.run(cdb, output: output, inputLength: inputLength, timeout: timeout)
    }

    func flush() async -> Int {
        log.append("flush")
        defer { queued = 0 }
        return queued
    }

    func close() async {}
}

@Suite struct RecoverTests {
    @Test func dropsWhatIsQueuedThenIdentifiesTheScanner() async throws {
        let device = StuckScanner(queued: 260_000)
        let recovery = try await USBScanner(channel: device).recover()
        #expect(recovery.bytesDropped == 260_000)
        #expect(recovery.pendingSense?.key == 0)
        #expect(recovery.info.limits != nil)
        // Flush first, then TEST UNIT READY, REQUEST SENSE, INQUIRY, the limits page and the hardware status: no
        // MODE SELECT (15) or SEND DIAGNOSTIC (1d), the writes Home's find sequence also sends.
        #expect(await device.log == ["flush", "00", "03", "12", "12", "c2"])
    }

    @Test func aChannelWithNothingToFlushStillRecovers() async throws {
        let device = SimulatedUSBScanner(sheets: [])
        let recovery = try await USBScanner(channel: device).recover()
        #expect(recovery.bytesDropped == 0)
        #expect(await device.opcodes == [0x00, 0x03, 0x12, 0x12, 0xC2])
    }
}
