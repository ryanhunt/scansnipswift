import Foundation
import Testing
@testable import ScanSnipProtocol

/// A tile's scan settings (`scan_info`) as the iX1500's panel reports them, and what each means for a scan. The reply
/// is written by hand in the shape the scanner sent on 2026-12-13 (simplex and black and white chosen on the panel),
/// with made-up IDs.
struct SSNRTileSettingsTests {
    static let reply = Data("""
        {"profiles": [{"prof_id": "0123456789ABCDEF0123456789ABCD01", "prof_name": "Desk",
          "user_id": "0123456789ABCDEF0123456789ABCDEF", "icon_id": 7, "color_id": 4, "disp_order": 1,
          "feed": "normal", "classification_type": 1,
          "scan_info": [{"service_name": "", "doc_type": "document", "color_mode": "monochrome",
                         "color_mode_select": ["auto", "color", "gray", "monochrome"], "paper_handling": "single",
                         "paper_handling_select": ["both", "single"], "resolution": "auto",
                         "resolution_select": ["auto", "normal", "fine", "superfine", "excellent"], "long_page": true}]}],
         "version": 3}
        """.utf8)

    @Test func readsThePanelsChoiceFromTheTile() throws {
        let profile = try #require(try JSONDecoder().decode(SSNR.ProfileList.self, from: Self.reply).profiles.first)
        #expect(profile.scanSettings == SSNR.ScanSettings(colorMode: .blackAndWhite, sides: .front, quality: .automatic))
    }

    @Test func prefersTheDocumentEntryAndKeepsUnknownValuesOut() throws {
        let json = Data("""
            {"prof_id": "A", "prof_name": "B", "user_id": "C",
             "scan_info": [{"doc_type": "card", "color_mode": "color", "paper_handling": "both", "resolution": "excellent"},
                           {"doc_type": "document", "color_mode": "sepia", "paper_handling": "single", "resolution": "fine"}]}
            """.utf8)
        let profile = try JSONDecoder().decode(SSNR.Profile.self, from: json)
        #expect(profile.scanSettings == SSNR.ScanSettings(colorMode: nil, sides: .front, quality: .better))
        // A tile without scan_info has no settings.
        let bare = try JSONDecoder().decode(SSNR.Profile.self, from: Data(#"{"prof_id": "A", "prof_name": "B", "user_id": "C"}"#.utf8))
        #expect(bare.scanSettings == nil)
    }

    /// PFU's levels: Normal 150 (300 in black and white), Better 200 (400), Best 300 (600), Excellent 600 (1200,
    /// which the iX1500 does not make, so 600).
    @Test func qualityLevelsGivePFUsResolutions() {
        let levels: [SSNR.ScanSettings.Quality] = [.normal, .better, .best, .excellent]
        #expect(levels.map { $0.resolution(blackAndWhite: false) } == [150, 200, 300, 600])
        #expect(levels.map { $0.resolution(blackAndWhite: true) } == [300, 400, 600, 600])
        #expect(SSNR.ScanSettings.Quality.automatic.resolution(blackAndWhite: false) == nil)
    }

    @Test func overWiFiBlackAndWhiteAtAnAutomaticLevelDoublesTheAppsResolution() {
        let app = VENS.ScanParameters(resolution: 300, pageSize: .longPage)
        let settings = SSNR.ScanSettings(colorMode: .blackAndWhite, sides: .front, quality: .automatic)
        let followed = settings.applied(to: app)
        #expect(followed.parameters.colorMode == .blackAndWhite)
        #expect(followed.parameters.resolution == 600)
        #expect(followed.parameters.pageSize == .longPage)
        #expect(followed.includeBacks == false)
        // 150 dpi colour is 300 in black and white, 200 is 400.
        #expect(settings.applied(to: VENS.ScanParameters(resolution: 150, pageSize: .automatic)).parameters.resolution == 300)
        #expect(settings.applied(to: VENS.ScanParameters(resolution: 200, pageSize: .automatic)).parameters.resolution == 400)
    }

    @Test func overWiFiColourFromBlackAndWhiteHalvesTheResolutionUnlessALevelIsChosen() {
        var app = VENS.ScanParameters(resolution: 400, pageSize: .automatic)
        app.colorMode = .blackAndWhite
        let automatic = SSNR.ScanSettings(colorMode: .color, sides: .both, quality: .automatic)
        #expect(automatic.applied(to: app).parameters.colorMode == .color)
        #expect(automatic.applied(to: app).parameters.resolution == 200)
        #expect(automatic.applied(to: app).includeBacks == true)
        let best = SSNR.ScanSettings(colorMode: .color, sides: nil, quality: .best)
        #expect(best.applied(to: app).parameters.resolution == 300)
        #expect(best.applied(to: app).includeBacks == nil)
    }

    /// Grey has no Wi-Fi mode and automatic keeps the app's; a combination the scanner does not take keeps the app's
    /// settings whole.
    @Test func overWiFiGreyAutomaticAndInvalidKeepTheApps() {
        let app = VENS.ScanParameters(resolution: 200, pageSize: .automatic)
        #expect(SSNR.ScanSettings(colorMode: .gray, sides: nil, quality: nil).applied(to: app).parameters == app)
        #expect(SSNR.ScanSettings(colorMode: .automatic, sides: nil, quality: .automatic).applied(to: app).parameters == app)
        let fixed = VENS.ScanParameters(resolution: 300, pageSize: .a4)
        // Black and white needs the automatic size or a long page.
        #expect(SSNR.ScanSettings(colorMode: .blackAndWhite, sides: nil, quality: nil).applied(to: fixed).parameters == fixed)
    }
}

/// Tiles written with the app's settings, so the panel shows them; and the level for an app's resolution.
@Suite struct SSNRTileWriteSettingsTests {
    private func scanInfo(_ profiles: [SSNR.PanelProfile]) throws -> [[String: Any]] {
        let body = SSNR.profileWriteJSON(userName: "Desk", userID: "FEDCBA9876543210FEDCBA9876543210",
                                         hostID: "02aabbccddee0000", colorID: 2, hostAddress: "192.0.2.20",
                                         selection: SSNR.ProfileList.Selection(id: "02aabbccddee0000", kind: 1),
                                         profiles: profiles)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(body)) as? [String: Any])
        let written = try #require(object["profiles"] as? [[String: Any]])
        return try written.map { try #require(($0["scan_info"] as? [[String: Any]])?.first) }
    }

    @Test func aTileIsWrittenWithItsSettings() throws {
        let tiles = [
            SSNR.PanelProfile(id: "0123456789ABCDEF0123456789ABCD01", name: "Grey", iconID: 68,
                              scanSettings: SSNR.ScanSettings(colorMode: .gray, sides: .front, quality: .excellent)),
            // Only the colour given: the rest is the template's.
            SSNR.PanelProfile(id: "0123456789ABCDEF0123456789ABCD02", name: "Mono", iconID: 69,
                              scanSettings: SSNR.ScanSettings(colorMode: .blackAndWhite, sides: nil, quality: nil)),
            SSNR.PanelProfile(id: "0123456789ABCDEF0123456789ABCD03", name: "Plain", iconID: 70),
        ]
        let entries = try scanInfo(tiles)
        #expect(entries.map { $0["color_mode"] as? String } == ["gray", "monochrome", "auto"])
        #expect(entries.map { $0["paper_handling"] as? String } == ["single", "both", "both"])
        #expect(entries.map { $0["resolution"] as? String } == ["excellent", "auto", "auto"])
        // The choices offered on the panel stay as Home writes them.
        #expect(entries.allSatisfy { ($0["resolution_select"] as? [String])?.count == 5 })
    }

    @Test func explicitAutoRequiresAMatchWhileNilIgnoresTheField() {
        let existing = SSNR.ScanSettings(colorMode: .gray, sides: .both, quality: .best)
        let unspecified = SSNR.ScanSettings(colorMode: nil, sides: .both, quality: nil)
        let autoColour = SSNR.ScanSettings(colorMode: .automatic, sides: .both, quality: nil)
        let autoQuality = SSNR.ScanSettings(colorMode: nil, sides: .both, quality: .automatic)
        let bothAuto = SSNR.ScanSettings(colorMode: .automatic, sides: .both, quality: .automatic)

        #expect(!SSNR.settingsDiffer(existing, unspecified))
        #expect(SSNR.settingsDiffer(existing, autoColour))
        #expect(SSNR.settingsDiffer(existing, autoQuality))
        #expect(!SSNR.settingsDiffer(bothAuto, autoColour))
        #expect(!SSNR.settingsDiffer(bothAuto, autoQuality))
    }

    @Test func anExplicitAutoIsWrittenAsAuto() throws {
        let tile = SSNR.PanelProfile(id: "0123456789ABCDEF0123456789ABCD01", name: "Auto", iconID: 68,
                                     scanSettings: SSNR.ScanSettings(colorMode: .automatic, sides: .both, quality: .automatic))
        let entry = try #require(try scanInfo([tile]).first)
        #expect(entry["color_mode"] as? String == "auto")
        #expect(entry["resolution"] as? String == "auto")
        // Every colour mode and quality the panel offers is one the tile can be written with.
        let modes = ["auto", "color", "gray", "monochrome"]
        let qualities = ["auto", "normal", "fine", "superfine", "excellent"]
        #expect(entry["color_mode_select"] as? [String] == modes)
        #expect(entry["resolution_select"] as? [String] == qualities)
        #expect(modes.allSatisfy { SSNR.ScanSettings.ColorMode(rawValue: $0) != nil })
        #expect(qualities.allSatisfy { SSNR.ScanSettings.Quality(rawValue: $0) != nil })
    }

    @Test func anAppsResolutionGivesItsLevel() {
        typealias Quality = SSNR.ScanSettings.Quality
        #expect([150, 200, 300, 600].map { Quality(resolution: $0, blackAndWhite: false) }
                == [.normal, .better, .best, .excellent])
        #expect([300, 400, 600].map { Quality(resolution: $0, blackAndWhite: true) } == [.normal, .better, .best])
        #expect(Quality(resolution: 150, blackAndWhite: true) == nil)
        #expect(Quality(resolution: 400, blackAndWhite: false) == nil)
    }
}

/// `SSNR.buttonScanParameters`: what a press or hold on a tile scans over Wi-Fi.
@Suite struct SSNRButtonScanParametersTests {
    private let app = VENS.ScanParameters(resolution: 600, pageSize: .automatic)

    @Test func aHoldIsALongPageAt300WhenTheAppScansAt600() {
        let hold = SSNR.buttonScanParameters(app, includeBacks: true, held: true)
        #expect(hold.parameters.pageSize == .longPage && hold.parameters.resolution == 300)
        // A press at 600 goes at the automatic size, uncropped.
        let press = SSNR.buttonScanParameters(app, includeBacks: true, held: false)
        #expect(press.parameters.pageSize == .automatic && press.parameters.resolution == 600)
        #expect(!press.parameters.cropsToPaper)
    }

    /// The tile written Excellent (600 dpi) used to undo the hold's fallback: a long sheet then went at the automatic
    /// size and jammed.
    @Test func aTileAt600KeepsTheHoldALongPageAt300() {
        let excellent = SSNR.ScanSettings(colorMode: .color, sides: .front, quality: .excellent)
        let hold = SSNR.buttonScanParameters(app, includeBacks: true, held: true, tile: excellent)
        #expect(hold.parameters.pageSize == .longPage)
        #expect(hold.parameters.resolution == 300)
        #expect(hold.includeBacks == false)
        let press = SSNR.buttonScanParameters(VENS.ScanParameters(resolution: 300, pageSize: .automatic),
                                              includeBacks: true, held: false, tile: excellent)
        #expect(press.parameters.resolution == 600 && press.parameters.pageSize == .automatic)
    }

    @Test func blackAndWhiteHoldsKeepTheirResolution() {
        let mono = SSNR.ScanSettings(colorMode: .blackAndWhite, sides: nil, quality: .best)
        let hold = SSNR.buttonScanParameters(VENS.ScanParameters(resolution: 300, pageSize: .automatic),
                                             includeBacks: true, held: true, tile: mono)
        #expect(hold.parameters.colorMode == .blackAndWhite && hold.parameters.resolution == 600)
        #expect(hold.parameters.pageSize == .longPage)
    }

    @Test func anOnHoldIsScannedAsGiven() {
        let onHold = VENS.ScanParameters(resolution: 200, pageSize: .a4)
        let hold = SSNR.buttonScanParameters(app, includeBacks: false, held: true, onHold: onHold)
        #expect(hold.parameters == onHold && !hold.includeBacks)
    }
}
