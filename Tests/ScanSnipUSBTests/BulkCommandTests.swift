import Foundation
import Testing
import ScanSnipProtocol
import ScanSnipScanner
@testable import ScanSnipUSB

/// Bulk pipes that record what is written and answer reads from a script, as a ScanSnap on USB would.
final class FakePipes: BulkPipes, @unchecked Sendable {
    enum Reply {
        case bytes([UInt8])
        case failure(ScannerError)
    }

    private(set) var written: [[UInt8]] = []
    /// The length each read asked for, in order.
    private(set) var readLengths: [Int] = []
    private var replies: [Reply]

    init(replies: [Reply]) {
        self.replies = replies
    }

    func write(_ bytes: [UInt8], timeout: TimeInterval) throws {
        written.append(bytes)
    }

    func read(_ length: Int, timeout: TimeInterval) throws -> [UInt8] {
        readLengths.append(length)
        guard !replies.isEmpty else { throw ScannerError.timedOut("fake read") }
        switch replies.removeFirst() {
        case .bytes(let bytes): return Array(bytes.prefix(length))
        case .failure(let error): throw error
        }
    }
}

@Suite struct BulkCommandTests {
    /// A 13-byte status packet: "S" first, the SCSI status at byte 9.
    private func status(_ scsi: UInt8) -> [UInt8] {
        var packet = [UInt8](repeating: 0, count: 13)
        packet[0] = 0x53
        packet[9] = scsi
        return packet
    }

    @Test func commandWithoutDataWritesTheBlockAndReadsTheStatus() throws {
        let pipes = FakePipes(replies: [.bytes(status(0))])
        let result = try BulkCommand.run([0x00, 0, 0, 0, 0, 0], output: [], inputLength: 0, timeout: 1, on: pipes)
        // 31 bytes: 0x43 first, the CDB at 0x13 (worked out from the wrapper's layout, not from the code).
        var block = [UInt8](repeating: 0, count: 31)
        block[0] = 0x43
        #expect(pipes.written == [block])
        #expect(pipes.readLengths == [13])
        #expect(result.status.isGood)
        #expect(result.data.isEmpty)
    }

    @Test func dataOutFollowsTheBlockAndDataInComesBeforeTheStatus() throws {
        let inquiry: [UInt8] = [0x12, 0, 0, 0, 0x60, 0]
        let answer = [UInt8](repeating: 0xAB, count: 0x60)
        let pipes = FakePipes(replies: [.bytes(answer), .bytes(status(0))])
        let result = try BulkCommand.run(inquiry, output: [1, 2, 3], inputLength: 0x60, timeout: 1, on: pipes)
        #expect(pipes.written.count == 2)
        #expect(Array(pipes.written[0][0x13..<0x19]) == inquiry)
        #expect(pipes.written[1] == [1, 2, 3])
        #expect(pipes.readLengths == [0x60, 13])
        #expect(result.data == answer)
    }

    @Test func longDataInIsReadInTransfersOfTheMaximum() throws {
        let pipes = FakePipes(replies: [.bytes(.init(repeating: 1, count: 1024)), .bytes(.init(repeating: 2, count: 1024)),
                                        .bytes(.init(repeating: 3, count: 512)), .bytes(status(0))])
        let result = try BulkCommand.run([0x28], output: [], inputLength: 2560, timeout: 1, on: pipes,
                                         maximumTransfer: 1024)
        #expect(pipes.readLengths == [1024, 1024, 512, 13])
        #expect(result.data.count == 2560)
        #expect(result.data[1024] == 2 && result.data[2048] == 3)
    }

    @Test func aShortTransferEndsTheDataPhase() throws {
        let pipes = FakePipes(replies: [.bytes(.init(repeating: 1, count: 1024)), .bytes(.init(repeating: 2, count: 100)),
                                        .bytes(status(2))])
        let result = try BulkCommand.run([0x28], output: [], inputLength: 4096, timeout: 1, on: pipes,
                                         maximumTransfer: 1024)
        #expect(pipes.readLengths == [1024, 1024, 13])
        #expect(result.data.count == 1124)
        #expect(result.status.isCheckCondition)
    }

    @Test func aFailedDataPhaseReturnsTheStatusThatFollows() throws {
        let pipes = FakePipes(replies: [.failure(.network("stalled")), .bytes(status(2))])
        let result = try BulkCommand.run([0x28], output: [], inputLength: 64, timeout: 1, on: pipes)
        #expect(result.status.isCheckCondition)
        #expect(result.data.isEmpty)
    }

    @Test func aFailedDataPhaseWithNoBadStatusRethrows() {
        let pipes = FakePipes(replies: [.failure(.network("stalled")), .bytes(status(0))])
        #expect(throws: ScannerError.network("stalled")) {
            try BulkCommand.run([0x28], output: [], inputLength: 64, timeout: 1, on: pipes)
        }
    }

    @Test func drainReadsWholeTransfersUntilATimeout() {
        let pipes = FakePipes(replies: [.bytes(.init(repeating: 1, count: 4096)), .bytes(.init(repeating: 2, count: 1000)),
                                        .failure(.timedOut("fake read"))])
        #expect(BulkCommand.drain(on: pipes, transferSize: 4096) == 5096)
        #expect(pipes.readLengths == [4096, 4096, 4096])
    }

    @Test func drainOnAScannerWithNothingPendingCostsOneRead() {
        let pipes = FakePipes(replies: [])
        #expect(BulkCommand.drain(on: pipes, transferSize: 1 << 20) == 0)
        #expect(pipes.readLengths == [1 << 20])
    }

    @Test func aShortStatusPacketIsAProtocolError() {
        let pipes = FakePipes(replies: [.bytes([0x53, 0, 0])])
        #expect(throws: ScannerError.protocolError(.truncated(expected: 13, actual: 3))) {
            try BulkCommand.run([0x00, 0, 0, 0, 0, 0], output: [], inputLength: 0, timeout: 1, on: pipes)
        }
    }
}

#if os(iOS) || os(macOS)
@Suite struct DriverKitChannelErrorTests {
    @Test func ioKitCodesBecomeScannerErrors() {
        // Values from IOReturn.h: iokit_common_err(0x2d6) and so on; 0xE0004051 is kIOUSBTransactionTimeout.
        #expect(DriverKitChannel.error("USB read", Int32(bitPattern: 0xE000_02D6)) == .timedOut("USB read"))
        #expect(DriverKitChannel.error("USB read", Int32(bitPattern: 0xE000_4051)) == .timedOut("USB read"))
        guard case .connectionClosed(let died) = DriverKitChannel.error("USB write", -308) else {
            Issue.record("MIG_SERVER_DIED should close the connection")
            return
        }
        #expect(died.contains("driver stopped"))
        guard case .connectionClosed = DriverKitChannel.error("USB read", Int32(bitPattern: 0xE000_02D9)) else {
            Issue.record("kIOReturnNotAttached should close the connection")
            return
        }
        guard case .connectionClosed = DriverKitChannel.error("USB read", Int32(bitPattern: 0xE000_02D7)) else {
            Issue.record("kIOReturnOffline should close the connection")
            return
        }
        for code: UInt32 in [0xE000_02D8, 0xE000_02ED, 0x1000_0003] {
            guard case .connectionClosed(let dropped) = DriverKitChannel.error("USB read", Int32(bitPattern: code)) else {
                Issue.record("\(code) should say the scanner dropped off")
                continue
            }
            #expect(dropped.contains("dropped off USB"))
        }
        guard case .network(let other) = DriverKitChannel.error("USB read", Int32(bitPattern: 0xE000_02BC)) else {
            Issue.record("other codes are network errors")
            return
        }
        #expect(other.contains("0xe00002bc"))
    }

    @Test func noDriverServiceMeansNoScanner() throws {
        let bundle = "io.github.scansnipswift.tests.Driver"
        #expect(try DriverKitChannel.attachedScanners(driverBundleID: bundle).isEmpty)
        let stale = DriverKitChannel.Attachment(driverBundleID: bundle, id: 42, vendorID: 0x04C5, productID: 0x132B)
        #expect(throws: ScannerError.self) { try DriverKitChannel.open(attachment: stale) }
        // No ScanSnip driver runs on a test machine, so this is the "not connected" path.
        #expect(!DriverKitChannel.isScannerConnected(driverBundleID: "io.github.scansnipswift.tests.Driver"))
        #expect(throws: ScannerError.network(DriverKitChannel.notConnectedMessage)) {
            try DriverKitChannel.open(driverBundleID: "io.github.scansnipswift.tests.Driver")
        }
    }
}
#endif
