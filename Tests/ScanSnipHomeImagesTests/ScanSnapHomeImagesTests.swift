#if os(macOS)
import Foundation
import Testing
import ScanSnipProtocol
@testable import ScanSnipHomeImages

@Suite struct ScanSnapHomeImagesTests {
    @Test func assetNames() {
        // Home 4.2's names: icn_iX500_s and ix500 in Assets.car, ix500.png in SshResident.app.
        #expect(ScanSnapHomeImages.assetName(.listIcon, model: "iX500") == "icn_iX500_s")
        #expect(ScanSnapHomeImages.assetName(.listIcon, model: "ScanSnap iX1500  ") == "icn_iX1500_s")
        #expect(ScanSnapHomeImages.assetName(.listIcon, model: "S1300") == "icn_S1300_s")
        #expect(ScanSnapHomeImages.assetName(.picture, model: "iX100") == "ix100")
        #expect(ScanSnapHomeImages.assetName(.picture, model: "ScanSnap S1100") == "s1100")
    }

    @Test func missingApp() {
        let nowhere = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID()).app")
        #expect(ScanSnapHomeImages(appURL: nowhere) == nil)
    }

    /// A stand-in app holding only the iX500's picture file.
    @Test func pictureFileInStandInApp() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("Home-\(UUID()).app")
        defer { try? FileManager.default.removeItem(at: app) }
        let resources = app.appendingPathComponent("Contents/Helpers/SshResident.app/Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data("<plist/>".utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: resources.appendingPathComponent("ix500.png"))

        let home = try #require(ScanSnapHomeImages(appURL: app))
        #expect(home.pictureFile(model: .iX500)?.lastPathComponent == "ix500.png")
        #expect(home.pictureFile(model: "ScanSnap iX500") == home.pictureFile(model: .iX500))
        #expect(home.pictureFile(model: .iX100) == nil)
        #expect(home.image(.listIcon, model: .iX500) == nil)
    }

    /// Only where ScanSnap Home is installed, as on the maintainer's Mac.
    @Test(.enabled(if: ScanSnapHomeImages() != nil)) func installedHome() throws {
        let home = try #require(ScanSnapHomeImages())
        // The checked models; Home 4.2 lacks some pictures for the others (the iX500 EE has none at all).
        for model in ScanSnapModel.checked {
            #expect(home.pictureFile(model: model) != nil, "\(model)")
            #expect(home.image(.listIcon, model: model)?.size == NSSize(width: 25, height: 25), "\(model)")
            #expect(home.image(.picture, model: model) != nil, "\(model)")
        }
        #expect(home.image(.listIcon, model: "iX9999") == nil)
    }
}
#endif
