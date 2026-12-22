import Foundation
import ScanSnipProtocol
import ScanSnipScanner
import Testing
@testable import ScansnipSupport

private let mac: [UInt8] = [0x02, 0x53, 0x53, 0, 0, 0x01]
private let otherMAC: [UInt8] = [0x02, 0x53, 0x53, 0, 0, 0x02]

private func scanner(_ last: UInt8, model: String = "iX500", mac: [UInt8], tag: String = "VENS") throws -> DiscoveredScanner {
    var reply = [UInt8](repeating: 0, count: 164)
    reply.replaceSubrange(0..<4, with: tag.utf8)
    reply.replaceSubrange(16..<20, with: [192, 0, 2, last])
    reply.replaceSubrange(28..<34, with: mac)
    reply.replaceSubrange(40..<44, with: "Desk".utf8)
    let product = "ScanSnap " + model
    reply.replaceSubrange(104..<(104 + product.utf8.count), with: product.utf8)
    return DiscoveredScanner(announcement: try #require(VENS.Announcement(reply)), localIPv4: [192, 0, 2, 10], method: .broadcast)
}

/// Gives its scanners, or records that it was not to be asked.
private actor Browser: ScannerBrowser {
    let scanners: [DiscoveredScanner]
    private(set) var browses = 0

    init(_ scanners: [DiscoveredScanner]) { self.scanners = scanners }

    func browse(timeout: Duration, stopWhen: @escaping @Sendable (DiscoveredScanner) -> Bool) async throws -> [DiscoveredScanner] {
        browses += 1
        guard let end = scanners.firstIndex(where: stopWhen) else { return scanners }
        return Array(scanners[...end])
    }
}

/// No scanner answers at any address, and no scan or control channel may be opened.
private struct SilentAddress: VENSTransport {
    func connect(port: UInt16) async throws -> any VENSStream {
        Issue.record("a channel to a scanner was opened")
        throw ScannerError.noAnswer
    }
    func datagramSocket(port: UInt16) async throws -> any VENSDatagramSocket { throw ScannerError.noAnswer }
}

@Suite struct ScannerChoiceTests {
    private func choose(_ record: SavedScanner.Record, from scanners: [DiscoveredScanner],
                        wiFiProtocols: Set<ScanSnapModel.WiFiProtocol> = [.vens],
                        changesSettings: Bool = false) async throws -> DiscoveredScanner {
        try await savedOrOnlyScanner(record, wiFiProtocols: wiFiProtocols, changesSettings: changesSettings,
                                     transport: { _ in SilentAddress() }, browser: Browser(scanners))
    }

    @Test func theSavedScannerIsUsedAndNoOther() async throws {
        let mine = try scanner(20, mac: mac), other = try scanner(21, mac: otherMAC)
        let record = SavedScanner.Record.scanner(mine.remembered)
        for changesSettings in [false, true] {
            #expect(try await choose(record, from: [other, mine], changesSettings: changesSettings) == mine)
            await #expect(throws: ScannerChoiceError.savedScannerNotFound) {
                try await choose(record, from: [other], changesSettings: changesSettings)
            }
        }
    }

    @Test func aSavedScannerOfAnotherDialectIsStillReturnedForTheCommandToRefuse() async throws {
        let ix1500 = try scanner(22, model: "iX1500", mac: mac, tag: "ssNR")
        #expect(try await choose(.scanner(ix1500.remembered), from: [ix1500]) == ix1500)
        let ix2500 = try scanner(23, model: "iX2500", mac: mac, tag: "ssNR")
        // Not "did not answer": it may well be on. Here the tool has no such command at all.
        await #expect(throws: ScannerChoiceError.savedModelUnsupported("iX2500")) {
            try await choose(.scanner(ix2500.remembered), from: [ix2500])
        }
    }

    @Test func aRecordThatProvesNothingStopsTheCommand() async throws {
        let only = try scanner(20, mac: mac)
        let old = RememberedScanner(host: only.host, name: "Desk")
        for changesSettings in [false, true] {
            await #expect(throws: ScannerChoiceError.unverifiedRecord) {
                try await choose(.scanner(old), from: [only], changesSettings: changesSettings)
            }
            await #expect(throws: ScannerChoiceError.unreadableRecord) {
                try await choose(.unreadable, from: [only], changesSettings: changesSettings)
            }
        }
    }

    @Test func withNothingSavedOnlyTheOnlyScannerIsUsed() async throws {
        let one = try scanner(20, mac: mac), two = try scanner(21, mac: otherMAC)
        let ix1500 = try scanner(22, model: "iX1500", mac: otherMAC, tag: "ssNR")
        #expect(try await choose(.missing, from: [ix1500, one]) == one)
        await #expect(throws: ScannerChoiceError.several(["192.0.2.20", "192.0.2.21"])) {
            try await choose(.missing, from: [one, two])
        }
        await #expect(throws: ScannerChoiceError.noneFound) { try await choose(.missing, from: [ix1500]) }
    }

    @Test func aSettingIsNeverWrittenToAScannerNobodyChose() async throws {
        let browser = Browser([try scanner(20, mac: mac)])
        await #expect(throws: ScannerChoiceError.nothingSaved) {
            try await savedOrOnlyScanner(.missing, wiFiProtocols: [.vens], changesSettings: true,
                                         transport: { _ in SilentAddress() }, browser: browser)
        }
        #expect(await browser.browses == 0)
    }

    @Test func messagesNameNoMACAddress() throws {
        let errors: [ScannerChoiceError] = [.savedScannerNotFound, .savedModelUnsupported("iX2500"), .unreadableRecord,
                                            .unverifiedRecord, .nothingSaved, .noneFound, .several(["192.0.2.20"])]
        for error in errors { #expect(!"\(error)".isEmpty && !"\(error)".contains("02:53")) }
    }
}

@Suite struct SavedScannerFileTests {
    let scratch = Scratch()
    private var saved: SavedScanner { SavedScanner(file: scratch.url.appending(path: "scansnip/scanner.json")) }

    @Test func aMissingFileIsNotAnUnreadableOne() throws {
        #expect(saved.read() == .missing)
        try FileManager.default.createDirectory(at: saved.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        for text in ["", "{", "[]", #"{"name":"Desk"}"#] {
            try Data(text.utf8).write(to: saved.file)
            #expect(saved.read() == .unreadable)
        }
    }

    @Test func aSavedScannerIsReadBackWithItsIdentity() throws {
        let found = try scanner(20, mac: mac)
        #expect(try saved.save(found, givenByAddress: true))
        #expect(saved.read() == .scanner(RememberedScanner(host: "192.0.2.20", name: "Desk",
                                                           identity: ScannerIdentity(model: .iX500, macAddress: mac))))
    }

    @Test func onlyAScannerTheUserChoseIsSaved() throws {
        // The only one that answered a search, which `power-off --set` would then write to.
        let only = try scanner(20, mac: mac)
        #expect(try !saved.save(only, givenByAddress: false))
        #expect(saved.read() == .missing)
        // The saved scanner, found again at another address, and not another one.
        try saved.save(only, givenByAddress: true)
        #expect(try saved.save(scanner(30, mac: mac), givenByAddress: false))
        #expect(try !saved.save(scanner(40, mac: otherMAC), givenByAddress: false))
        #expect(saved.read() == .scanner(try scanner(30, mac: mac).remembered))
        // Another one, given by its address, replaces it.
        try saved.save(scanner(40, mac: otherMAC), givenByAddress: true)
        #expect(saved.read() == .scanner(try scanner(40, mac: otherMAC).remembered))
    }

    @Test func aSearchTakesNoScannerInPlaceOfTheSavedOne() throws {
        let mine = try scanner(20, mac: mac), other = try scanner(21, mac: otherMAC)
        let saved = SavedScanner.Record.scanner(mine.remembered)
        #expect(saved.choice(among: [other, mine]) == mine)
        #expect(saved.choice(among: [other]) == nil)
        // Records that show a scanner was chosen, and not which one.
        #expect(SavedScanner.Record.unreadable.choice(among: [other]) == nil)
        #expect(SavedScanner.Record.scanner(RememberedScanner(host: "192.0.2.21", name: "Desk")).choice(among: [other]) == nil)
        // With nothing saved, the only one.
        #expect(SavedScanner.Record.missing.choice(among: [other]) == other)
        #expect(SavedScanner.Record.missing.choice(among: [other, mine]) == nil)
        #expect(SavedScanner.Record.missing.choice(among: []) == nil)
    }

    @Test func storedBytesThatCannotBeReadAreNotNothing() throws {
        let mine = try scanner(20, mac: mac).remembered
        #expect(SavedScanner.Record(nil) == .missing)
        #expect(SavedScanner.Record(Data()) == .unreadable)
        #expect(SavedScanner.Record(Data("{".utf8)) == .unreadable)
        #expect(SavedScanner.Record(try JSONEncoder().encode(mine)) == .scanner(mine))
    }
}
