import Foundation
import UniformTypeIdentifiers
import Testing
import ScanSnipProtocol
@testable import ScanSnipScanner

@Suite struct IX2500Tests {
    private func scanner(protected: Bool = false) throws -> DiscoveredScanner {
        var reply = [UInt8](repeating: 0, count: 164)
        reply.replaceSubrange(0..<4, with: "ssNR".utf8)
        reply.replaceSubrange(16..<20, with: [192, 0, 2, 20])
        reply[36] = protected ? 8 : 0
        reply[37] = 0x40
        reply.replaceSubrange(104..<120, with: "ScanSnap iX2500 ".utf8)
        reply.replaceSubrange(144..<147, with: [0x12, 0x34, 0x10])
        return DiscoveredScanner(announcement: try #require(VENS.Announcement(reply)), localIPv4: [192, 0, 2, 10])
    }

    @Test func readsWithoutRegistering() async throws {
        let found = try scanner()
        #expect(found.wiFiProtocol == .iX2500)
        let flags = try #require(found.announcement.ix2500Status)
        #expect(flags.reserveMode == 0x1234 && flags.profileFlags == 0x10)
        #expect(flags.singleMode && !flags.cloudMode)
        let client = try IX2500Scanner(scanner: found) { request in
            #expect(request.httpMethod == "GET" && request.httpBody == nil)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            switch request.url?.absoluteString {
            case "https://192.0.2.20/api/v2/device-info?inquiry=raw&eep=parsed":
                let bytes = Array("        RICOH   ScanSnap iX2500 0V00".utf8)
                let json = """
                {"raw":{"inquiry":{"product_data":\(bytes)}},
                 "parsed":{"eep":{"count":{"total":152,"pick_roller":42,"brake_roller":17}}}}
                """
                return (Data(json.utf8), 200)
            case "https://192.0.2.20/api/v2/device-info/hardware-status?operation_code=1":
                return (Data(#"{"hardware_status":{"data_type00":[0,0,0,128]}}"#.utf8), 200)
            default:
                Issue.record("Unexpected iX2500 request")
                return (Data(), 404)
            }
        }
        let info = try await client.readInfo()
        #expect(info.inquiry.revision == "0V00")
        #expect(info.pages == 152 && info.pickRoller == 42 && info.brakeRoller == 17)
        #expect(try await client.hopperHasPaper() == false)
    }

    @Test func refusesShortOrUnauthorisedReplies() async throws {
        #expect(IX2500.Info(data: Data(#"{"raw":{"inquiry":{"product_data":[0]}}}"#.utf8)) == nil)
        #expect(IX2500.hopperHasPaper(data: Data(#"{"hardware_status":{"data_type00":[0,0,0]}}"#.utf8)) == nil)
        #expect(IX2500.hopperHasPaper(data: Data(#"{"hardware_status":{"data_type00":[0,0,0,0]}}"#.utf8)) == true)
        let client = try IX2500Scanner(scanner: scanner()) { _ in (Data(), 401) }
        await #expect(throws: ScannerError.unexpectedStatus("iX2500 HTTPS", 401)) { try await client.readInfo() }
    }

    private let connector = UUID(uuidString: "ABCDEF00-0000-4000-8000-000000000001")!

    @Test func duplexScanSavesBothSidesBeforeAcknowledgement() async throws {
        let device = WebScanner(.busyOnce)
        let client = try IX2500Scanner(scanner: scanner(protected: true)) { try await device.fetch($0) }
        await #expect(throws: ScannerError.passwordRequired) {
            try await client.scan(connector: connector) { _ in }
        }
        #expect(await device.events.isEmpty)
        let count = try await client.scan(connector: connector, deviceCode: "synthetic", profile: connector) { page in
            #expect(page.side == (page.index.isMultiple(of: 2) ? .front : .back))
            #expect(page.sheet == page.index / 2 && page.format == .jpeg)
            #expect(FujitsuUSB.jpegSize(Array(page.data))?.height == 300)
            await device.saved(page.index)
        }
        #expect(count == 4)
        #expect(await device.events == [
            "create", "lock", "register", "begin", "info1", "info1", "image1", "image2", "save0", "save1",
            "ack1", "info3", "image3", "image4", "save2", "save3", "ack3", "end", "unlock", "delete",
        ])
    }

    @Test(arguments: [WebScanner.Fault.badBack, .badSize, .feedError, .wrongSide, .failedBegin, .unauthorised])
    private func failureCancelsWithoutAcknowledging(_ fault: WebScanner.Fault) async throws {
        let device = WebScanner(fault)
        let client = try IX2500Scanner(scanner: scanner()) { try await device.fetch($0) }
        await #expect(throws: ScannerError.self) {
            try await client.scan(connector: connector) { _ in Issue.record("Invalid pair delivered") }
        }
        let events = await device.events
        #expect(!events.contains("ack1"))
        #expect(events.suffix(4) == ["cancel", "end", "unlock", "delete"])
        if fault == .unauthorised { #expect(events.filter { $0 == "info1" }.count == 1) }
    }

    @Test func lockRefusalOnlyClosesThisSession() async throws {
        let device = WebScanner(.locked)
        let client = try IX2500Scanner(scanner: scanner()) { try await device.fetch($0) }
        await #expect(throws: ScannerError.unexpectedStatus("iX2500 HTTPS lock", 409)) {
            try await client.scan(connector: connector) { _ in }
        }
        #expect(await device.events == ["create", "lock", "delete"])
    }

    @Test func cancellingInCallbackStillEndsUnlocksAndCloses() async throws {
        let device = WebScanner(.none)
        let client = try IX2500Scanner(scanner: scanner()) { try await device.fetch($0) }
        let task = Task {
            try await client.scan(connector: connector) { page in
                await device.saved(page.index)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await device.events.suffix(5) == ["save0", "cancel", "end", "unlock", "delete"])
    }

    @Test func concurrentScanCannotTakeTheSession() async throws {
        let device = WebScanner(.none)
        let client = try IX2500Scanner(scanner: scanner()) { try await device.fetch($0) }
        try await client.scan(connector: connector) { _ in
            await #expect(throws: ScannerError.alreadyScanning) {
                try await client.scan(connector: UUID()) { _ in }
            }
        }
        #expect(await device.events.filter { $0 == "create" }.count == 1)
    }

    @Test func failedSaveDoesNotDeleteThePair() async throws {
        let device = WebScanner(.none)
        let client = try IX2500Scanner(scanner: scanner()) { try await device.fetch($0) }
        await #expect(throws: CocoaError.self) {
            try await client.scan(connector: connector) { page in
                await device.saved(page.index)
                if page.side == .back { throw CocoaError(.fileWriteOutOfSpace) }
            }
        }
        #expect(await device.events.suffix(6) == ["save0", "save1", "cancel", "end", "unlock", "delete"])
    }

    @Test func failedEndStillUnlocksAndCloses() async throws {
        let device = WebScanner(.end)
        let client = try IX2500Scanner(scanner: scanner()) { try await device.fetch($0) }
        await #expect(throws: ScannerError.unexpectedStatus("iX2500 API end", 42)) {
            try await client.scan(connector: connector) { _ in }
        }
        #expect(await device.events.suffix(4) == ["ack1", "end", "unlock", "delete"])
    }

    @Test func invalidCertificateAndSessionAreRejected() async throws {
        #expect(throws: ScannerError.self) { try IX2500Scanner(scanner: scanner(), trustedCertificate: Data([0])) }
        let client = try IX2500Scanner(scanner: scanner()) { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            return (Data(#"{"session_id":"invalid\nvalue"}"#.utf8), 200)
        }
        await #expect(throws: ScannerError.unexpectedReply("iX2500 session")) {
            try await client.scan(connector: connector) { _ in }
        }
    }
}

/// Synthetic HTTPS peer. Check request shapes independently of the package's encoders.
private actor WebScanner {
    enum Fault { case none, busyOnce, badBack, badSize, feedError, wrongSide, failedBegin, unauthorised, locked, end }
    let fault: Fault
    private(set) var events: [String] = []
    private let local = "ABCDEF00000040008000000000000001"
    private let token = String(repeating: "x", count: 32)
    init(_ fault: Fault) { self.fault = fault }
    func saved(_ page: Int) { events.append("save\(page)") }

    func fetch(_ request: URLRequest) throws -> (Data, Int) {
        let url = try #require(request.url)
        #expect(url.scheme == "https" && url.host == "192.0.2.20")
        let root = "https://192.0.2.20/api/v2/"
        let scan = root + "scan-control/"
        let auth = request.value(forHTTPHeaderField: "Authorization")
        if events.isEmpty { #expect(auth == nil) } else { #expect(auth == "Bearer " + token) }
        if let body = request.httpBody {
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json; charset=UTF-8")
            let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let mode = try #require(object["mode"] as? String)
            let parameters = object["parameters"] as? [String: Any] ?? [:]
            let ack = url.absoluteString == scan + "images/"
            if !ack { events.append(mode) }
            if mode != "create" { #expect(!String(decoding: body, as: UTF8.self).contains("synthetic")) }
            if !["lock", "unlock"].contains(mode), mode != "delete" || ack {
                #expect(parameters["connector_id"] as? [String: String] == ["local_id": local])
            }
            switch mode {
            case "create":
                #expect(url.absoluteString == root + "session/")
                #expect(parameters["access_mode"] as? Int == 0 && parameters["timeout_minute"] as? Int == 1)
                #expect(parameters["password"] as? String == (fault == .busyOnce ? "synthetic" : nil))
                return (Data("{\"session_id\":\"\(token)\"}".utf8), 200)
            case "lock", "unlock":
                #expect(url.absoluteString == root + (mode == "lock" ? "init" : "term") + "-function/device/")
                let holder = try #require(parameters["occupier_info"] as? [String: Any])
                #expect(holder["local_id"] as? String == local && holder["function_type"] as? Int == 1)
                #expect(parameters["system_time"] == nil)
                if fault == .locked { return (Data(), 409) }
            case "register":
                #expect(url.absoluteString == scan + "task/")
                let task = try #require(parameters["task"] as? [String: Any])
                let streams = try #require(task["streams"] as? [String: Any])
                let modes = try #require(streams["mode_select"] as? [[String: Any]])
                let pages = modes.compactMap { $0["mode_page"] as? [Int] }
                #expect(pages.map { $0[4] } == [60, 56, 53, 58, 43])
                #expect(modes.compactMap { $0["parameter_list_length"] as? Int } == [12, 12, 12, 12, 22])
                let window = try #require(streams["set_window"] as? [String: Any])
                #expect(window["transfer_length"] as? Int == 200 && window["window_descriptor_block_length"] as? Int == 96)
                let descriptors = try #require(window["data"] as? [[String: [Int]]])
                #expect(descriptors.compactMap { $0["window_descriptor_block"]?.first } == [0, 128])
                let send = try #require((streams["send"] as? [[String: Any]])?.first)
                #expect(send["transfer_data_type"] as? Int == 131 && send["transfer_length"] as? Int == 266)
                #expect((send["data"] as? [Int])?.count == 266)
                #expect(streams["scanner_control"] as? [[String: Int]] == [["function_type": 1]])
            case "begin":
                #expect(url.absoluteString == scan)
                let info = try #require(parameters["other_info"] as? [String: Any])
                if fault == .busyOnce { #expect(info["prof_id"] as? String == local.lowercased()) }
                else { #expect(info.isEmpty) }
                if fault == .failedBegin { return (Data("{}".utf8), 200) }
                return (Data(#"{"detected":"success"}"#.utf8), 200)
            case "end", "cancel":
                #expect(url.absoluteString == scan)
                if mode == "end", fault == .end { return (Data(#"{"error_code":42}"#.utf8), 200) }
                if mode == "cancel", fault == .badBack { return (Data(), 500) }
            case "delete" where ack:
                let start = try #require(parameters["image_block_num"] as? Int)
                #expect(parameters["last_image_block_num"] as? Int == start + 1 && parameters["image_part_num"] as? Int == 0)
                events.append("ack\(start)")
            case "delete": #expect(url.absoluteString == root + "session/")
            default: Issue.record("Unexpected mode")
            }
            return (Data(), 200)
        }
        #expect(request.httpMethod == "GET")
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let block = try #require(query.first { $0.name == "image_block_num" }?.value)
        if url.lastPathComponent == "info" {
            #expect(url.absoluteString == scan + "images/info?mode=duplex&image_block_num=\(block)&local_id=\(local)")
            let first = !events.contains("info1")
            events.append("info" + block)
            if first, fault == .busyOnce { return (Data(#"{"error_code":1}"#.utf8), 500) }
            if fault == .unauthorised { return (Data(#"{"error_code":1}"#.utf8), 401) }
            let last = block == "3" || fault != .busyOnce
            let size = fault == .badSize ? [0] : [0,0,0,8,0,0,2,0,0,0,0,8,0,0,1,44]
            let json = """
            {"metadata":[{"address":{"source":"front"}},{"address":{"source":"\(fault == .wrongSide ? "front" : "back")"},
            "image":{"read80":\(size)},"other_info":{"detected":"success","end_of_scan":"\(last)",
            "multifeed":\(fault == .feedError ? 1 : 0)}}]}
            """
            return (Data(json.utf8), 200)
        }
        #expect(url.absoluteString == scan + "images?mode=0&image_block_num=\(block)&local_id=\(local)")
        events.append("image" + block)
        if fault == .badBack, block == "2" { return (Data([255, 216, 255]), 200) }
        return (syntheticPageFile(.jpeg, width: 8, height: 512), 200)
    }
}
