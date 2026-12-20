import Testing
import ScanSnipProtocol
import ScanSnipScanner
@testable import ScanSnipTesting

@Suite struct IX1500OnDemandTests {
    private var idle: [UInt8] { FakeIX1500.status(chosen: [1, 2, 3, 4, 5, 6, 7, 8]) }

    private actor Pages {
        var values: [WiFiScanner.Page] = []
        func append(_ page: WiFiScanner.Page) { values.append(page) }
    }

    private func mobile(_ scanner: FakeIX1500) -> IX1500Scanner {
        var config = IX1500Scanner.Configuration(identity: .generate(name: "Test"), profiles: [])
        config.mode = .scanButton
        return IX1500Scanner(transport: scanner, configuration: config)
    }

    private var loaded: [UInt8] {
        var status = idle
        status[3] = 0
        return status
    }

    @Test func mobileStartsWithoutANoticeOrProfileAndReleases() async throws {
        let fake = FakeIX1500(status: loaded, profileList: nil, sheets: 2)
        let client = mobile(fake)
        let pages = Pages()
        try await client.scan { await pages.append($0) }
        let result = await pages.values
        #expect(result.map(\.side) == [.front, .back, .front, .back])
        #expect(fake.sheetsFed == 2)
        #expect(fake.controlCommands == [0x11, 0x30, 0x12])
        let registration = try #require(fake.controlBodies.first)
        #expect(Array(registration[4..<8]) == [0, 0, 0, 1])
        #expect(Array(registration[76..<84]) == Array(repeating: UInt8(0), count: 8))
        #expect(fake.cdbOpcodes.prefix(5) == [0xC2, 0x12, 0x12, 0xC2, 0xD5])
        #expect(fake.cdbOpcodes.last == 0xD6)
        #expect(fake.scanChannelsClosed == 3)
        #expect(fake.noticeListenersOpened == 0)
        #expect(fake.profileWrites.isEmpty)
        #expect(!fake.isMobileRegistered)
    }

    @Test func mobileRefusesAnEmptyOrBusyScannerBeforeRegistering() async {
        for state: UInt8 in [0x80, 0xC0, 0xE0, 0xE1, 0xD0] {
            var status = state == 0x80 ? idle : loaded
            status[16] = state
            let fake = FakeIX1500(status: status, profileList: nil)
            let expected: ScannerError = switch state {
            case 0x80: .noSheet
            case 0xD0: .unexpectedReply("iX1500: cannot confirm the panel is idle")
            default: .unexpectedReply("iX1500: panel busy")
            }
            await #expect(throws: expected) { try await mobile(fake).scan { _ in } }
            #expect(fake.controlCommands.isEmpty)
            #expect(fake.cdbOpcodes == [0xC2])
        }
    }

    @Test func refusedMobileRegistrationDoesNotReleaseOrFeed() async {
        let fake = FakeIX1500(status: loaded, profileList: nil, sheets: 1, waitsForPanel: true)
        await #expect(throws: ScannerError.self) { try await mobile(fake).scan { _ in } }
        #expect(fake.controlCommands == [0x11])
        #expect(fake.cdbOpcodes == [0xC2])
    }

    @Test func mobileStopFinishesBothSidesAndRestoresSelection() async throws {
        let list = """
            {"profiles": [], "version": 3, "conn_user": {"select": {"id": "0102030405060708", "kind": 1},
             "users": [{"name": "Previous", "host_id": "0102030405060708"}]}}
            """
        let fake = FakeIX1500(status: loaded, profileList: Array(list.utf8), sheets: 2)
        let client = mobile(fake)
        let before = try await client.readStatus()
        let pages = Pages()
        try await client.scan { page in
            await pages.append(page)
            if page.side == .front { await client.stopAfterCurrentSheet() }
        }
        #expect(await pages.values.map(\.side) == [.front, .back])
        #expect(fake.sheetsFed == 1)
        #expect(fake.cdbOpcodes.last == 0xD6)
        #expect(fake.controlCommands.last == 0x12)
        #expect(!fake.isMobileRegistered)
        let after = try await client.readStatus()
        #expect(after.panel == .idle)
        #expect(after.chosenUser?.name == "Previous")
        #expect(after.chosenHostID == before.chosenHostID && before.chosenHostID != nil)
        #expect(fake.profileWrites.isEmpty)
    }

    @Test func mobileDeliveryFailureReleasesBeforeRetry() async throws {
        struct DeliveryFailure: Error {}
        let fake = FakeIX1500(status: loaded, profileList: nil, sheets: 2)
        let client = mobile(fake)
        await #expect(throws: DeliveryFailure.self) {
            try await client.scan { _ in throw DeliveryFailure() }
        }
        #expect(fake.sheetsFed == 1)
        #expect(fake.cdbOpcodes.last == 0xD6)
        #expect(fake.controlCommands.last == 0x12)
        #expect(!fake.isMobileRegistered)
        try await client.scan { _ in }
        #expect(fake.sheetsFed == 2)
    }

    @Test func cancelledMobileScanEndsAndReleasesBeforeReturning() async throws {
        let fake = FakeIX1500(status: loaded, profileList: nil, sheets: 2)
        let client = mobile(fake)
        let pages = Pages()
        let task = Task {
            try await client.scan { page in
                await pages.append(page)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await pages.values.map(\.side) == [.front])
        #expect(fake.sheetsFed == 1)
        #expect(fake.cdbOpcodes.last == 0xD6)
        #expect(fake.controlCommands == [0x11, 0x30, 0x12])
        try await client.scan { _ in }
        #expect(fake.sheetsFed == 2)
        #expect(fake.controlCommands.suffix(3) == [0x11, 0x30, 0x12])
    }

    @Test(arguments: [UInt8(1), 0x21])
    func onlyExplicitRequestsFeed(button: UInt8) async throws {
        var status = idle
        status[4] = button
        let fake = FakeIX1500(status: status, profileList: nil,
                              notices: [FakeIX1500.scanNotice(counter: 1), FakeIX1500.scanNotice(counter: 2)],
                              sheets: 2)
        var config = IX1500Scanner.Configuration(identity: .generate(name: "Test"), profiles: [])
        config.parameters.pageSize = .automatic
        let client = IX1500Scanner(transport: fake, configuration: config)
        _ = try await client.readInfo()
        #expect(fake.cdbOpcodes == [0x12, 0xD9])
        #expect(fake.sheetsFed == 0)

        let pages = Pages()
        try await client.scan { await pages.append($0) }
        let result = await pages.values
        #expect(result.map(\.side) == [.front, .back, .front, .back])
        #expect(result.map(\.sheet) == [0, 0, 1, 1])
        #expect(fake.dataOut[0xD4] == SSNR.parameterBlock(config.parameters))
        #expect(fake.cdbOpcodes.filter { $0 == 0xD5 || $0 == 0xD6 } == [0xD5, 0xD6])
        #expect(fake.scanChannelsClosed == 2)
        #expect(fake.noticeListenersOpened == 0)
        #expect(fake.controlCommands.isEmpty)
        #expect(fake.profileWrites.isEmpty)
    }

    @Test(arguments: [UInt8(0xC0), 0xE0, 0xE1, 0xD0, 0])
    func leavesOtherClientsAlone(panel: UInt8) async {
        var status = idle
        status[16] = panel
        let fake = FakeIX1500(status: status, profileList: nil, sheets: 1)
        let client = IX1500Scanner(transport: fake)
        await #expect(throws: ScannerError.self) { try await client.scan { _ in } }
        #expect(fake.cdbOpcodes == [0xC2])
        #expect(fake.controlCommands.isEmpty)
        #expect(fake.scanChannelsClosed == 1)
    }

    @Test func refusedStartDoesNotEndSomeoneElsesJob() async throws {
        let fake = FakeIX1500(status: idle, profileList: nil, sheets: 1)
        let client = IX1500Scanner(transport: fake)
        fake.refusesStartJob = true
        await #expect(throws: ScannerError.unexpectedStatus("StartJob", 8)) { try await client.scan { _ in } }
        #expect(fake.cdbOpcodes == [0xC2, 0xD5])
        fake.refusesStartJob = false
        try await client.scan { _ in }
        #expect(fake.sheetsFed == 1)
        #expect(fake.scanChannelsClosed == 2)
    }

    @Test func cancellationDuringReadReleasesAndAllowsRetry() async throws {
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let (resume, gate) = AsyncStream<Void>.makeStream()
        let fake = FakeIX1500(status: idle, profileList: nil, sheets: 2) { _ in
            signal.finish()
            for await _ in resume {}
        }
        let client = IX1500Scanner(transport: fake)
        let job = Task { try await client.scan { _ in } }
        for await _ in entered {}
        await #expect(throws: ScannerError.alreadyScanning) { try await client.scan { _ in } }
        let waiter = Task { await client.waitUntilIdle() }
        job.cancel()
        gate.finish()
        await waiter.value
        #expect(fake.scanChannelsClosed == 1)
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(fake.sheetsFed == 1)
        #expect(fake.cdbOpcodes.last == 0xD6)
        let pages = Pages()
        try await client.scan { await pages.append($0) }
        let retry = await pages.values
        #expect(retry.count == 2)
        #expect(fake.scanChannelsClosed == 2)
        #expect(fake.cdbOpcodes.filter { $0 == 0xD5 || $0 == 0xD6 } == [0xD5, 0xD6, 0xD5, 0xD6])
    }

    @Test func pageHandlerFailureEndsJobBeforeNextFeed() async throws {
        enum Failure: Error { case rejected }
        let fake = FakeIX1500(status: idle, profileList: nil, sheets: 2)
        var config = IX1500Scanner.Configuration(identity: .generate(name: "Test"), profiles: [])
        config.includeBacks = false
        let client = IX1500Scanner(transport: fake, configuration: config)
        await #expect(throws: Failure.self) {
            try await client.scan { _ in throw Failure.rejected }
        }
        #expect(fake.sheetsFed == 1)
        #expect(fake.cdbOpcodes.last == 0xD6)
        let pages = Pages()
        try await client.scan { await pages.append($0) }
        let retry = await pages.values
        #expect(retry.map(\.side) == [.front])
        #expect(fake.scanChannelsClosed == 2)
    }

    @Test func emptyFeederEndsTheJob() async {
        let fake = FakeIX1500(status: idle, profileList: nil)
        let client = IX1500Scanner(transport: fake)
        await #expect(throws: ScannerError.noSheet) { try await client.scan { _ in } }
        #expect(fake.cdbOpcodes.last == 0xD6)
        #expect(fake.scanChannelsClosed == 1)
    }
}
