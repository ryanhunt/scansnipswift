import Testing
import ScanSnipProtocol
import ScanSnipScanner
@testable import ScanSnipUSB

/// A scanner left mid-read by a killed session: until its queued bytes are read (`flush()`), every command fails as
/// writes time out, as on the iPad (2026-11-29). Afterwards it is `SimulatedUSBScanner`.
actor StuckScanner: SCSIChannel {
    let base = SimulatedUSBScanner(sheets: [])
    var queued: Int
    /// Sense the cut-short command left pending, reported once the queue is read.
    let pendingSense: [UInt8]?
    private(set) var log: [String] = []

    init(queued: Int, pendingSense: [UInt8]? = nil) {
        self.queued = queued
        self.pendingSense = pendingSense
    }

    func run(_ cdb: [UInt8], output: [UInt8], inputLength: Int, timeout: Duration) async throws -> SCSIResult {
        log.append(String(format: "%02x", cdb[0]))
        guard queued == 0 else { throw ScannerError.network("USB write: timed out") }
        return try await base.run(cdb, output: output, inputLength: inputLength, timeout: timeout)
    }

    func flush() async -> Int {
        log.append("flush")
        defer { queued = 0 }
        if let pendingSense { await base.setPendingSense(pendingSense) }
        return queued
    }

    func close() async {}
}

/// A configuration whose scan gives up waiting for paper at once, so a scan let through by mistake fails a test
/// instead of hanging it.
func quickConfiguration() -> USBScanner.Configuration {
    var configuration = USBScanner.Configuration(resolution: 150)
    configuration.firstSheetTimeout = .milliseconds(50)
    configuration.pollInterval = .milliseconds(1)
    configuration.commandTimeout = .seconds(1)
    return configuration
}

@Suite struct RecoverTests {
    @Test func dropsWhatIsQueuedThenIdentifiesTheScanner() async throws {
        // A read cut short mid-page: the rest of the page queued, and its sense (end of medium, incorrect length,
        // 0x1234 bytes short) still pending behind it.
        let leftover = SimulatedUSBScanner.sense(key: 0, endOfMedium: true, incorrectLength: true,
                                                 information: 0x1234)
        let device = StuckScanner(queued: 260_000, pendingSense: leftover)
        let recovery = try await USBScanner(channel: device).recover()
        #expect(recovery.bytesDropped == 260_000)
        #expect(recovery.pendingSense == SCSISense(leftover))
        #expect(recovery.pendingSense?.endOfMedium == true)
        #expect(recovery.pendingSense?.information == 0x1234)
        #expect(recovery.info.limits != nil)
        // Flush first, then TEST UNIT READY, REQUEST SENSE, INQUIRY, the limits page and the hardware status: no
        // MODE SELECT (15) or SEND DIAGNOSTIC (1d), the writes Home's find sequence also sends.
        #expect(await device.log == ["flush", "00", "03", "12", "12", "c2"])
    }

    @Test func aChannelWithNothingToFlushStillRecovers() async throws {
        let device = SimulatedUSBScanner(sheets: [])
        let recovery = try await USBScanner(channel: device).recover()
        #expect(recovery.bytesDropped == 0)
        #expect(recovery.pendingSense?.key == 0)
        #expect(await device.opcodes == [0x00, 0x03, 0x12, 0x12, 0xC2])
    }

    @Test func nothingElseRunsDuringARecovery() async throws {
        let device = SimulatedUSBScanner(sheets: [])
        let scanner = USBScanner(channel: device, configuration: quickConfiguration())
        await device.holdNextStatus()
        let recovery = Task { try await scanner.recover() }
        for _ in 0..<400 where !(await device.isHoldingStatus) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await device.isHoldingStatus)
        await #expect(throws: ScannerError.alreadyScanning) { try await scanner.readInfo() }
        await #expect(throws: ScannerError.alreadyScanning) { try await scanner.readNetworkSetup() }
        await #expect(throws: ScannerError.alreadyScanning) {
            for try await _ in await scanner.scan() {}
        }
        await device.releaseStatus()
        _ = try await recovery.value
        await scanner.waitUntilIdle()
        // Free again once it is over.
        _ = try await scanner.readInfo()
    }
}
