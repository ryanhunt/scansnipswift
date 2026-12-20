import Foundation
import Testing
import ScanSnipProtocol
import ScanSnipScanner
@testable import ScanSnipUSB

// The iX1500's touch panel over USB, against `SimulatedPanel`: the calls and MODE SELECT page `2C` values ScanSnap
// Home for Windows sent (captures of 2026-12-07). Made-up identities: a locally administered MAC, invented IDs.

private let identity = IX1500Scanner.Identity(mac: [0x02, 0x10, 0x20, 0x30, 0x40, 0x50],
                                              userID: "0123456789ABCDEF0123456789ABCDEF", hostPort: 55266,
                                              name: "Desk", colorID: 4)
private let ourHostID = SSNR.hostIDText(mac: identity.mac)
private let homeHostID = "0000a1b2c3d4e5f6"
private let ourTile = SSNR.PanelProfile(id: "0123456789ABCDEF0123456789ABCD01", name: "Desk", iconID: 69)
private let homeTile = SimulatedIX500.Tile(id: "FEDCBA9876543210FEDCBA9876543201", name: "Home",
                                           userID: "FEDCBA9876543210FEDCBA9876543210")
private let ourPanelTile = SimulatedIX500.Tile(id: ourTile.id, name: ourTile.name, userID: identity.userID)

@Suite struct USBPanelTests {
    private func device(listed: Bool = true, chosen: String = ourHostID, sheets: [Int] = [40]) async -> SimulatedIX500 {
        let device = SimulatedIX500(sheets: sheets, product: "ScanSnap iX1500", revision: "AB00")
        var users = [SimulatedPanel.User(name: "Home", hostID: homeHostID)]
        if listed { users.append(SimulatedPanel.User(name: "Desk", hostID: ourHostID, colorID: 4)) }
        var panel = SimulatedPanel(users: users, chosen: chosen)
        if chosen == homeHostID {
            panel.profiles = [SimulatedPanel.tile(id: homeTile.id, name: homeTile.name, userID: homeTile.userID)]
        }
        await device.setPanel(panel)
        return device
    }

    private func scanner(_ device: SimulatedIX500, panelUser: Bool = true,
                         user: USBScanner.PanelUser = .init(identity: identity, profiles: [ourTile])) -> USBScanner {
        var configuration = USBScanner.Configuration(resolution: 150)
        configuration.pollInterval = .milliseconds(1)
        configuration.buttonPollInterval = .milliseconds(1)
        configuration.buttonSheetTimeout = patience
        if panelUser { configuration.panelUser = user }
        return USBScanner(channel: device, configuration: configuration)
    }

    private func name(_ event: USBScanner.StandbyEvent) -> String? {
        switch event {
        case .standingBy: "standing by"
        case .hardwareStatus, .recovered: nil
        case .button(let button): "\(button)"
        case .scanStarted(let longPage): longPage ? "long scan" : "scan"
        case .page(let page): "page \(page.sheet) \(page.side)"
        case .scanEnded(let error): error.map { "ended: \($0)" } ?? "ended"
        case .panelUserChosen(let ours): ours ? "ours chosen" : "other chosen"
        case .profilesWritten: "profiles written"
        case .tile(let profile): "tile \(profile?.name ?? "none")"
        }
    }

    /// Stands by until `done`, calling `react` on each event; then drops the stream and waits for the clean-up.
    private func standby(_ scanner: USBScanner, react: (USBScanner.StandbyEvent) async -> Void = { _ in },
                         until done: ([USBScanner.StandbyEvent]) -> Bool) async throws -> [USBScanner.StandbyEvent] {
        var events: [USBScanner.StandbyEvent] = []
        for try await event in await scanner.standby() {
            events.append(event)
            await react(event)
            if done(events) { break }
        }
        await scanner.waitUntilIdle()
        return events
    }

    private func calls(_ device: SimulatedIX500) async -> [UInt16] { await device.panelCalls }

    /// The first profile list written to the panel.
    private func firstWrite(_ device: SimulatedIX500) async throws -> [String: Any] {
        let data = try #require(await device.panelWrites.first)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func readingThePanelWritesNothing() async throws {
        let device = await device(chosen: homeHostID)
        let reading = try await scanner(device, panelUser: false).readPanel()
        #expect(reading.profiles.users?.users.map(\.name) == ["Home", "Desk"])
        #expect(reading.profiles.users?.select?.id == homeHostID)
        #expect(reading.profiles.profiles.map(\.name) == ["Home"])
        #expect(reading.chosenHostID == [0x00, 0x00, 0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6])
        #expect(reading.panel == .idle)
        #expect(await calls(device) == [0x0100])
        #expect(await device.panelModes.isEmpty)
    }

    @Test func ix2500NeverWritesPanelProfilesEvenWithAnIdentity() async throws {
        let device = SimulatedIX500(sheets: [], product: "ScanSnap iX2500", revision: "0V00")
        let scanner = scanner(device)
        await #expect(throws: ScannerError.self) { _ = try await scanner.addPanelUser() }
        await #expect(throws: ScannerError.self) { _ = try await scanner.updatePanelUser() }
        await #expect(throws: ScannerError.self) { _ = try await scanner.removePanelUser() }
        await #expect(throws: ScannerError.self) {
            for try await _ in await scanner.standby() {}
        }
        #expect(await !device.opcodes.contains(0x1D))
        #expect(await device.panelModes.isEmpty)
    }

    @Test func readingThePanelOfAScannerWithoutOneIsRefused() async throws {
        let device = SimulatedIX500(sheets: [])
        await #expect(throws: ScannerError.self) { try await scanner(device).readPanel() }
        #expect(await !device.opcodes.contains(0x1D))
    }

    @Test func addingTheUserWritesItAndLeavesTheChosenOne() async throws {
        let device = await device(listed: false, chosen: homeHostID)
        #expect(try await scanner(device).addPanelUser() == .added)
        // Home's way in, a read, the write, a check, Home's way out.
        #expect(await calls(device) == [0x0700, 0x0210, 0x0100, 0x0110, 0x0100, 0x0410])
        #expect(await device.panelModes == [0x06, 0x07, 0x16, 0x17, 0x06, 0x07])
        let written = try await firstWrite(device)
        let users = (written["conn_user"] as? [String: Any])?["users"] as? [[String: Any]]
        #expect(users?.compactMap { $0["host_id"] as? String } == [homeHostID, ourHostID])
        #expect(((written["conn_user"] as? [String: Any])?["select"] as? [String: Any])?["id"] as? String == homeHostID)
        // The chosen user's tiles stay; ours are not written while another user is chosen.
        #expect((written["profiles"] as? [[String: Any]])?.compactMap { $0["prof_name"] as? String } == ["Home"])
    }

    @Test func aUserAlreadyListedIsNotWrittenAgain() async throws {
        let device = await device(listed: true, chosen: homeHostID)
        #expect(try await scanner(device).addPanelUser() == .alreadyAdded)
        #expect(await !calls(device).contains(0x0110))
        #expect(await calls(device).last == 0x0410)
    }

    @Test func writesBoundedNamesOnAddStandbyAndUpdate() async throws {
        let device = await device(listed: false, chosen: homeHostID)
        var user = USBScanner.PanelUser(identity: identity, profiles: [ourTile])
        user.identity.name = "ChockaDocs - Alex’s MacBook Air"
        user.profiles[0].name = String(repeating: "é", count: 30) + " [A1]"
        let initial = scanner(device, user: user)
        #expect(try await initial.addPanelUser() == .added)
        let added = try await firstWrite(device)
        #expect(writtenUser(added)?["name"] as? String == "ChockaDocs - Alexs MacBook Ai")
        #expect((added["profiles"] as? [[String: Any]])?.compactMap { $0["prof_id"] as? String } == [homeTile.id])

        await device.choose(hostID: ourHostID)
        let events = try await standby(initial, until: { $0.compactMap(name).contains("ours chosen") })
        #expect(events.compactMap(name).contains("profiles written"))
        let standbyWrite = try #require(await device.panelWrites.last)
        let written = try JSONDecoder().decode(SSNR.ProfileList.self, from: standbyWrite)
        #expect(written.profiles.map(\.name) == [String(repeating: "é", count: 12) + " [A1]"])
        #expect(written.profiles.map(\.userName) == ["ChockaDocs - Alexs MacBook Ai"])
        #expect(written.profiles.map(\.userID) == [identity.userID])
        #expect(written.profiles.map(\.id) == [ourTile.id])

        user.identity.name = "   '‘’   "
        user.profiles[0].name = "Alex's\tnew tile"
        user.profiles[0].description = String(repeating: "x", count: 47) + "\" extra"
        let renamed = scanner(device, user: user)
        #expect(try await renamed.updatePanelUser() == .updated)
        let updateWrite = try #require(await device.panelWrites.last)
        let updated = try JSONDecoder().decode(SSNR.ProfileList.self, from: updateWrite)
        #expect(updated.users?.users.map(\.name) == ["Home", "ScanSnip"])
        #expect(updated.profiles.map(\.name) == ["Alexs new tile"])
        #expect(updated.profiles.first?.description == String(repeating: "x", count: 47) + "\"")
        #expect(updated.profiles.map(\.userName) == ["ScanSnip"])
        #expect(try await renamed.updatePanelUser() == .unchanged)
        #expect(await device.panelWrites.count == 3)
    }

    /// A panel listing our user under an old name and colour.
    private func staleDevice(chosen: String) async -> SimulatedIX500 {
        let device = SimulatedIX500(sheets: [], product: "ScanSnap iX1500", revision: "AB00")
        var panel = SimulatedPanel(users: [SimulatedPanel.User(name: "Home", hostID: homeHostID),
                                           SimulatedPanel.User(name: "Old", hostID: ourHostID, colorID: 2)],
                                   chosen: chosen)
        if chosen == homeHostID {
            panel.profiles = [SimulatedPanel.tile(id: homeTile.id, name: homeTile.name, userID: homeTile.userID)]
        }
        await device.setPanel(panel)
        return device
    }

    private func writtenUser(_ written: [String: Any]) -> [String: Any]? {
        ((written["conn_user"] as? [String: Any])?["users"] as? [[String: Any]])?
            .first { $0["host_id"] as? String == ourHostID }
    }

    @Test func updatingTheUserWritesItsNameAndColourOnly() async throws {
        let device = await staleDevice(chosen: homeHostID)
        #expect(try await scanner(device).updatePanelUser() == .updated)
        #expect(await calls(device) == [0x0700, 0x0210, 0x0100, 0x0110, 0x0410])
        #expect(await device.panelModes == [0x06, 0x07, 0x16, 0x17, 0x06, 0x07])
        let written = try await firstWrite(device)
        #expect(writtenUser(written)?["name"] as? String == "Desk")
        #expect(writtenUser(written)?["color_id"] as? Int == 4)
        // Another user is chosen: its tiles stay and ours are not written.
        #expect((written["profiles"] as? [[String: Any]])?.compactMap { $0["prof_name"] as? String } == ["Home"])
    }

    @Test func updatingTheChosenUserAlsoWritesItsTiles() async throws {
        let device = await staleDevice(chosen: ourHostID)
        #expect(try await scanner(device).updatePanelUser() == .updated)
        let written = try await firstWrite(device)
        #expect(writtenUser(written)?["name"] as? String == "Desk")
        #expect((written["profiles"] as? [[String: Any]])?.compactMap { $0["prof_id"] as? String } == [ourTile.id])
    }

    @Test func aUserAlreadyAsConfiguredIsNotWritten() async throws {
        let device = await device(listed: true, chosen: homeHostID)
        #expect(try await scanner(device).updatePanelUser() == .unchanged)
        #expect(await !calls(device).contains(0x0110))
        #expect(await calls(device).last == 0x0410)
    }

    @Test func updatingAUserNotListedIsRefused() async throws {
        let device = await device(listed: false, chosen: homeHostID)
        await #expect(throws: ScannerError.self) { try await scanner(device).updatePanelUser() }
        #expect(await !calls(device).contains(0x0110))
        #expect(await calls(device).last == 0x0410)
    }

    @Test func removingTheUserWritesTheListWithoutIt() async throws {
        let device = await device(listed: true, chosen: homeHostID)
        #expect(try await scanner(device).removePanelUser() == .removed)
        #expect(await calls(device) == [0x0700, 0x0210, 0x0100, 0x0110, 0x0100, 0x0410])
        #expect(await device.panelModes == [0x06, 0x07, 0x16, 0x17, 0x06, 0x07])
        let written = try await firstWrite(device)
        let users = (written["conn_user"] as? [String: Any])?["users"] as? [[String: Any]]
        #expect(users?.compactMap { $0["host_id"] as? String } == [homeHostID])
        #expect(((written["conn_user"] as? [String: Any])?["select"] as? [String: Any])?["id"] as? String == homeHostID)
        // The chosen user's tiles stay.
        #expect((written["profiles"] as? [[String: Any]])?.compactMap { $0["prof_name"] as? String } == ["Home"])
    }

    @Test func removingAUserNotListedWritesNothing() async throws {
        let device = await device(listed: false, chosen: homeHostID)
        #expect(try await scanner(device).removePanelUser() == .notOnPanel)
        #expect(await !calls(device).contains(0x0110))
        #expect(await calls(device).last == 0x0410)
    }

    @Test func removingTheChosenUserIsRefused() async throws {
        let device = await device(listed: true, chosen: ourHostID)
        await #expect(throws: ScannerError.self) { try await scanner(device).removePanelUser() }
        #expect(await !calls(device).contains(0x0110))
        #expect(await calls(device).last == 0x0410)
    }

    @Test func standingByWritesTheTilesThenScansATapOnOne() async throws {
        let device = await device(sheets: [40])
        let scanner = scanner(device)
        let events = try await standby(scanner, react: { event in
            if case .panelUserChosen(true) = event { await device.tap(ourPanelTile, reads: [0, 0x01]) }
        }, until: { $0.contains { if case .scanEnded = $0 { true } else { false } } })
        #expect(events.compactMap(name) == ["profiles written", "standing by", "ours chosen", "pressed", "tile Desk",
                                            "scan", "page 0 front", "page 0 back", "ended"])
        let written = try await firstWrite(device)
        #expect((written["profiles"] as? [[String: Any]])?.compactMap { $0["prof_id"] as? String } == [ourTile.id])
        #expect(await calls(device).prefix(6) == [0x0700, 0x0210, 0x0100, 0x0110, 0x0200, 0x0410])
        // Ready, the write's four, then 04 before the scan and 05 after, and 07 on leaving.
        #expect(await device.panelModes == [0x06, 0x07, 0x16, 0x17, 0x06, 0x04, 0x05, 0x07])
    }

    @Test func aHoldOnATileScansALongPage() async throws {
        let device = await device(sheets: [3000])
        let events = try await standby(scanner(device), react: { event in
            // The iX1500 shows `21`, then `20`, which stays until the next tap (over Wi-Fi, 2026-12-06).
            if case .panelUserChosen(true) = event { await device.tap(ourPanelTile, reads: [0, 0x21, 0x20, 0x20, 0x20]) }
        }, until: { $0.contains { if case .scanEnded = $0 { true } else { false } } })
        #expect(events.compactMap(name).filter { $0 != "profiles written" }
                == ["standing by", "ours chosen", "held", "tile Desk", "long scan", "page 0 front", "page 0 back", "ended"])
        // The long window (863 mm at 150 dpi), also for the iX1500's last feed, which finds no sheet picked.
        let lengths = await device.windowLengths
        #expect(!lengths.isEmpty && lengths.allSatisfy { $0 == 0x9F40 })
    }

    /// Simplex and black and white chosen for the tile on the panel, as the iX1500 reported them (2026-12-13), with
    /// Better quality: the front only, black and white, at 300 dpi (Better is 400 in black and white, which USB does
    /// not take). The app's own settings (colour, both sides, 150 dpi) come back for the next scan.
    @Test func aTileScanFollowsThePanelsSettings() async throws {
        let device = await device(sheets: [40])
        let scanner = scanner(device)
        var tile = ourPanelTile
        tile.scanInfo = ["color_mode": "monochrome", "paper_handling": "single", "resolution": "fine"]
        var pages: [USBScanner.Page] = []
        let events = try await standby(scanner, react: { event in
            if case .panelUserChosen(true) = event { await device.tap(tile, reads: [0, 0x01]) }
            if case .page(let page) = event { pages.append(page) }
        }, until: { $0.contains { if case .scanEnded = $0 { true } else { false } } })
        let tileEvent = events.compactMap { if case .tile(let profile) = $0 { profile } else { nil } }.first
        #expect(tileEvent?.scanSettings == SSNR.ScanSettings(colorMode: .blackAndWhite, sides: .front, quality: .better))
        #expect(pages.map(\.side) == [.front])
        #expect(pages.first?.format == .blackAndWhite1)
        #expect(pages.first?.resolution == 300)
        #expect(await scanner.configurationForTesting.colorMode == .color)
        #expect(await scanner.configurationForTesting.includeBacks)
        #expect(await scanner.configurationForTesting.resolution == 150)
    }

    /// With `followsPanelSettings` off, the app's settings stand whatever the panel says.
    @Test func aTileScanCanIgnoreThePanelsSettings() async throws {
        let device = await device(sheets: [40])
        var configuration = USBScanner.Configuration(resolution: 150)
        configuration.pollInterval = .milliseconds(1)
        configuration.buttonPollInterval = .milliseconds(1)
        configuration.buttonSheetTimeout = patience
        configuration.panelUser = .init(identity: identity, profiles: [ourTile])
        configuration.followsPanelSettings = false
        var tile = ourPanelTile
        tile.scanInfo = ["color_mode": "monochrome", "paper_handling": "single", "resolution": "fine"]
        var pages: [USBScanner.Page] = []
        _ = try await standby(USBScanner(channel: device, configuration: configuration), react: { event in
            if case .panelUserChosen(true) = event { await device.tap(tile, reads: [0, 0x01]) }
            if case .page(let page) = event { pages.append(page) }
        }, until: { $0.contains { if case .scanEnded = $0 { true } else { false } } })
        #expect(pages.map(\.side) == [.front, .back])
        #expect(pages.allSatisfy { $0.format == .jpeg && $0.resolution == 150 })
    }

    @Test func aTapOnAnotherUsersTileScansNothing() async throws {
        let device = await device(sheets: [40])
        let events = try await standby(scanner(device), react: { event in
            if case .panelUserChosen(true) = event { await device.tap(homeTile, reads: [0, 0x01]) }
        }, until: { $0.contains { if case .tile = $0 { true } else { false } } })
        #expect(events.compactMap(name).last == "tile Home")
        #expect(await !device.opcodes.contains(0x31))
    }

    @Test func aButtonValueLeftFromBeforeIsNotATap() async throws {
        let device = await device(sheets: [40])
        await device.pressButton([0x01, 0x01, 0x01])
        let events = try await standby(scanner(device), until: { events in
            events.filter { if case .hardwareStatus = $0 { true } else { false } }.count == 2
        })
        #expect(!events.contains { if case .button = $0 { true } else { false } })
        #expect(await !calls(device).contains(0x0200))
    }

    @Test func choosingTheUserOnThePanelWritesItsTiles() async throws {
        let device = await device(chosen: homeHostID)
        let events = try await standby(scanner(device), react: { event in
            if case .panelUserChosen(false) = event { await device.choose(hostID: ourHostID) }
        }, until: { $0.contains { if case .profilesWritten = $0 { true } else { false } } })
        #expect(events.compactMap(name) == ["standing by", "other chosen", "ours chosen", "profiles written"])
        // The way back in after a switch: 0x0a00, the announce, a read, the write.
        #expect(await calls(device) == [0x0700, 0x0210, 0x0100, 0x0a00, 0x0210, 0x0100, 0x0110, 0x0410])
    }

    @Test func aUserNotOnThePanelEndsStandingBy() async throws {
        let device = await device(listed: false, chosen: homeHostID)
        await #expect(throws: ScannerError.self) {
            for try await event in await scanner(device).standby() { Issue.record("stood by: \(event)") }
        }
        #expect(await calls(device) == [0x0700, 0x0210, 0x0100, 0x0410])
        #expect(await device.panelModes.last == 0x07)
    }

    @Test func withoutAPanelUserStandingByIsRefused() async throws {
        let device = await device()
        await #expect(throws: ScannerError.self) {
            for try await event in await scanner(device, panelUser: false).standby() { Issue.record("stood by: \(event)") }
        }
        #expect(await calls(device).isEmpty)
    }
}

/// `Configuration.following(_:)`: the panel's choice over USB, where grey and black and white are made on the device.
@Suite struct USBFollowingPanelSettingsTests {
    @Test func blackAndWhiteKeepsTheAppsThreshold() {
        var app = USBScanner.Configuration(resolution: 300)
        app.colorMode = .blackAndWhite(threshold: 90)
        let followed = app.following(SSNR.ScanSettings(colorMode: .blackAndWhite, sides: nil, quality: nil))
        #expect(followed.colorMode == .blackAndWhite(threshold: 90))
        #expect(followed.resolution == 300 && followed.includeBacks)
    }

    @Test func levelsRoundDownToWhatUSBTakes() {
        let app = USBScanner.Configuration(resolution: 150)
        let levels: [(SSNR.ScanSettings.ColorMode, SSNR.ScanSettings.Quality, Int)] = [
            (.color, .normal, 150), (.color, .better, 200), (.gray, .best, 300), (.color, .excellent, 600),
            (.blackAndWhite, .normal, 300), (.blackAndWhite, .better, 300), (.blackAndWhite, .best, 600),
        ]
        for (mode, quality, resolution) in levels {
            #expect(app.following(SSNR.ScanSettings(colorMode: mode, sides: .both, quality: quality)).resolution == resolution)
        }
    }

    @Test func automaticAndUnknownKeepTheApps() {
        var app = USBScanner.Configuration(resolution: 200)
        app.colorMode = .gray
        app.includeBacks = false
        let followed = app.following(SSNR.ScanSettings(colorMode: .automatic, sides: nil, quality: .automatic))
        #expect(followed.colorMode == .gray && followed.resolution == 200 && !followed.includeBacks)
        #expect(app.following(SSNR.ScanSettings(colorMode: .color, sides: .both, quality: nil)).includeBacks)
    }
}

extension USBPanelTests {
    @Test func busyPanelIsLeftAlone() async throws {
        let fake = await device()
        await fake.setPanelState(0xE0)
        let client = scanner(fake)
        await #expect(throws: ScannerError.unexpectedReply("USB panel busy or unavailable")) {
            for try await _ in await client.standby() { break }
        }
        await client.waitUntilIdle()
        #expect(await fake.panelCalls.isEmpty)
        #expect(await fake.panelModes.isEmpty)
    }
}

extension USBPanelTests {
    @Test func oneSavedTileBatchLetsGoBeforeFinishing() async throws {
        let fake = await device()
        let client = scanner(fake)
        var events: [String] = []
        for try await event in await client.standby(oneBatch: true) {
            if case .panelUserChosen(true) = event { await fake.tap(ourPanelTile, reads: [0, 1, 0, 1]) }
            if let label = name(event) { events.append(label) }
        }
        #expect(events.suffix(4) == ["scan", "page 0 front", "page 0 back", "ended"])
        #expect(await fake.dataOut.filter { $0 == FujitsuUSB.iX1500BatchDisplayPage }.count == 1)
        #expect(await fake.panelCalls.last == 0x0410)
        #expect(await fake.panelModes.last == 7)
        await client.waitUntilIdle()
        _ = try await client.readPanel()
    }
}

extension USBPanelTests {
    @Test(.timeLimit(.minutes(1)))
    func existingTileScansOneDuplexBatchWithoutAnnouncingOrWriting() async throws {
        let fake = await device(chosen: homeHostID, sheets: [40, 30, 20])
        let client = scanner(fake, panelUser: false)
        let panel = try await client.readPanel()
        let tile = try #require(panel.profiles.profiles.first)
        var events: [String] = []
        for try await event in await client.standbyOnExistingTile(tile) {
            if case .standingBy = event { await fake.tap(homeTile, reads: [1, 1, 0, 1]) }
            if let label = name(event) { events.append(label) }
        }
        #expect(events == ["standing by", "pressed", "tile Home", "scan", "page 0 front", "page 0 back",
                           "page 1 front", "page 1 back", "page 2 front", "page 2 back", "ended"])
        #expect(await fake.panelCalls == [0x0100, 0x0100, 0x0700, 0x0100, 0x0200])
        #expect(await fake.panelModes == [6, 4, 5, 7])
        let output = await fake.dataOut
        let start = try #require(output.firstIndex(of: FujitsuUSB.panelModePage(.scanning)))
        #expect(output[start + 1] == [0, 0, 0, 0, 0x2F, 6, 1, 0, 0, 0, 0, 0])
        #expect(output.filter { $0 == FujitsuUSB.iX1500BatchDisplayPage }.count == 1)
        #expect(await fake.panelWrites.isEmpty)
        let after = try await client.readPanel()
        #expect(after.profiles == panel.profiles)
        #expect(after.chosenHostID == panel.chosenHostID)
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["different tile", "different owner", "selection", "hold", "busy", "empty", "unplug"])
    func existingTileFailsClosed(_ change: String) async throws {
        let fake = await device(chosen: homeHostID, sheets: change == "empty" ? [] : [40])
        let client = scanner(fake, panelUser: false)
        let panel = try await client.readPanel()
        let tile = try #require(panel.profiles.profiles.first)
        if change == "busy" { await fake.setPanelState(0xE0) }
        await #expect(throws: ScannerError.self) {
            for try await event in await client.standbyOnExistingTile(tile) {
                guard case .standingBy = event else { continue }
                switch change {
                case "different tile": await fake.tap(.init(id: ourTile.id, name: "Home", userID: homeTile.userID))
                case "different owner": await fake.tap(.init(id: tile.id, name: "Home", userID: identity.userID))
                case "selection": await fake.choose(hostID: ourHostID)
                case "hold": await fake.tap(homeTile, reads: [0x21])
                case "empty": await fake.tap(homeTile)
                case "unplug": await fake.unplug()
                default: await client.stopAfterCurrentSheet()
                }
            }
        }
        await client.waitUntilIdle()
        let modes: [UInt8] = change == "busy" ? [] : change == "unplug" ? [6] : [6, 7]
        #expect(await fake.panelModes == modes)
        if change == "busy" { #expect(await fake.panelCalls == [0x0100]) }
        #expect(await !fake.dataOut.contains(FujitsuUSB.iX1500BatchDisplayPage))
        #expect(await fake.panelWrites.isEmpty)
        #expect(await !fake.opcodes.contains(0x31))
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func existingTileStopOrCancelReleasesBeforeReuse(_ cancel: Bool) async throws {
        let fake = await device(chosen: homeHostID)
        let client = scanner(fake, panelUser: false)
        let panel = try await client.readPanel()
        let tile = try #require(panel.profiles.profiles.first)
        for try await event in await client.standbyOnExistingTile(tile) {
            if case .standingBy = event {
                if cancel { break }
                await client.stopAfterCurrentSheet()
            }
        }
        await client.waitUntilIdle()
        #expect(await fake.panelModes == [6, 7])
        #expect(await !fake.opcodes.contains(0x31))
        #expect(try await client.readPanel().profiles == panel.profiles)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelDuringExistingTileConnectFinishesHandshakeAndLeaves() async throws {
        let fake = await device(chosen: homeHostID)
        let client = scanner(fake, panelUser: false)
        let panel = try await client.readPanel()
        let tile = try #require(panel.profiles.profiles.first)
        let entered = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        await fake.whenConnecting {
            entered.continuation.finish()
            for await _ in resume.stream {}
        }
        let consumer = Task {
            for try await _ in await client.standbyOnExistingTile(tile) { Issue.record("Unexpected event") }
        }
        for await _ in entered.stream {}
        consumer.cancel()
        try await consumer.value
        resume.continuation.finish()
        await client.waitUntilIdle()
        #expect(await fake.panelModes == [7])
        #expect(await fake.panelCalls == [0x0100, 0x0100, 0x0700])
        #expect(try await client.readPanel().profiles == panel.profiles)
    }

    @Test func existingTileRejectsOtherModelsAndSavedUserMode() async throws {
        let original = await device(chosen: homeHostID)
        let client = scanner(original)
        let panel = try await client.readPanel()
        let tile = try #require(panel.profiles.profiles.first)
        let other = SimulatedIX500(sheets: [40], product: "ScanSnap iX1600")
        var config = USBScanner.Configuration()
        config.model = .iX1500
        for target in [client, USBScanner(channel: other, configuration: config)] {
            await #expect(throws: ScannerError.self) {
                for try await _ in await target.standbyOnExistingTile(tile) { break }
            }
            await target.waitUntilIdle()
        }
        #expect(await original.panelCalls == [0x0100])
        #expect(await other.opcodes == [0x00, 0x12])
    }

    @Test func refusedConnectDoesNotSendReadyOrRelease() async throws {
        let fake = await device(chosen: homeHostID)
        let client = scanner(fake, panelUser: false)
        let panel = try await client.readPanel()
        let tile = try #require(panel.profiles.profiles.first)
        await fake.refusePanelCall(0x0700)
        await #expect(throws: ScannerError.self) {
            for try await _ in await client.standbyOnExistingTile(tile) { break }
        }
        await client.waitUntilIdle()
        #expect(await fake.panelCalls == [0x0100, 0x0100, 0x0700])
        #expect(await fake.panelModes.isEmpty)
        #expect(await fake.panelWrites.isEmpty)
    }
}
