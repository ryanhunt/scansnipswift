import Foundation
import ImageIO
import Security
import ScanSnipProtocol
import ScanSnipScanner
import ScanSnipUSB
import UIKit
import UniformTypeIdentifiers

/// Never open a broadcast socket or probe neighbours, even if the saved address fails.
private struct NoSearch: ScannerBrowser {
    func browse(timeout: Duration, stopWhen: @escaping @Sendable (DiscoveredScanner) -> Bool) async throws
        -> [DiscoveredScanner] { [] }
}

/// Finds a ScanSnap and scans from it with `WiFiScanner` (iX500, iX100) or `IX1500Scanner` (iX1500)
/// in one-button mode, as the ScanSnap iOS app does. It saves the scanner it used last and finds that one again by its
/// MAC address, wherever it is on the local network; it never takes another one in its place. With none saved it takes
/// the only scanner that answers. Each scan's pages go in a new folder in Documents.
///
/// Launch arguments (handy from `xcrun devicectl device process launch ... -- <args>`):
/// `-scannerHost 192.0.2.20` sets the address, `-forgetScanner YES` forgets the remembered scanner,
/// `-addressOnly YES` disables broadcast and subnet searches,
/// `-autoScan YES` starts a scan at launch, `-wiFiResolution 300` sets the iX500's Wi-Fi resolution, `-autoStandby YES` waits for the scanner's Scan button at launch, `-autoOwner YES` says who holds the scanner, `-autoUSB info`, `scan`, `standby`, `addPanelUser` or `removePanelUser` runs a USB check at launch (the
/// ScanSnipDemoUSB variant on an M-series iPad), with `-usbColor color|gray|bw` and `-usbResolution 300`. The log is also written to Documents/scansnip-log.txt.
@MainActor
final class ScanModel: ObservableObject {
    struct ScannedPage: Identifiable {
        let id = UUID()
        let index: Int
        /// "JPEG", "TIFF" or "PNG".
        let format: String
        let image: UIImage?
        let byteCount: Int
    }

    /// The saved scanner's address, or another one the user types: then only the scanner there is used.
    @Published var host: String
    @Published var colorMode: VENS.IX100ScanParameters.ColorMode = .automatic
    /// Have the scanner drop blank pages over Wi-Fi (`removesBlankPages`): on the iX100 every blank sheet, on the
    /// iX500 every blank side, such as a receipt's back. On by default, as in ScanSnap's apps; saved, and settable at
    /// launch with `-removeBlankPages NO`.
    @Published var removeBlankPages = {
        let defaults = UserDefaults.standard
        // Launch arguments such as "-removeBlankPages NO" arrive as strings.
        return defaults.object(forKey: "removeBlankPages") == nil || defaults.bool(forKey: "removeBlankPages")
    }() {
        didSet { UserDefaults.standard.set(removeBlankPages, forKey: "removeBlankPages") }
    }
    /// The iX500's resolution over Wi-Fi (`-wiFiResolution 300`); the iX100 picks its own on automatic.
    @Published var wiFiResolution = [150, 200, 300, 600].contains(UserDefaults.standard.integer(forKey: "wiFiResolution"))
        ? UserDefaults.standard.integer(forKey: "wiFiResolution") : 150 {
        didSet { UserDefaults.standard.set(wiFiResolution, forKey: "wiFiResolution") }
    }
    /// The scanner's password, if it is not the factory one (a renamed scanner hides its serial, so the factory
    /// password cannot be worked out). Kept in the keychain, never logged.
    @Published var password: String = Keychain.password ?? "" {
        didSet { Keychain.password = password.isEmpty ? nil : password }
    }
    @Published private(set) var log: [String] = []
    @Published private(set) var pages: [ScannedPage] = []
    @Published private(set) var busy = false
    /// Holding the scanner and waiting for its Scan button (`standBy()`).
    @Published private(set) var standingBy = false
    /// A scan started by the button is running.
    private var buttonScanRunning = false
    /// Pages shown since launch.
    private var savedPages = 0
    /// The scan's folder in Documents (`startBatch()`).
    private var batch: BatchFolder?

    private var scanTask: Task<Void, Never>?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var backgroundWatch: Task<Void, Never>?
    private var activeClient: WiFiScanner?
    private var activeIX1500: IX1500Scanner?
    private var observers: [NSObjectProtocol] = []
    private let started = Date()
    private let logFile = URL.documentsDirectory.appending(path: "scansnip-log.txt")

    /// A stable, locally administered MAC for this install: the scanner keys its session to it.
    private let clientMAC: [UInt8] = {
        if let saved = UserDefaults.standard.data(forKey: "clientMAC"), saved.count == 6 { return Array(saved) }
        let mac = WiFiScanner.Configuration.randomClientMAC()
        UserDefaults.standard.set(Data(mac), forKey: "clientMAC")
        return mac
    }()

    /// This install's iX1500 identity: in one-button mode only its MAC (the session's key), name and port are sent.
    /// Kept so the scanner sees the same client each time.
    private let ix1500Identity: IX1500Scanner.Identity = {
        if let saved = UserDefaults.standard.data(forKey: "ix1500Identity"),
           let identity = try? JSONDecoder().decode(IX1500Scanner.Identity.self, from: saved) {
            return identity
        }
        // The panel shows this name; iOS reports a generic "iPhone" or "iPad" without a special entitlement.
        let identity = IX1500Scanner.Identity.generate(name: UIDevice.current.name)
        UserDefaults.standard.set(try? JSONEncoder().encode(identity), forKey: "ix1500Identity")
        return identity
    }()

    /// The scanner chosen last (its name holds the serial number, so it stays on this device and out of logs), or that a
    /// record is there and cannot be read, which is not the same as none.
    @Published private(set) var saved = SavedScanner.Record.missing
    private static let savedKey = "rememberedScanner"

    private func save(_ scanner: RememberedScanner?) {
        saved = scanner.map(SavedScanner.Record.scanner) ?? .missing
        UserDefaults.standard.set(scanner.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.savedKey)
    }

    /// The saved scanner's address, for the address field. A record without an identity is no choice of scanner, so its
    /// address is not filled in: typing one is a choice.
    private var savedAddress: String {
        guard case .scanner(let scanner) = saved, scanner.identity != nil else { return "" }
        return scanner.host
    }

    /// The address field's prompt: what leaving it blank does.
    var addressPrompt: String {
        if saved == .missing { return "IP address (blank to search)" }
        return saved.identity == nil ? "IP address of the scanner to use" : "IP address (blank for the saved scanner)"
    }

    /// Lets the next scan or search choose a scanner anew, also one that now has the saved scanner's address.
    func forgetScanner() {
        guard !busy else { return }
        save(nil)
        host = ""
        write("Forgot the saved scanner")
    }

    init() {
        host = ""
        try? Data().write(to: logFile)
        write("ScanSnip Demo started")
        let defaults = UserDefaults.standard
        saved = SavedScanner.Record(defaults.object(forKey: Self.savedKey).map { $0 as? Data ?? Data() })
        if defaults.bool(forKey: "forgetScanner") { forgetScanner() }
        // Only an address given at this launch counts as typed, not one an earlier version of the demo stored.
        defaults.removeObject(forKey: "scannerHost")
        host = defaults.volatileDomain(forName: UserDefaults.argumentDomain)["scannerHost"] as? String ?? savedAddress
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.enteredBackground() }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.write("Back in the foreground")
                self?.endBackgroundTask()  // no longer needed; scanning carries on in the foreground
            }
        })
    }

    // MARK: Background

    /// iOS suspends an app a few seconds after it leaves the screen, and a suspended app sends no heartbeats
    /// and cannot end a job: an iX100 left mid-job stays busy until it is turned off and on. So a scan asks for
    /// background time (about 30 s on iOS 27), keeps scanning in it, and with 15 s left finishes the sheet in
    /// hand and stops (`stopAfterCurrentSheet`); only with 5 s left does it cancel outright.
    private func enteredBackground() {
        write("Went to the background")
        // A suspended app hears no button and sends no heartbeats: release the scanner now, unless a sheet is being
        // scanned, which the background time below finishes first.
        if standingBy, !buttonScanRunning {
            write("Standing by needs the app on screen: releasing the scanner")
            return stop()
        }
        guard busy, backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Finish the scan") { [weak self] in
            MainActor.assumeIsolated {
                self?.write("Background time is up")
                self?.endBackgroundTask()
            }
        }
        backgroundWatch = Task { [weak self] in
            // backgroundTimeRemaining reads "unlimited" until the app is fully in the background.
            try? await Task.sleep(for: .seconds(1))
            guard let self else { return }
            write(String(format: "Background time left: %.0f s", UIApplication.shared.backgroundTimeRemaining))
            var finishing = false, cancelled = false
            while self.busy, !Task.isCancelled {
                let left = UIApplication.shared.backgroundTimeRemaining
                if UIApplication.shared.applicationState == .background {
                    if left < 15, !finishing {
                        finishing = true
                        write(String(format: "%.0f s left: finishing the sheet in hand, then stopping", left))
                        await activeClient?.stopAfterCurrentSheet()
                        await activeIX1500?.stopAfterCurrentSheet()
                    }
                    if left < 5, !cancelled {
                        cancelled = true
                        write(String(format: "%.0f s left: cancelling", left))
                        stop()
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func endBackgroundTask() {
        backgroundWatch?.cancel()
        backgroundWatch = nil
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    var autoScan: Bool { UserDefaults.standard.bool(forKey: "autoScan") }
    var autoStandby: Bool { UserDefaults.standard.bool(forKey: "autoStandby") }
    var autoOwner: Bool { UserDefaults.standard.bool(forKey: "autoOwner") }

    /// Holds the scanner as ScanSnap Home does and scans whenever its Scan button is pressed (`WiFiScanner.standby`).
    /// The iX100 scans with the colour mode chosen here; the iX500 in colour at 300 dpi, both sides, and as a long
    /// page (up to 863 mm) when the button is held for 3 s. Other devices find the scanner busy meanwhile.
    func standBy() {
        guard !busy else { return }
        let host = host.trimmingCharacters(in: .whitespaces)
        busy = true
        standingBy = true
        UIApplication.shared.isIdleTimerDisabled = true
        let mode = colorMode
        let removeBlanks = removeBlankPages
        scanTask = Task {
            await runStandby(host: host, mode: mode, removeBlanks: removeBlanks)
            busy = false
            standingBy = false
            buttonScanRunning = false
            UIApplication.shared.isIdleTimerDisabled = false
            endBackgroundTask()
        }
    }

    func scan() {
        guard !busy else { return }
        let host = host.trimmingCharacters(in: .whitespaces)
        busy = true
        UIApplication.shared.isIdleTimerDisabled = true
        let mode = colorMode
        let removeBlanks = removeBlankPages
        scanTask = Task {
            await run(host: host, mode: mode, removeBlanks: removeBlanks)
            busy = false
            UIApplication.shared.isIdleTimerDisabled = false
            if backgroundTask != .invalid { write("Scan finished in the background") }
            endBackgroundTask()
        }
    }

    func stop() {
        write("Stopping: ending the job and releasing the scanner")
        scanTask?.cancel()
    }

    /// Reads the battery level, firmware and page counts of the scanner found last (or at the typed address).
    func readInfo() {
        guard !busy else { return }
        busy = true
        let host = host.trimmingCharacters(in: .whitespaces)
        scanTask = Task {
            defer { busy = false }
            guard let scanner = await find(host: host) else { return }
            do {
                if scanner.wiFiProtocol == .ssnr {
                    // No registration: the panel is left alone.
                    let info = try await IX1500Scanner(transport: NetworkTransport(host: scanner.host)).readInfo()
                    if let inquiry = info.inquiry { write("\(inquiry.product), firmware \(inquiry.revision)") }
                    if let counters = info.counters { write("Pages scanned: \(counters.pages)") }
                    return
                }
                let client = WiFiScanner(transport: NetworkTransport(host: scanner.host), scanner: scanner,
                                         configuration: .init(clientMAC: clientMAC,
                                                              password: password.isEmpty ? nil : password))
                let info = try await client.readInfo()
                if let inquiry = info.inquiry { write("\(inquiry.product), firmware \(inquiry.revision)") }
                if let status = info.status {
                    write("Battery " + (status.batteryPercent.map { "\($0)%" } ?? "not reported")
                          + (status.batteryLow ? " (low)" : ""))
                }
                if let counters = info.counters { write("Pages scanned: \(counters.pages)") }
            } catch {
                write("Info failed: \(error)")
            }
        }
    }

    /// Says who holds the scanner, and so who gets its Scan button (`WiFiScanner.owner()`): nobody, this app, a
    /// computer on USB, or another device, named by its address. It registers for a moment, so the scanner is
    /// briefly this app's.
    func checkOwner() {
        guard !busy else { return }
        busy = true
        let host = host.trimmingCharacters(in: .whitespaces)
        scanTask = Task {
            defer { busy = false }
            guard let scanner = await find(host: host) else { return }
            if scanner.wiFiProtocol == .ssnr { return await describeIX1500Panel(scanner) }
            let client = WiFiScanner(transport: NetworkTransport(host: scanner.host, connectTimeout: .seconds(60)),
                                     scanner: scanner,
                                     configuration: .init(clientMAC: clientMAC, password: password.isEmpty ? nil : password))
            do {
                write(Self.describe(try await client.owner(), thisDevice: scanner.localIPv4))
            } catch {
                write("Owner check failed: \(error)")
            }
        }
    }

    /// The iX1500's panel decides who gets Scan: the chosen computer user, or a one-button client while one holds it.
    /// Read without registering (`IX1500Scanner.readStatus()`).
    private func describeIX1500Panel(_ scanner: DiscoveredScanner) async {
        do {
            let status = try await IX1500Scanner(transport: NetworkTransport(host: scanner.host)).readStatus()
            if status.panel == .scanButtonClient {
                write("A phone or app holds the iX1500's panel with one Scan button (ScanSnap's, or one using this package)")
            } else if let chosen = status.chosenUser {
                write("\"\(chosen.name)\" is chosen on the iX1500's panel and gets Scan from its tiles; "
                      + "\"Scan with the scanner's button\" here takes the panel until it stops")
            } else {
                write("Nobody is chosen on the iX1500's panel")
            }
        } catch {
            write("Owner check failed: \(error)")
        }
    }

    nonisolated static func describe(_ owner: WiFiScanner.Owner, thisDevice: [UInt8]) -> String {
        switch owner {
        case .nobody:
            return "Nobody holds the scanner: the Scan button reaches no app until one waits for it"
        case .thisClient:
            return "This app holds the scanner"
        case .computerOnUSB:
            return "A computer holds the scanner over USB (ScanSnap Home, likely) and gets the Scan button; "
                + "\"Scan with the scanner's button\" here takes it over Wi-Fi"
        case .anotherClient(let holder):
            guard let holder else { return "Another device holds the scanner; the scanner does not say which" }
            let ip = holder.ipAddress.map(String.init).joined(separator: ".")
            let who = switch holder.kind {
            case .mobile: "a phone or app (ScanSnap's, or one using this package)"
            case .pairedHost: "a computer running ScanSnap Home"
            case .other(let status): "a device in a state not yet understood (\(status))"
            }
            return "\(ip)\(holder.ipAddress == thisDevice ? " (this device)" : "") holds the scanner: \(who). "
                + "It gets the Scan button; this app is refused until it lets go"
        }
    }

    /// Lists every scanner on the local network. It takes the saved one, or, with none saved, the only supported one. It
    /// never replaces the saved one with another: for that the user types an address.
    func search() {
        guard !addressOnly else { return write("Network search disabled. Enter a scanner address.") }
        guard !busy else { return }
        busy = true
        scanTask = Task {
            write("Searching the local network")
            do {
                let found = try await BroadcastBrowser().browse(timeout: .seconds(8))
                if found.isEmpty { write("No scanner answered") }
                for scanner in found { write("Found \(scanner.announcement.model) at \(scanner.host) \(how(scanner))") }
                let usable = found.filter { $0.isUsable(with: Self.dialects) }
                if let scanner = saved.choice(among: usable) {
                    choose(scanner)
                } else if saved.identity != nil {
                    write("The saved scanner did not answer. It is still the one this app uses: to change that, enter "
                          + "another one's address")
                } else if !usable.isEmpty {
                    write("Enter the address of the one to use")
                }
            } catch {
                write(Task.isCancelled ? "Stopped" : "Search failed: \(error)")
            }
            busy = false
        }
    }

    private func how(_ scanner: DiscoveredScanner) -> String {
        switch scanner.method {
        case .address: "by direct address"
        case .broadcast: "by broadcast"
        case .subnetProbe: "by probing each address (broadcast was refused)"
        }
    }

    private let addressOnly = UserDefaults.standard.bool(forKey: "addressOnly")
    private var browser: any ScannerBrowser {
        if addressOnly { return NoSearch() }
        return BroadcastBrowser()
    }

    /// The dialects this app has clients for.
    private static let dialects: Set<ScanSnapModel.WiFiProtocol> = [.vens, .ssnr]

    /// Saves the scanner for next time.
    private func choose(_ scanner: DiscoveredScanner) {
        save(scanner.remembered)
        host = scanner.host
    }

    /// The scanner at a typed address; else the saved one, wherever it is now; else, with none saved, the only one that
    /// answers. Never another scanner in place of the one typed or saved.
    private func find(host: String) async -> DiscoveredScanner? {
        // The address shown is the saved scanner's until the user types another one.
        let isTyped = !host.isEmpty && host != savedAddress
        let scanner: DiscoveredScanner
        do {
            if isTyped {
                write("Looking at \(host) only")
                // A long connect timeout: the first connection waits while iOS shows the local-network alert.
                scanner = try await ScannerDiscovery.find(using: NetworkTransport(host: host, connectTimeout: .seconds(30)))
            } else if case .unreadable = saved {
                write("The saved scanner cannot be read. Enter its address to choose it again.")
                return nil
            } else if case .scanner(let saved) = saved {
                if saved.identity != nil {  // without one nothing is contacted: `selectionUnverified`, below
                    write(addressOnly ? "Checking the saved scanner's address only (network search disabled)"
                          : "Looking for the saved scanner, at \(saved.host) and then on the local network")
                }
                scanner = try await ScannerDiscovery.locateSelected(
                    saved, addressTimeout: .seconds(6), browseTimeout: .seconds(10), wiFiProtocols: Self.dialects,
                    transport: { NetworkTransport(host: $0, connectTimeout: .seconds(60)) }, browser: browser)
            } else if addressOnly {
                write("Enter a scanner address. Network search is disabled.")
                return nil
            } else {
                write("Searching the local network for a scanner")
                let found = try await browser.browse(timeout: .seconds(10)) { _ in false }
                    .filter { $0.isUsable(with: Self.dialects) }
                try Task.checkCancellation()
                guard found.count == 1 else {
                    for other in found { write("Found \(other.announcement.model) at \(other.host)") }
                    write(found.isEmpty ? "No scanner answered" : "Enter the address of the one to use")
                    return nil
                }
                scanner = found[0]
            }
        } catch where Task.isCancelled || error is CancellationError {
            write("Stopped")  // whatever the connection reported when it was stopped
            return nil
        } catch ScannerError.selectionUnverified {
            write("An earlier version saved the scanner without its MAC address, so it cannot be told from another one. "
                  + "Enter its address to choose it again; Search the network lists the addresses.")
            return nil
        } catch ScannerError.selectedScannerNotFound {
            write("The saved scanner did not answer, and no other scanner was used. Check that it is on and on this "
                  + "network, or enter another scanner's address. A busy iX1500 can be silent while another app holds it.")
            return nil
        } catch ScannerError.noAnswer {
            write("No discovery reply. Check the address and Wi-Fi. A busy iX1500 can be silent while another app holds it.")
            return nil
        } catch {
            write("Not found: \(error)")
            return nil
        }
        if scanner.isUsable(with: Self.dialects) { choose(scanner) }
        write("Found \(scanner.announcement.model) at \(scanner.host) \(how(scanner)); "
              + "this device is \(scanner.localIPv4.map(String.init).joined(separator: "."))")
        if let warning = scanner.untestedWarning { write("⚠︎ " + warning) }
        return scanner
    }

    private func runStandby(host: String, mode: VENS.IX100ScanParameters.ColorMode, removeBlanks: Bool) async {
        guard let scanner = await find(host: host) else { return }
        if scanner.wiFiProtocol == .ssnr { return await runIX1500Standby(scanner) }
        let settings: WiFiScanner.ButtonScan
        switch scanner.model {
        case .iX100, .iX110: settings = .iX100(.init(colorMode: mode, removesBlankPages: removeBlanks))
        case .iX500: settings = .iX500(.init(resolution: 300, removesBlankPages: removeBlanks))
        default: return write("This scanner is not supported.")
        }
        var configuration = WiFiScanner.Configuration(clientMAC: clientMAC, password: password.isEmpty ? nil : password)
        configuration.onProgress = { [weak self] event in
            Task { @MainActor in self?.write("  · \(ScanModel.describe(event))") }
        }
        let client = WiFiScanner(transport: NetworkTransport(host: scanner.host, connectTimeout: .seconds(60)),
                                 scanner: scanner, configuration: configuration)
        activeClient = client
        defer { activeClient = nil }
        defer { endBatch() }
        do {
            // Port 0: any free port; the registration tells the scanner which.
            for try await event in await client.standby(scanOnButton: settings, noticePort: 0) {
                switch event {
                case .listening:
                    write("Standing by: put a sheet in and press the scanner's Scan button"
                          + (scanner.model == .iX500 ? " (hold it 3 s for a long page)" : ""))
                case .notice(let notice, _):
                    if notice.event != .scanButton { write("  · scanner notice: \(notice.event)") }
                case .noticeFromAnotherAddress(let notice, _):
                    write("  · \(notice.event) from another address: if this scanner was turned off and on, it may "
                          + "have a new address; stop and find it again")
                case .hardwareStatus:
                    break
                case .registeredAgain:
                    write("The scanner was turned on again: registered again")
                case .scanStarted(let longPage, let held):
                    buttonScanRunning = true
                    _ = startBatch()
                    write(held ? "Scan button held: scanning" + (longPage ? " a long page" : "")
                               : "Scan button pressed: scanning")
                case .page(let page):
                    keep(page)
                case .scanEnded(let error):
                    buttonScanRunning = false
                    endBatch()
                    write((error.map { "Scan ended: \($0)" } ?? "Scan done") + ". Standing by for the next press.")
                    if UIApplication.shared.applicationState == .background {
                        write("In the background: releasing the scanner")
                        scanTask?.cancel()
                    }
                }
            }
        } catch ScannerError.taken(let taker) {
            // The other client holds it now; nothing was released from here.
            await client.waitUntilIdle()
            return write("Another client took the scanner (\(taker)); standing by ended")
        } catch {
            write("Standing by ended: \(error)")
        }
        await client.waitUntilIdle()
        write("Scan session ended")
    }

    /// Both actions use a temporary mobile registration, with no panel user or profiles.
    private func mobileClient(_ scanner: DiscoveredScanner) -> IX1500Scanner {
        var configuration = IX1500Scanner.Configuration(identity: ix1500Identity, profiles: [])
        configuration.mode = .scanButton
        configuration.parameters.resolution = 300
        return IX1500Scanner(transport: NetworkTransport(host: scanner.host, connectTimeout: .seconds(60)),
                             configuration: configuration)
    }

    private func runIX1500Scan(_ scanner: DiscoveredScanner) async {
        let client = mobileClient(scanner)
        activeIX1500 = client
        defer { activeIX1500 = nil }
        guard startBatch() else { return }
        defer { endBatch() }
        write("Starting a mobile scan at 300 dpi. No button press needed.")
        do {
            try await client.scan { page in await self.keep(page) }
            write("Scan finished")
        } catch ScannerError.noSheet {
            write("Load paper and tap Scan again.")
        } catch {
            write("Scan ended: \(error)")
        }
    }

    /// Standby keeps the mobile registration until stopped, scanning once per panel press.
    private func runIX1500Standby(_ scanner: DiscoveredScanner) async {
        let client = mobileClient(scanner)
        activeIX1500 = client
        defer { activeIX1500 = nil }
        defer { endBatch() }
        do {
            for try await event in await client.standby() {
                switch event {
                case .connected:
                    write("Standing by: the iX1500's panel shows one Scan button for \"\(ix1500Identity.name)\". "
                          + "Put a sheet in and press it")
                case .scanStarted:
                    buttonScanRunning = true
                    _ = startBatch()
                    write("Scan pressed on the panel: scanning")
                case .page(let page):
                    keep(page)
                case .scanEnded(let error):
                    buttonScanRunning = false
                    endBatch()
                    write((error.map { "Scan ended: \($0)" } ?? "Scan done") + ". Standing by for the next press.")
                    if UIApplication.shared.applicationState == .background {
                        write("In the background: releasing the scanner")
                        scanTask?.cancel()
                    }
                case .notice(let notice):
                    if notice.kind != .scanButton { write("  · scanner notice: \(notice.kind)") }
                case .statusChanged, .scanButton:
                    break
                case .waitingForPanel, .profilesWritten, .chosenOnPanel, .notChosenOnPanel, .notOurProfile:
                    break  // panel-user mode only
                }
            }
        } catch {
            write("Standing by ended: \(error)")
        }
        await client.waitUntilIdle()
        write("Scanner released: the panel is back to the computer chosen before")
    }

    /// Makes a new folder in Documents for one scan's pages, so they cannot replace an earlier scan's. False, with the
    /// reason logged, when it cannot be made.
    private func startBatch() -> Bool {
        endBatch()
        do {
            batch = try BatchFolder.create(in: URL.documentsDirectory)
            return true
        } catch {
            write("Cannot make a folder for the pages: \(error.localizedDescription)")
            return false
        }
    }

    private func endBatch() {
        batch?.removeIfEmpty()
        batch = nil
    }

    /// Saves a page's file in the scan's folder, and says so in the log if it could not.
    private func save(_ data: Data?, as name: String) {
        guard let batch, let data else { return write("⚠︎ \(name) was not saved") }
        do {
            try batch.save(data, as: name)
        } catch {
            write("⚠︎ \(error)")
        }
    }

    /// Shows a Wi-Fi page and saves it to Documents.
    private func keep(_ page: WiFiScanner.Page) {
        savedPages += 1
        let image = UIImage(data: page.data)
        let size = image.map { "\(Int($0.size.width * $0.scale))×\(Int($0.size.height * $0.scale))" } ?? "?"
        let side = page.side == .back ? "-back" : ""
        save(page.data, as: String(format: "page-%03d%@.%@", page.index + 1, side, page.format == .tiff ? "tif" : "jpg"))
        pages.append(ScannedPage(index: savedPages - 1, format: page.format == .tiff ? "TIFF" : "JPEG", image: image,
                                 byteCount: page.data.count))
        write("Page \(savedPages): \(page.format == .tiff ? "TIFF" : "JPEG"), \(page.data.count) bytes, \(size)")
    }

    private func run(host: String, mode: VENS.IX100ScanParameters.ColorMode, removeBlanks: Bool) async {
        guard let scanner = await find(host: host) else { return }
        if scanner.wiFiProtocol == .ssnr, scanner.model == .iX1500 || scanner.model == .iX1600 {
            return await runIX1500Scan(scanner)
        }
        let transport = NetworkTransport(host: scanner.host, connectTimeout: .seconds(60))
        guard scanner.model == .iX100 || scanner.model == .iX110 || scanner.model == .iX500 else {
            return write("This scanner is not supported.")
        }

        var configuration = WiFiScanner.Configuration(clientMAC: clientMAC, password: password.isEmpty ? nil : password)
        configuration.nextSheetTimeout = .seconds(15)
        configuration.onProgress = { [weak self] event in
            Task { @MainActor in self?.write("  · \(ScanModel.describe(event))") }
        }
        let client = WiFiScanner(transport: transport, scanner: scanner, configuration: configuration)
        activeClient = client
        defer { activeClient = nil }
        if scanner.model == .iX500 {
            return await runIX500(client, resolution: wiFiResolution, removeBlanks: removeBlanks)
        }
        guard startBatch() else { return }
        defer { endBatch() }
        write("Put a sheet in the scanner (\(mode))")
        do {
            for try await page in await client.scan(.init(colorMode: mode, removesBlankPages: removeBlanks)) {
                keep(page)
                write("Put in another sheet, or wait to finish.")
            }
            let blanks = await client.blankPagesSkipped
            write("Done" + (blanks > 0 ? "; \(blanks) blank sheet(s) removed by the scanner" : ""))
        } catch {
            write("Scan ended: \(error)")
        }
        await client.waitUntilIdle()
        write("Scan session ended")
    }

    /// The iX500 over Wi-Fi: colour JPEGs, both sides of every sheet in the feeder, one job.
    private func runIX500(_ client: WiFiScanner, resolution: Int, removeBlanks: Bool) async {
        guard startBatch() else { return }
        defer { endBatch() }
        write("Scanning the iX500's feeder: both sides at \(resolution) dpi")
        do {
            // The iX500 drops off Wi-Fi with blank-page removal at 600 dpi (WiFiScanner refuses it).
            let removeBlanks = removeBlanks && resolution != 600
            for try await page in await client.scan(.init(resolution: resolution, removesBlankPages: removeBlanks)) {
                keep(page)
            }
            let blanks = await client.blankPagesSkipped
            write("Done" + (blanks > 0 ? "; \(blanks) blank side(s) removed by the scanner" : ""))
        } catch {
            write("Scan ended: \(error)")
        }
        await client.waitUntilIdle()
        write("Scan session ended")
    }

    // MARK: USB (ScanSnipDemoUSB on an M-series iPad)

    /// Whether this build embeds the ScanSnip USB driver (the ScanSnipDemoUSB target does).
    let hasUSBDriver = FileManager.default.fileExists(
        atPath: Bundle.main.bundleURL.appending(path: "SystemExtensions/ScanSnipUSBDriver.dext").path)
    @Published var usbColorMode: USBColorMode = switch UserDefaults.standard.string(forKey: "usbColor") {
    case "gray": .gray
    case "bw": .blackAndWhite
    default: .color
    }
    @Published var usbResolution = UserDefaults.standard.integer(forKey: "usbResolution") > 0
        ? UserDefaults.standard.integer(forKey: "usbResolution") : 150
    private var activeUSBScanner: USBScanner?

    enum USBColorMode: String, CaseIterable, Identifiable {
        case color = "Colour", gray = "Grey", blackAndWhite = "Black and white"
        var id: Self { self }
        var mode: USBScanner.ColorMode {
            switch self {
            case .color: .color
            case .gray: .gray
            case .blackAndWhite: .blackAndWhite()
            }
        }
    }

    var autoUSB: String? { UserDefaults.standard.string(forKey: "autoUSB") }

    /// Opens the driver, or logs why not.
    private func openUSB() -> DriverKitChannel? {
        let driver = DriverKitChannel.defaultDriverBundleID ?? "?"
        write("USB: driver \(driver) " + (DriverKitChannel.isScannerConnected() ? "running" : "not running"))
        for line in DriverKitChannel.describeDriverServices() { write("USB:   service \(line)") }
        do {
            let channel = try DriverKitChannel.open()
            write("USB: connected to the driver")
            Task { [weak self] in
                // known after the first command; logged a moment later
                try? await Task.sleep(for: .seconds(2))
                let dropped = channel.bytesDroppedAtStart
                if dropped > 0 { self?.write("USB: dropped \(dropped) bytes an earlier session left behind") }
            }
            return channel
        } catch {
            write("USB: \(error)")
            return nil
        }
    }

    /// INQUIRY, the scanner's limits and its hardware status, over USB.
    func usbInfo() {
        guard !busy else { return }
        busy = true
        scanTask = Task {
            defer { busy = false }
            guard let channel = openUSB() else { return }
            let scanner = USBScanner(channel: channel)
            do {
                let started = Date()
                let info = try await scanner.readInfo()
                if let inquiry = info.inquiry {
                    write("USB: \(inquiry.vendor) \(inquiry.product), firmware \(inquiry.revision)")
                }
                if let limits = info.limits {
                    write(String(format: "USB: largest page %.2f x %.2f in", limits.maximumWidthInches,
                                 limits.maximumLengthInches))
                }
                if let count = info.pageCount {
                    write("USB: pages fed \(count.total), roller set "
                          + count.rollerSet.map(String.init).joined(separator: " and "))
                }
                write("USB: hardware status " + info.hardwareStatus.map { String(format: "%02x", $0) }.joined(separator: " ")
                      + (info.isWaitingToScan ? " (waiting for ScanSnap Cloud)" : ""))
                write(String(format: "USB: info took %.0f ms", Date().timeIntervalSince(started) * 1000))
            } catch {
                write("USB info failed: \(error)")
            }
            await channel.close()
        }
    }

    /// Scans every sheet put in, over USB. Pages are saved as PNG in a new folder in Documents.
    func usbScan() {
        guard !busy else { return }
        busy = true
        UIApplication.shared.isIdleTimerDisabled = true
        let mode = usbColorMode, resolution = usbResolution
        scanTask = Task {
            await runUSB(mode: mode, resolution: resolution)
            busy = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func runUSB(mode: USBColorMode, resolution: Int) async {
        guard startBatch() else { return }
        defer { endBatch() }
        guard let channel = openUSB() else { return }
        var configuration = USBScanner.Configuration(resolution: resolution, colorMode: mode.mode)
        configuration.onProgress = { [weak self] event in
            let line = if case .untestedModel(let model) = event { "  ⚠︎ " + (model.untestedWarning ?? "\(model)") }
                       else { "  · \(event)" }
            Task { @MainActor in self?.write(line) }
        }
        let scanner = USBScanner(channel: channel, configuration: configuration)
        activeUSBScanner = scanner
        defer { activeUSBScanner = nil }
        write("USB: put a sheet in the scanner (\(mode.rawValue), \(resolution) dpi)")
        let started = Date()
        var bytes = 0
        do {
            for try await page in await scanner.scan() {
                bytes += page.data.count
                let image = Self.cgImage(page)
                save(image.flatMap { Self.pngData($0, resolution: page.resolution) }, as: Self.usbName(page))
                pages.append(ScannedPage(index: page.index, format: "PNG", image: image.map { UIImage(cgImage: $0) },
                                         byteCount: page.data.count))
                write("USB page \(page.index + 1): \(page.width)×\(page.height) at \(page.resolution) dpi, "
                      + "\(page.format), \(page.data.count) bytes. Put in another sheet, or wait to finish.")
            }
            write(String(format: "USB: done, %d bytes in %.1f s", bytes, Date().timeIntervalSince(started)))
        } catch {
            write("USB scan ended: \(error)")
        }
        await scanner.waitUntilIdle()
        await channel.close()
        write("USB: closed")
    }

    func usbStop() {
        write("USB: stopping after the sheet in hand")
        Task { await activeUSBScanner?.stopAfterCurrentSheet() }
    }

    /// This install's touch-panel user over USB (the iX1500): the same identity as its Wi-Fi one-button mode, with one
    /// tile named after it. `usbAddPanelUser()` puts it on the panel; `usbStandBy()` stands by as it.
    private var usbPanelUser: USBScanner.PanelUser {
        let name = ix1500Identity.name
        return USBScanner.PanelUser(identity: ix1500Identity, profiles: [
            SSNR.PanelProfile(id: String(ix1500Identity.userID.uppercased().prefix(30)) + "01", name: name,
                              iconID: SSNR.PanelProfile.letterIconID(for: name) ?? 68, description: "Scan to \(name)")
        ])
    }

    /// Adds this device's user to the iX1500's touch panel over USB (a write to the scanner); choose it on the panel
    /// to scan from its tile while `usbStandBy()` runs.
    func usbAddPanelUser() {
        usbPanelCall("adding this device's user to the touch panel") { scanner in
            switch try await scanner.addPanelUser() {
            case .added: "added \"\(self.ix1500Identity.name)\": choose it on the panel, then stand by"
            case .alreadyAdded: "the panel already lists \"\(self.ix1500Identity.name)\"; nothing written"
            }
        }
    }

    /// Takes this device's user off the iX1500's touch panel over USB (a write). Choose another user first.
    func usbRemovePanelUser() {
        usbPanelCall("removing this device's user from the touch panel") { scanner in
            switch try await scanner.removePanelUser() {
            case .removed: "removed \"\(self.ix1500Identity.name)\" and its tile"
            case .notOnPanel: "the panel does not list \"\(self.ix1500Identity.name)\"; nothing written"
            }
        }
    }

    private func usbPanelCall(_ what: String, _ call: @escaping (USBScanner) async throws -> String) {
        guard !busy else { return }
        busy = true
        scanTask = Task {
            defer { busy = false }
            guard let channel = openUSB() else { return }
            var configuration = USBScanner.Configuration()
            configuration.panelUser = usbPanelUser
            let scanner = USBScanner(channel: channel, configuration: configuration)
            write("USB: \(what)")
            let started = Date()
            do {
                write("USB: " + (try await call(scanner)) + String(format: " (%.1f s)", Date().timeIntervalSince(started)))
            } catch {
                write("USB panel call failed: \(error)")
            }
            await channel.close()
        }
    }

    /// Stands by over USB and scans whenever the scanner asks: the iX500's Scan button (a hold scans a long page), or
    /// a tap on this device's tile on the iX1500's touch panel (`usbAddPanelUser()` first, then choose the user on
    /// the panel). Needs the app on screen: going to the background stops it, unless a scan is running.
    func usbStandBy() {
        guard !busy else { return }
        busy = true
        standingBy = true
        UIApplication.shared.isIdleTimerDisabled = true
        let mode = usbColorMode, resolution = usbResolution
        scanTask = Task {
            await runUSBStandby(mode: mode, resolution: resolution)
            busy = false
            standingBy = false
            buttonScanRunning = false
            UIApplication.shared.isIdleTimerDisabled = false
            endBackgroundTask()
        }
    }

    private func runUSBStandby(mode: USBColorMode, resolution: Int) async {
        guard let channel = openUSB() else { return }
        var configuration = USBScanner.Configuration(resolution: resolution, colorMode: mode.mode)
        configuration.panelUser = usbPanelUser  // used only by a touch-panel scanner
        configuration.onProgress = { [weak self] event in
            if case .hardwareStatus = event { return }
            let line = if case .untestedModel(let model) = event { "  ⚠︎ " + (model.untestedWarning ?? "\(model)") }
                       else { "  · \(event)" }
            Task { @MainActor in self?.write(line) }
        }
        let scanner = USBScanner(channel: channel, configuration: configuration)
        activeUSBScanner = scanner
        defer { activeUSBScanner = nil }
        let name = ix1500Identity.name
        defer { endBatch() }
        do {
            for try await event in await scanner.standby(scanOnButton: true) {
                switch event {
                case .standingBy:
                    write("USB: standing by (\(mode.rawValue), \(resolution) dpi). iX500: press its Scan button with a "
                          + "sheet in. iX1500: choose \"\(name)\" on the panel and tap Scan on its tile")
                case .hardwareStatus:
                    break
                case .panelUserChosen(let ours):
                    write(ours ? "USB: \"\(name)\" is chosen on the panel" : "USB: another user is chosen on the panel")
                case .profilesWritten:
                    write("USB: \"\(name)\"'s tile written to the scanner")
                case .button(let button):
                    write(button == .held ? "USB: Scan held" : "USB: Scan pressed")
                case .tile(let profile):
                    write("USB: Scan on tile " + (profile.map { "\"\($0.name)\"" } ?? "(none named)"))
                case .scanStarted(let longPage):
                    buttonScanRunning = true
                    _ = startBatch()
                    write(longPage ? "USB: scanning a long page" : "USB: scanning")
                case .page(let page):
                    savedPages += 1
                    let image = Self.cgImage(page)
                    save(image.flatMap { Self.pngData($0, resolution: page.resolution) }, as: Self.usbName(page))
                    pages.append(ScannedPage(index: savedPages - 1, format: "PNG", image: image.map { UIImage(cgImage: $0) },
                                             byteCount: page.data.count))
                    write("USB page \(savedPages): \(page.width)×\(page.height) at \(page.resolution) dpi, \(page.format)")
                case .scanEnded(let error):
                    buttonScanRunning = false
                    endBatch()
                    write((error.map { "USB scan ended: \($0)" } ?? "USB scan done") + ". Standing by again.")
                    if UIApplication.shared.applicationState == .background {
                        write("In the background: stopping")
                        scanTask?.cancel()
                    }
                case .recovered(let error):
                    write("USB: a status read failed (\(error)); the scanner answers again")
                }
            }
        } catch is CancellationError {
        } catch {
            write("USB standing by ended: \(error)")
        }
        await scanner.waitUntilIdle()
        await channel.close()
        write("USB: stopped standing by and let go of the scanner")
    }

    /// A USB page as an image. Black and white pages have 1 for black, so their samples are inverted for Core
    /// Graphics' grey (1 white).
    nonisolated static func cgImage(_ page: USBScanner.Page) -> CGImage? {
        if page.format == .jpeg {
            guard let source = CGImageSourceCreateWithData(page.data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        let (bitsPerPixel, space): (Int, CGColorSpace) = switch page.format {
        case .rgb8: (24, CGColorSpaceCreateDeviceRGB())
        case .gray8: (8, CGColorSpaceCreateDeviceGray())
        case .blackAndWhite1, .jpeg: (1, CGColorSpaceCreateDeviceGray())
        }
        let data = page.format == .blackAndWhite1 ? Data(page.data.map { ~$0 }) : page.data
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: page.width, height: page.height, bitsPerComponent: bitsPerPixel == 24 ? 8 : bitsPerPixel,
                       bitsPerPixel: bitsPerPixel, bytesPerRow: page.format.bytesPerLine(width: page.width),
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    nonisolated static func usbName(_ page: USBScanner.Page) -> String {
        String(format: "usb-page-%03d%@.png", page.index + 1, page.side == .back ? "-back" : "")
    }

    /// The image as a PNG file, encoded in memory so a failure leaves no file; nil if it cannot be encoded.
    nonisolated static func pngData(_ image: CGImage, resolution: Int) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: resolution,
                                                        kCGImagePropertyDPIHeight: resolution] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    nonisolated static func describe(_ event: WiFiScanner.Progress) -> String {
        switch event {
        case .waitingForSheet: "waiting for a sheet"
        case .sheetAtSlot: "sheet at the slot, not loaded yet"
        case .sheetLoaded: "sheet loaded; feeding"
        case .reading(let page): "reading page \(page + 1)"
        case .pageRead(let page, let bytes): "page \(page + 1) read, \(bytes) bytes"
        case .blankSheetSkipped: "blank: the scanner removed it"
        case .finishing: "ending the job and releasing the scanner"
        case .hardwareStatus(let bytes): "hardware status " + bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
        case .scannerStatus(let status):
            "battery " + (status.batteryPercent.map { "\($0)%" } ?? "not reported") + (status.batteryLow ? " (low)" : "")
        }
    }

    private func write(_ line: String) {
        let stamped = String(format: "[%6.1f] ", Date().timeIntervalSince(started)) + line
        log.append(stamped)
        if let handle = try? FileHandle(forWritingTo: logFile) {
            handle.seekToEndOfFile()
            handle.write(Data((stamped + "\n").utf8))
            try? handle.close()
        }
    }
}

/// The scanner's password in the keychain (one generic-password item for this app).
enum Keychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "scansnip-scanner-password"]
    }

    static var password: String? {
        get {
            var result: AnyObject?
            let lookup = query.merging([kSecReturnData as String: true]) { $1 }
            guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data
            else { return nil }
            return String(data: data, encoding: .utf8)
        }
        set {
            SecItemDelete(query as CFDictionary)
            guard let newValue else { return }
            let item = query.merging([kSecValueData as String: Data(newValue.utf8),
                                      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]) { $1 }
            SecItemAdd(item as CFDictionary, nil)
        }
    }
}
