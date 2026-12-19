import Testing
@testable import ScanSnipProtocol

@Suite struct SenseTests {
    private func sense(key: UInt8, code: UInt8 = 0, qualifier: UInt8 = 0, flags: UInt8 = 0) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 18)
        data[0] = 0x70
        data[2] = flags | key
        data[12] = code
        data[13] = qualifier
        return data
    }

    @Test func endOfImageFromIX100() throws {
        // REQUEST SENSE after an iX100 image read over Wi-Fi: no sense key, end of medium and incorrect
        // length, and the information field holds the residual: 0x40000 asked - 77,693 sent = 0x2D083.
        let data: [UInt8] = [0xF0, 0x00, 0x60, 0x00, 0x02, 0xD0, 0x83, 0x0A] + [UInt8](repeating: 0, count: 10)
        let sense = try #require(SCSISense(data))
        #expect(sense.key == 0)
        #expect(sense.endOfMedium && sense.incorrectLength)
        #expect(sense.information == 0x2D083)
        #expect(sense.paperProblem == nil)
    }

    @Test func paperProblems() throws {
        #expect(try #require(SCSISense(sense(key: 3, code: 0x80, qualifier: 0x03))).paperProblem == .feederEmpty)
        #expect(try #require(SCSISense(sense(key: 3, code: 0x80, qualifier: 0x01))).paperProblem == .jam)
        #expect(try #require(SCSISense(sense(key: 3, code: 0x80, qualifier: 0x07))).paperProblem == .doubleFeed)
        #expect(try #require(SCSISense(sense(key: 3, code: 0x80, qualifier: 0x33))).paperProblem == .heldByCloudOrMobile)
        #expect(try #require(SCSISense(sense(key: 3, code: 0x80, qualifier: 0x09))).paperProblem == .other(9))
        #expect(try #require(SCSISense(sense(key: 5, code: 0x20))).paperProblem == nil)
        #expect(try #require(SCSISense(sense(key: 5, code: 0x20))).description == "sense 05/20/00")
    }

    @Test func endOfImage() throws {
        var data = sense(key: 0, flags: 0x40 | 0x20)
        data.replaceSubrange(3..<7, with: [0, 0, 0x01, 0x00])
        let end = try #require(SCSISense(data))
        #expect(end.endOfMedium)
        #expect(end.incorrectLength)
        #expect(end.information == 256)
        #expect(end.paperProblem == nil)
        #expect(SCSISense(Array(data.prefix(10))) == nil)
    }
}

@Suite struct ModelTests {
    @Test func ricohVariantsMatchOnlyTheirOwnVendor() {
        #expect(Set(ScanSnapModel.allUSBProductIDs).count == ScanSnapModel.allUSBProductIDs.count)
        let variants = zip([UInt16(0x03C8), 0x03C9, 0x03CA, 0x03CB], ["iX110", "iX1300", "iX1400", "iX1600"])
        for (id, name) in variants {
            #expect(ScanSnapModel.matching(usbVendorID: 0x05CA, productID: id)?.name == name)
            #expect(ScanSnapModel.matching(name: name.lowercased())?.usbIDs.map(\.productID).contains(id) == true)
            #expect(ScanSnapModel.matching(usbVendorID: 0x04C5, productID: id) == nil)
        }
        #expect(ScanSnapModel.matching(inquiryProduct: "ScanSnap iX110")?.usbSequence == .iX100)
    }

    @Test func usbLookup() {
        #expect(ScanSnapModel.matching(usbVendorID: 0x04C5, productID: 0x132B) == .iX500)
        #expect(ScanSnapModel.matching(usbVendorID: 0x04C5, productID: 0x13F3) == .iX500EE)
        #expect(ScanSnapModel.matching(usbVendorID: 0x04C5, productID: 0x162C) == .iX1300)
        #expect(ScanSnapModel.matching(usbVendorID: 0x04C5, productID: 0x1630) == .iX1400)
        #expect(ScanSnapModel.matching(usbVendorID: 0x04C5, productID: 0x1632) == .iX1600)
        // Both new models use Ricoh's vendor ID.
        #expect(ScanSnapModel.matching(usbVendorID: 0x05CA, productID: 0x031A) == .iX2500)
        #expect(ScanSnapModel.matching(usbVendorID: 0x04C5, productID: 0x031A) == nil)
        #expect(ScanSnapModel.matching(usbVendorID: 0x05CA, productID: 0x03E3) == .iX2400)
        #expect(ScanSnapModel.matching(usbVendorID: 0x04C5, productID: 0x03E3) == nil)
        #expect(ScanSnapModel.matching(usbVendorID: 0x04C5, productID: 0x13F4) == .iX100)
        #expect(ScanSnapModel.matching(usbVendorID: 0x04C5, productID: 0x159F) == .iX1500)
        #expect(ScanSnapModel.matching(usbVendorID: 0x04C5, productID: 0x1234) == nil)
        #expect(ScanSnapModel.matching(usbVendorID: 0x04B8, productID: 0x132B) == nil)
    }

    @Test func announcedModelLookup() {
        #expect(ScanSnapModel.matching(announcedModel: "ScanSnap iX500  ") == .iX500)
        #expect(ScanSnapModel.matching(announcedModel: "ScanSnap iX100") == .iX100)
        #expect(ScanSnapModel.matching(announcedModel: "ScanSnap iX1500 ") == .iX1500)
        #expect(ScanSnapModel.matching(announcedModel: "ScanSnap iX1600") == .iX1600)
        #expect(ScanSnapModel.matching(announcedModel: "ScanSnap iX9000") == nil)
        #expect(ScanSnapModel.matching(announcedModel: "iX500") == nil)
    }

    @Test func nameLookup() {
        #expect(ScanSnapModel.matching(name: "ix500") == .iX500)
        #expect(ScanSnapModel.matching(name: "iX100") == .iX100)
        #expect(ScanSnapModel.matching(name: "ScanSnap IX100 ") == .iX100)
        #expect(ScanSnapModel.matching(name: "ix1500") == .iX1500)
        #expect(ScanSnapModel.matching(name: "ix1600") == .iX1600)
        #expect(ScanSnapModel.matching(name: "ix500 ee") == .iX500EE)
        #expect(ScanSnapModel.matching(name: "ScanSnap iX500  EE") == .iX500EE)
        #expect(ScanSnapModel.matching(name: "ix9000") == nil)
        #expect(ScanSnapModel.matching(name: "ScanSnap") == nil)
        #expect(ScanSnapModel.matching(name: "") == nil)
    }

    @Test func capabilities() {
        #expect(ScanSnapModel.iX500.duplex && ScanSnapModel.iX500.sheetFeeder)
        #expect(!ScanSnapModel.iX100.duplex && !ScanSnapModel.iX100.sheetFeeder)
        #expect(ScanSnapModel.iX500.wiFi == .vens)
        #expect(ScanSnapModel.iX100.wiFi == .vens)
        #expect(ScanSnapModel.iX1500.duplex && ScanSnapModel.iX1500.sheetFeeder)
        #expect(ScanSnapModel.iX1500.wiFi == .ssnr)
        // All three scan over USB (the iX1500 since 2026-12-06, with the iX500's sequence).
        #expect(ScanSnapModel.iX500.supportsUSB && ScanSnapModel.iX100.supportsUSB && ScanSnapModel.iX1500.supportsUSB)
        #expect(ScanSnapModel.usb == [.iX500, .iX100, .iX1500, .iX500EE, .iX1600, .iX1400, .iX1300, .s1500, .s510, .s500, .iX2400, .iX2500, .iX110])
        #expect(ScanSnapModel.usb.flatMap(\.usbProductIDs).contains(0x159F))
        // ScanSnap Manager's help: the iX500's roller set every 200,000 sheets; the iX100 has no consumables.
        #expect(ScanSnapModel.iX500.rollerSetReplacementSheets == 200_000)
        #expect(ScanSnapModel.iX100.rollerSetReplacementSheets == nil)
    }

    /// Only the three models run on hardware are checked; the rest carry a warning naming their public basis.
    @Test func hardwareChecks() {
        #expect(ScanSnapModel.checked == [.iX500, .iX100, .iX1500])
        #expect(ScanSnapModel.all.filter(\.isCheckedOnHardware) == ScanSnapModel.checked)
        for model in ScanSnapModel.checked { #expect(model.untestedWarning == nil, "\(model.name)") }
        for model in [ScanSnapModel.iX500EE, .iX1600, .iX1400, .iX1300, .iX2400, .iX2500, .iX110] {
            #expect(!model.isCheckedOnHardware)
            let warning = model.untestedWarning ?? ""
            #expect(warning.hasPrefix("ScanSnap \(model.name) has not been checked on hardware"), "\(model.name)")
            guard case .untested(let basis) = model.hardwareCheck else { Issue.record(); continue }
            #expect(!basis.isEmpty && warning.contains(basis))
        }
    }

    /// Each untested model takes the sequence of the checked model it resembles; those with unknown commands none.
    @Test func untestedModelsBorrowACheckedSequence() {
        #expect(ScanSnapModel.iX500.usbSequence == .duplexJPEG && ScanSnapModel.iX1500.usbSequence == .duplexJPEG)
        #expect(ScanSnapModel.iX100.usbSequence == .iX100)
        for model in [ScanSnapModel.iX500EE, .iX1600, .iX1400, .iX1300] { #expect(model.usbSequence == .duplexJPEG) }
        #expect(ScanSnapModel.iX2400.usbSequence == .duplexJPEG && ScanSnapModel.iX2500.usbSequence == .duplexJPEG)
        // Over Wi-Fi the iX1600 speaks the iX1500's dialect; the iX2500 has a separate web API.
        #expect(ScanSnapModel.iX1600.wiFi == .ssnr)
        #expect(ScanSnapModel.iX1300.wiFi == .undocumented && ScanSnapModel.iX2500.wiFi == .iX2500)
        #expect(ScanSnapModel.iX1400.wiFi == nil && ScanSnapModel.iX2400.wiFi == nil)
        // Touch panels, whose Scan button over USB is refused.
        #expect(ScanSnapModel.all.filter(\.touchPanel) == [.iX1500, .iX1600, .iX2500])
        // The iX1500 picks the next sheet early (2026-12-06); its siblings are assumed to.
        #expect(ScanSnapModel.all.filter(\.picksNextSheetEarly) == [.iX1500, .iX1600, .iX1400, .iX2400, .iX2500])
    }
}
