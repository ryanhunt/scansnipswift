import Foundation
import ScanSnipProtocol
import ScanSnipScanner
import ScanSnipUSB
import ScanSnipCapture
import ScanSnipMetadata
import ScansnipSupport
import CommonCrypto

let usage = """
    usage: scansnip discover [<scanner address>]
           scansnip scan [<scanner address>] [options]
           scansnip info [<scanner address>]       firmware and page counts (iX2500 experimental HTTPS)
                                                    --feeder also reads iX2500 paper status
           scansnip ix2500 scan <address> --out <dir> [--profile <uuid>] [--certificate <scanner.der>]
                                                    experimental HTTPS, 300 dpi, colour duplex. Prompts for a
                                                    device code if required. --certificate also works with info
           scansnip power-off [<scanner address>] [--set 1h|2h|4h|8h|never]
                                                    read the automatic power-off time; --set writes it on an
                                                    iX500 as ScanSnap Home does (a setting the scanner keeps)
           scansnip owner [<scanner address>] [--password <password>] [--paired <mac>] [--identity <file>]
                                                    who holds the scanner, so gets Scan-button presses: registers
                                                    and releases at once if it is free; also says whether ScanSnap
                                                    Home runs on this Mac. On an iX1500: who is chosen on its
                                                    touch panel and its users (--identity: whether it is yours),
                                                    without registering
           scansnip listen [<scanner address>] [--scan] [--port n] [--no-startup-port] [scan options]
                                                    hold the scanner as ScanSnap Home does and print
                                                    its notices (Scan button, lid); --scan also scans when the Scan
                                                    button is pressed; --port is where notices go (default 55265,
                                                    0 for any free port); --no-startup-port leaves UDP 53220 to
                                                    ScanSnap Home, so the lid-opened notice is not heard. Other
                                                    devices get "busy" meanwhile;
                                                    Ctrl-C releases the scanner
           scansnip ix1500 scan <scanner address> [--out <dir>] [--dpi n] [--automatic-size] [--front-only] [--trace]
                Register as a mobile client and scan immediately. Load paper first. No profile or button press.
           scansnip ix1500 add-user <scanner address> --identity <file> [--name <user name>] [--color <id>] [--trace]
           scansnip ix1500 update-user <scanner address> --identity <file> [--name <user name>] [--color <id>] [tile options] [--trace]
           scansnip ix1500 remove-user <scanner address> --identity <file> [--trace]
           scansnip ix1500 listen <scanner address> --identity <file> [--color <id>] [tile options] [--out <dir>] [--front-only] [--trace]
             tile options: [--tile-name <name>] [--icon <id>] [--tile-color <id>] [--tile-mode auto|color|gray|monochrome]
                           [--tile-sides both|single] [--tile-quality auto|normal|fine|superfine|excellent] | --no-tile
           scansnip ix1500 listen <scanner address> --scan-button --identity <file> [--name <name>] [--dpi 150|200|300|600] [--automatic-size] [--out <dir>] [--front-only] [--trace]
                (as the ScanSnap iOS app: no panel user or tiles; the panel shows one Scan button while it runs)
           scansnip ix1500 listen <scanner address> --scan-button --black-and-white --identity <file> [--dpi 300|400|600] [...]
                (G4 TIFFs made and cropped on the scanner; --dpi is the pages', 600 by default; the window is half)
                                                    iX1500 over Wi-Fi: connect as the touch-panel user
                                                    in <file> (JSON: mac, user_id, host_port; its user and profiles
                                                    must already be on the scanner), and scan when Scan is pressed on
                                                    one of its profiles. Choose that user on the panel first. Ctrl-C
                                                    leaves as ScanSnap Home does
           scansnip usb                             identify a ScanSnap connected over USB, with its limits
           scansnip usb scan [options]              scan over USB (--color color|gray|bw, --gray-from-color,
                                                    --resolution 150|200|300|600, --out, --next-sheet, --trace,
                                                    --front-only to drop the iX500's backs, --sheets n,
                                                    --no-crop for the whole window's width,
                                                    --metadata)
           scansnip usb wifi [--networks] [--reveal]
                                                    read the Wi-Fi setup over USB, changing nothing
                                                    (--networks also lists the networks it sees; --reveal prints
                                                    the scanner's password and access-point key)
           scansnip usb wifi --reapply              join the network it is already set up for again (a
                                                    write; the scanner leaves Wi-Fi for a few seconds)
           scansnip usb wifi --join <network>       join a WPA2/AES network the scanner sees, asking for the
                                                    passphrase without echo (a write); after a wrong passphrase it
                                                    rejoins the network it had before
           scansnip usb wifi --dhcp                 have the scanner get its address from DHCP (a write)
           scansnip usb wifi --fixed <address> --netmask <mask> --gateway <gateway> [--other-subnet]
                                                    give the scanner a fixed address (a write); refused outside
                                                    the subnet it is on now, where it would be out of reach over
                                                    Wi-Fi, unless --other-subnet
           scansnip usb rename <name> | --factory   rename the scanner (a write): 1 to 64 letters, digits and
                                                    -, the name discovery announces; --factory renames it back to
                                                    its factory name (model and serial number)
           scansnip usb mac                         read the scanner's Wi-Fi MAC address over USB (no writes),
                                                    then find the same scanner on Wi-Fi by it
           scansnip usb power-off [--set 1h|2h|4h|8h|never]
                                                    read the iX500's automatic power-off time over USB; --set
                                                    writes it as ScanSnap Home for Windows does (a write)
           scansnip usb cloud-off                   turn an iX100's ScanSnap Cloud mode off (a write): runs the
                                                    scanner's own erase_token, as ScanSnap Home's Wi-Fi tool does;
                                                    from the next power-on the Scan button stays blue
           scansnip usb listen [--scan] [usb scan options]
                                                    stand by for the Scan button over USB, reading the
                                                    hardware status as ScanSnap Home does, and print each change;
                                                    --scan also scans on a press (iX500: a 3 s hold scans a long
                                                    page, up to 863 mm). Quit ScanSnap Home first; Ctrl-C stops
           scansnip usb listen --identity <file> [--color <id>] [tile options] [--scan] [usb scan options]
                                                    iX1500: take its touch panel as the user in <file>
                                                    (the same file as ix1500's), write its tiles when that user is
                                                    chosen, and with --scan scan on a tap on one (a hold: long page)
           scansnip usb panel [--identity <file>]   iX1500: its touch panel's users, the chosen one and its tiles,
                                                    over USB (no writes)
           scansnip usb panel --add-user --identity <file> [--name <user name>] [--color <id>]
                                                    iX1500: add the user in <file> to the touch panel
                                                    over USB (a write; makes <file> with --name if it is missing)
           scansnip usb panel --update-user --identity <file> [--name <user name>] [--color <id>]
                                                    iX1500: write the name and colour in <file> (and
                                                    its tile, if chosen) to its user over USB (a write)
           scansnip usb panel --remove-user --identity <file>
                                                    iX1500: take the user in <file>, and its tiles,
                                                    off the touch panel over USB (a write; choose another user first)
           scansnip usb recover                     get a scanner left mid-command answering again: drop what is
                                                    still queued, read pending sense, then identify it (no writes)
           scansnip usb hosts                       read the iX500's host table (computers paired for Wi-Fi);
                                                    counts only, never the host IDs
           scansnip usb hosts --pair <mac>          pair a device for Wi-Fi as ScanSnap Home does, under host ID
                                                    VENS.hostID(mac:) (a write: unpairs every other computer); then
                                                    use --paired <mac> with owner, info, listen or scan
           scansnip usb hosts --unpair-all          empty the host table (a write; mobile registrations still work)
           scansnip usb hosts --try-add [--backup <file>]
                                                    write a made-up host (02:53:53:00:00:01) without clearing the
                                                    table, read it, then write the table back as it was (a write;
                                                    --backup saves the table first, which holds host IDs)
           scansnip usb hosts --try-two [--backup <file>]
                                                    as --try-add, but as ScanSnap Home pairs: CLR, then REG of
                                                    each original host and the made-up one
           scansnip wifi-setup [<scanner address>] [--networks] [--password <password>]
                                                    read an iX100's Wi-Fi setup over Wi-Fi (control command 0x40),
                                                    changing nothing; secrets shown as their length only
           scansnip decode-usb <capture> [--bytes n]  the scanner commands in a USB capture (pcap or pcapng from
                                                    USBPcap on Windows or usbmon on Linux)

    Without an address, discover searches the local networks (broadcast) and lists every scanner. The other
    commands use the scanner used last (saved in ~/Library/Application Support/scansnip), found by its MAC
    address, and never another one in its place. With none saved they use the only scanner that answers; if
    several do, give one's address. Giving an address saves that scanner; one found by a search alone is not
    saved. power-off --set needs a saved scanner or an address. An address goes before the options.
    discover --probe-subnet probes each address on the subnet instead of broadcasting.

    Each scan saves its pages in a new folder, such as scan-20261222-221500 in the --out directory, so no
    earlier page is replaced. With listen, each press of the Scan button gets its own.

    scan options:
      --color auto|color|gray|bw       colour mode (default auto)
      --resolution auto|150|200|300    (default auto; on the iX500 150|200|300|600, default 300)
      --front-only                     iX500: drop the backs (it reads both sides anyway)
      --keep-blank                     iX100: turn the scanner's blank-page removal off, so blank sheets
                                       come back as pages (it is on by default, as in ScanSnap's apps)
      --remove-blank                   iX500 over Wi-Fi: have the scanner drop blank sides, such as a
                                       receipt's back (off by default, as ScanSnap Home sends it)
      --paper auto|a4|long             (default auto, up to 14.7 in; long: iX500, up to 863 mm. With listen
                                       --scan, holding the Scan button 3 s scans an iX500 as long)
      --out <directory>                where each scan's folder goes (default: the current directory)
      --password <password>            the scanner's password (default: the factory password)
      --next-sheet <seconds>           how long to wait for each further sheet (default 10)
      --trace                          print every command and the shape of each reply
      --dump <directory>               with --trace, also save each image read's raw data there, in a new
                                       folder for each run
      --metadata                       write scan information into each page: scanner, firmware, date and time,
                                       resolution, size, colour, side, sheet and page (EXIF, TIFF and XMP tags)
      --metadata-serial                with --metadata, also the scanner's serial number (Wi-Fi only; it
                                       identifies the scanner, and its last four characters are the factory
                                       password, so leave it out of files you share)

    usb scan takes --metadata too (PNG pages get it as they are encoded, JPEG pages without re-encoding); the
    scanners give no serial number over USB, so --metadata-serial adds nothing there.

    usb commands take --model <model> (ix100, ix500, ix1500, s1500 ...) or --location <location> (the port, as usb lists it) to pick a
    scanner; one of them is required when more than one ScanSnap could match. The scanners give no USB serial number.
    usb commands take --transport auto|iousbhost|iousblib: the macOS framework that opens the scanner. auto (the default)
    takes IOUSBLib in the App Sandbox, IOUSBHost otherwise; the tool runs unsandboxed, so name iousblib to check it.

    Put a sheet in when asked. Checked on the ScanSnap iX100, iX500 and iX1500; other models are not yet checked
    on hardware and print a warning. Never prints the serial number or password, except usb wifi --reveal,
    which prints the passwords; and writes the serial into pages only with --metadata-serial.
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("scansnip: \(message)\n".utf8))
    exit(1)
}

/// The value after `name`, if given.
func option(_ name: String, in arguments: [String]) -> String? {
    precondition(valueOptions.contains(name), "\(name) is missing from valueOptions")
    guard let index = arguments.firstIndex(of: name) else { return nil }
    guard index + 1 < arguments.count else { fail("\(name) needs a value") }
    return arguments[index + 1]
}

/// Prints what `readInfo()` gave, from either client.
func printInfo(_ info: WiFiScanner.Info) {
    if let inquiry = info.inquiry {
        print("product: \(inquiry.vendor) \(inquiry.product), firmware \(inquiry.revision)")
    }
    if let status = info.status {
        let battery = status.batteryPercent.map { "\($0)%\(status.batteryLow ? " (low)" : "")" } ?? "no battery reported"
        let flags = status.batteryFlags.map { "; battery flags " + String(format: "%02x", $0) } ?? ""
        print("battery: \(battery); status word \(status.word)\(flags)")
    }
    if let counters = info.counters {
        print("pages scanned: \(counters.pages)"
              + (counters.others.isEmpty ? "" : "; other counters: \(counters.others.map(String.init).joined(separator: ", "))"))
    }
}

/// Stops a command the iX1500 does not take: it speaks `ssNR`, which only `IX1500Scanner` (`scansnip ix1500`, `info`,
/// `owner`, `discover`) speaks.
func refuseIX1500(_ scanner: DiscoveredScanner, _ what: String) {
    if scanner.wiFiProtocol == .iX2500 { fail("For experimental iX2500 Wi-Fi scanning use scansnip ix2500 scan <address> --out <dir>.") }
    guard scanner.wiFiProtocol == .ssnr else { return }
    fail("\(scanner.model.map { "\($0)" } ?? "This scanner") does not take \(what)")
}

func describe(_ scanner: DiscoveredScanner) -> String {
    let a = scanner.announcement
    let model = a.knownModel.map { $0.isCheckedOnHardware ? "\($0)" : "\($0) (not yet checked on hardware)" }
        ?? "\(a.model) (not supported)"
    let ip = a.ipAddress.map(String.init).joined(separator: ".")
    let local = scanner.localIPv4.map(String.init).joined(separator: ".")
    let how = switch scanner.method {
    case .address: "at its known address"
    case .broadcast: "by broadcast"
    case .subnetProbe: "by probing the subnet"
    }
    if let status = a.ix2500Status {
        return "\(model) at \(ip), found \(how), reserve mode \(status.reserveMode), "
            + "single mode \(status.singleMode), cloud mode \(status.cloudMode), device code required \(status.requiresDeviceCode)"
            + (scanner.untestedWarning.map { "\nwarning: " + $0 } ?? "")
    }
    let lastHost = a.registeredHostIP.allSatisfy { $0 == 0 } ? "none"
        : a.registeredHostIP.map(String.init).joined(separator: ".")
    // A factory name holds the serial number: only a name the owner gave is printed.
    let name = a.serialNumber == nil ? "named \(a.name)" : "factory name"
    return "\(model) (\(name)) at \(ip), found \(how), interface version \(a.interfaceVersion), "
        + "\(a.hasRegisteredHost ? "a host ID is on record" : "no host ID on record"), Wi-Fi holder \(lastHost), state "
        + String(format: "%08x", a.state) + ", MAC \(VENS.macAddressText(a.macAddress)); this Mac is \(local)"
        + (scanner.untestedWarning.map { "\nwarning: " + $0 } ?? "")
}

/// A USB page's file, as it goes to disk: the scanner's JPEG, or a PNG made here.
func fileData(_ page: USBScanner.Page, name: String, provenance: ScanProvenance?) throws -> Data {
    guard page.format != .jpeg else {
        return stampedData(name, original: page.data) { try page.data(stampedWith: provenance) }
    }
    return try pngData(page.data, width: page.width, height: page.height, resolution: page.resolution,
                       format: page.format, provenance: provenance)
}

/// The `scan` options (`--color`, `--resolution`, `--paper`, `--front-only`, `--keep-blank`, `--remove-blank`) for this
/// scanner's model.
@MainActor func scanSettings(for scanner: DiscoveredScanner) -> WiFiScanner.ButtonScan {
    if scanner.model == .iX500 {
        // The iX500 scans colour, both sides; --resolution is a number here, and --front-only drops backs.
        let dpi = Int(option("--resolution", in: arguments) ?? "300") ?? 0
        var duplex = VENS.ScanParameters(resolution: dpi)
        guard duplex.isValid else { fail("--resolution is 150, 200, 300 or 600 on the iX500") }
        if arguments.contains("--keep-blank") {
            fail("the iX500 keeps blank sides unless --remove-blank is given")
        }
        duplex.removesBlankPages = arguments.contains("--remove-blank")
        if let color = option("--color", in: arguments), color != "color" {
            fail("the iX500 scans colour only over Wi-Fi; make grey or black and white from the pages")
        }
        switch option("--paper", in: arguments) ?? "auto" {
        case "auto": break
        case "a4": duplex.pageSize = .a4
        case "long": duplex.pageSize = .longPage
        case let other: fail("unknown paper size \(other)")
        }
        return .iX500(duplex, includeBacks: !arguments.contains("--front-only"))
    }
    var parameters = VENS.IX100ScanParameters()
    switch option("--color", in: arguments) ?? "auto" {
    case "auto": parameters.colorMode = .automatic
    case "color": parameters.colorMode = .color
    case "gray": parameters.colorMode = .gray
    case "bw": parameters.colorMode = .blackAndWhite
    case let other: fail("unknown colour mode \(other)")
    }
    switch option("--resolution", in: arguments) ?? "auto" {
    case "auto": parameters.resolution = .automatic
    case "150": parameters.resolution = .dpi150
    case "200": parameters.resolution = .dpi200
    case "300": parameters.resolution = .dpi300
    case "600": fail("600 dpi is for the iX500 only")
    case let other: fail("unknown resolution \(other)")
    }
    switch option("--paper", in: arguments) ?? "auto" {
    case "auto": parameters.pageSize = .automatic
    case "a4": parameters.pageSize = .a4
    case "long": fail("--paper long is for the iX500 only")
    case let other: fail("unknown paper size \(other)")
    }
    if arguments.contains("--front-only") { fail("--front-only is for the iX500 only") }
    if arguments.contains("--keep-blank") && arguments.contains("--remove-blank") {
        fail("--keep-blank and --remove-blank contradict each other")
    }
    parameters.removesBlankPages = !arguments.contains("--keep-blank")  // --remove-blank is the iX100's default
    return .iX100(parameters)
}

/// A Wi-Fi client configuration from `--password` and `--next-sheet`.
/// A MAC written `02:53:53:00:00:01`.
func parseMAC(_ text: String) -> [UInt8] {
    let bytes = text.split(separator: ":").compactMap { UInt8($0, radix: 16) }
    guard bytes.count == 6, text.split(separator: ":").count == 6 else { fail("\(text) is not a MAC like 02:53:53:00:00:01") }
    return bytes
}

/// With `--paired <mac>`, the client registers as the paired host `VENS.hostID(mac:)`, sending that MAC.
@MainActor func wifiConfiguration() -> WiFiScanner.Configuration {
    let paired = option("--paired", in: arguments).map(parseMAC)
    var configuration = WiFiScanner.Configuration(clientMAC: paired ?? WiFiScanner.Configuration.randomClientMAC(),
                                                  password: option("--password", in: arguments))
    configuration.pairedHostID = paired.map(VENS.hostID(mac:))
    if let seconds = option("--next-sheet", in: arguments) {
        guard let value = Double(seconds) else { fail("--next-sheet needs a number of seconds") }
        configuration.nextSheetTimeout = .milliseconds(Int(value * 1000))
    }
    return configuration
}

/// The file name for a page in its batch's folder: a sheet's front and back share its number.
func pageName(_ page: WiFiScanner.Page) -> String {
    String(format: "scan-%03d%@.%@", page.sheet + 1, page.side == .back ? "-back" : "",
           page.format == .tiff ? "tif" : "jpg")
}

/// The same for a USB page, which counts pages and not sheets.
func pageName(_ page: USBScanner.Page) -> String {
    "usb-page-\(page.index + 1)\(page.side == .back ? "-back" : "").\(page.format == .jpeg ? "jpg" : "png")"
}

/// `stamp()`'s file, or `original` with a note when writing the scan information fails: a metadata problem must
/// never stop a scan (on the iX500 that ends the job with paper still feeding).
func stampedData(_ name: String, original: Data, _ stamp: () throws -> Data) -> Data {
    do {
        return try stamp()
    } catch {
        print("\(name): could not write the scan information (\(error)); saved without it")
        return original
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
/// The touch-panel identity in `path` (`--identity`), made there with `--name` when `create` and it does not exist;
/// `--color` (and with `rename`, `--name`) saved into it when they differ.
func panelIdentity(at path: String, in arguments: [String], create: Bool, rename: Bool = false,
                   colorNote: String = "") throws -> IX1500Scanner.Identity {
    let url = URL(fileURLWithPath: path)
    let color = option("--color", in: arguments).map { text -> Int in
        guard let value = Int(text), SSNR.userColorIDs.contains(value) else {
            fail("--color takes 1 to 8, such as 1 (blue) or 2 (red)")
        }
        return value
    }
    func save(_ identity: IX1500Scanner.Identity) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(identity).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }
    if create, !FileManager.default.fileExists(atPath: path) {
        guard let name = option("--name", in: arguments) else {
            fail("\(path) does not exist: give --name <user name> to make a new identity there")
        }
        let identity = IX1500Scanner.Identity.generate(name: name, colorID: color ?? 1)
        try save(identity)
        print("new identity saved to \(path); keep it, the scanner's user names it")
        return identity
    }
    var identity: IX1500Scanner.Identity
    do {
        identity = try JSONDecoder().decode(IX1500Scanner.Identity.self, from: Data(contentsOf: url))
    } catch {
        fail("could not read the identity in \(path): \(error)")
    }
    if let color, color != identity.colorID {
        identity.colorID = color
        try save(identity)
        print("colour \(color) saved to \(path)" + colorNote)
    }
    if rename, let name = option("--name", in: arguments).map(SSNR.panelName), name != identity.name {
        identity.name = name
        try save(identity)
        print("name saved to \(path)")
    }
    return identity
}

/// The tile options: one tile (none with --no-tile), named after the user unless --tile-name names it, with its name's
/// first letter as the icon unless --icon picks one, and a profile ID made from the user's so it stays the same.
func panelTiles(for identity: IX1500Scanner.Identity, in arguments: [String]) -> [SSNR.PanelProfile] {
    guard !arguments.contains("--no-tile") else { return [] }
    let tileName = option("--tile-name", in: arguments).map(SSNR.panelName) ?? identity.name
    return [SSNR.PanelProfile(id: String(identity.userID.uppercased().prefix(30)) + "01", name: tileName,
                              iconID: Int(option("--icon", in: arguments) ?? "")
                                  ?? SSNR.PanelProfile.letterIconID(for: tileName) ?? 68,
                              description: "Scan to \(tileName)",
                              colorID: option("--tile-color", in: arguments).map { text -> Int in
                                  guard let value = Int(text), SSNR.userColorIDs.contains(value) else {
                                      fail("--tile-color takes 1 to 8")
                                  }
                                  return value
                              },
                              scanSettings: tileScanSettings(in: arguments))]
}

/// --tile-mode auto|color|gray|monochrome, --tile-sides both|single, --tile-quality auto|normal|fine|superfine|excellent:
/// the settings the panel shows on the tile (the panel's raw values); nil when none is given.
func tileScanSettings(in arguments: [String]) -> SSNR.ScanSettings? {
    func value<T: RawRepresentable>(_ name: String, _: T.Type) -> T? where T.RawValue == String {
        option(name, in: arguments).map { text in
            guard let value = T(rawValue: text) else { fail("\(name): unknown value \(text)") }
            return value
        }
    }
    let mode = value("--tile-mode", SSNR.ScanSettings.ColorMode.self)
    let sides = value("--tile-sides", SSNR.ScanSettings.Sides.self)
    let quality = value("--tile-quality", SSNR.ScanSettings.Quality.self)
    guard mode != nil || sides != nil || quality != nil else { return nil }
    return SSNR.ScanSettings(colorMode: mode, sides: sides, quality: quality)
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard !arguments.isEmpty else { print(usage); exit(2) }
let verb = arguments.removeFirst()
if ["help", "--help", "-h"].contains(verb) || arguments.contains("--help") || arguments.contains("-h") { print(usage); exit(0) }
let givenHost = arguments.first.flatMap { $0.hasPrefix("--") ? nil : $0 }
if givenHost != nil { arguments.removeFirst() }
/// These read a second word there: the scanner's address, or `usb rename`'s new name.
let readsSecondWord = ["ix1500", "ix2500"].contains(verb) || (verb == "usb" && givenHost == "rename")
if let stray = strayWords(in: arguments, readsFirst: readsSecondWord).first {
    fail("\"\(stray)\" belongs to no option, and nothing was done. "
         + "A scanner's address or a name goes before the options, right after the command")
}

let tracing = arguments.contains("--trace")
/// Where --trace saves raw replies: a new folder each run, made with its first file.
let dumpFolder = option("--dump", in: arguments).map { DumpFolder(directory: URL(fileURLWithPath: $0)) }
/// Scan information in saved pages: off unless asked for; the serial number only with its own flag.
let writesMetadata = arguments.contains("--metadata")
let writesSerial = arguments.contains("--metadata-serial")
if writesSerial && !writesMetadata { fail("--metadata-serial goes with --metadata") }
/// The `Software` tag.
let softwareName = "scansnip"

@MainActor func webScanner(_ scanner: DiscoveredScanner) throws -> IX2500Scanner {
    let certificate = try option("--certificate", in: arguments).map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
    return try IX2500Scanner(scanner: scanner, trustedCertificate: certificate)
}

func readDeviceCode() -> String {
    var buffer = [CChar](repeating: 0, count: 256)
    defer { buffer.withUnsafeMutableBufferPointer { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    guard readpassphrase("Scanner device authentication code: ", &buffer, buffer.count, RPP_REQUIRE_TTY) != nil,
          buffer[0] != 0 else { fail("Enter the scanner's device authentication code at a terminal") }
    return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

@MainActor func makeTransport(_ host: String) -> any VENSTransport {
    let network = NetworkTransport(host: host)
    guard tracing else { return network }
    do {
        try dumpFolder?.check()
    } catch {
        fail("--dump: cannot make a folder there")
    }
    return TracingTransport(base: network, dumpFolder: dumpFolder)
}

/// The scanner used last, kept on this Mac only (its name holds the serial number).
let savedScanner = SavedScanner(file: URL.applicationSupportDirectory.appending(path: "scansnip/scanner.json"))

/// The scanner at the address given; without one, the saved scanner and no other (`savedOrOnlyScanner`).
@MainActor func chosenScanner(_ wiFiProtocols: Set<ScanSnapModel.WiFiProtocol> = [.vens],
                              changesSettings: Bool = false) async throws -> DiscoveredScanner {
    if let givenHost { return try await ScannerDiscovery.find(using: makeTransport(givenHost)) }
    return try await savedOrOnlyScanner(savedScanner.read(), wiFiProtocols: wiFiProtocols, changesSettings: changesSettings)
}

/// Saves the scanner for commands without an address, if its address was given or it is the saved one, found again. Call
/// it once the command has taken the scanner and its options, so one it refuses does not replace the scanner in use.
@MainActor func remember(_ scanner: DiscoveredScanner) {
    do {
        if try !savedScanner.save(scanner, givenByAddress: givenHost != nil) {
            print("no scanner is saved: to use this one from now on, give its address once (scansnip \(verb) \(scanner.host))")
        }
    } catch {
        print("could not save this scanner for next time: \(error.localizedDescription)")
    }
}

/// Prints what a `readNetworkSetup` (over USB or Wi-Fi) read without the secrets: names, keys and addresses are shown
/// as their length, except values that only name a mode. `pairedHosts` is the host table's count (USB only); `reveal`
/// adds the scanner's password and access-point key.
func printNetworkSetup(version: String, settings: FujitsuUSB.NetworkSetup.Settings, isJoined: Bool,
                       networks: [FujitsuUSB.NetworkSetup.Network]?, pairedHosts: String?, reveal: Bool) {
    let shown: Set<String> = ["WifiMode", "PwdMode", "PwdDisp", "ReadyNotificationPort", "Mode", "ApAuth", "ApCiphers",
                              "EapMode", "Phase2Auth", "CaCertAuth", "DhcpMode", "IPv6DhcpMode", "DnsMode",
                              "HttpProxyMode", "CloudAccessMode", "WpsState", "ApChannel", "HiddenSsid", "DhcpSvrMode",
                              "DhcpLease"]
    let encoded: Set<String> = ["PwdCode", "SecKey", "SecKeyHex"]
    print("setup version: \(version)")
    for section in settings.sections {
        let entries = section.entries.map { entry in
            if entry.value.isEmpty { return "\(entry.key)=" }
            if shown.contains(entry.key) { return "\(entry.key)=\(entry.value)" }
            if encoded.contains(entry.key), let secret = settings.secret(entry.key, in: section.name) {
                return "\(entry.key)=<encoded, \(secret.count) characters>"
            }
            return "\(entry.key)=<\(entry.value.count) characters>"
        }
        print("[\(section.name)] " + entries.joined(separator: ", "))
    }
    // The access point is named after the model and serial number, as the scanner's Wi-Fi name is.
    let apName = settings.value("Essid", in: "ap") ?? ""
    let serial = apName.hasPrefix("iX") && apName.contains("-") ? apName.split(separator: "-").last.map(String.init) : nil
    let password = settings.secret("PwdCode", in: "conn")
    if let password {
        let factory = serial.map { password == String($0.suffix(4)) }
        print("scanner password: \(password.count) characters"
              + (factory.map { $0 ? ", the factory password (the serial's last four)" : ", not the factory password" } ?? ""))
    } else {
        print("scanner password: not found")
    }
    // A WPA2 pre-shared key is PBKDF2-HMAC-SHA1 of the passphrase, salted with the SSID, 4096 rounds, 32 bytes: if
    // SecKeyHex is that of SecKey, both decoded right.
    for section in ["wlan", "ap"] {
        guard let key = settings.secret("SecKey", in: section),
              let hex = settings.secret("SecKeyHex", in: section),
              let ssid = settings.value("Essid", in: section) else { continue }
        var derived = [UInt8](repeating: 0, count: 32)
        let salt = Array(ssid.utf8)
        CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), key, key.utf8.count, salt, salt.count,
                             CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 4096, &derived, derived.count)
        let matches = derived.map { String(format: "%02x", $0) }.joined() == hex.lowercased()
        print("[\(section)] key: \(key.count) characters; SecKeyHex is its pre-shared key: \(matches ? "yes" : "no")")
    }
    print("on its network: \(isJoined ? "yes" : "no")")
    if let networks {
        print("networks seen: \(networks.count)" + (networks.isEmpty ? "" : "; " + networks.map {
            "\($0.authentication)/\($0.cipher) \($0.signalDBm) dBm"
        }.joined(separator: ", ")))
    }
    if let pairedHosts { print("computers paired for Wi-Fi: \(pairedHosts)") }
    if reveal {
        print("scanner password (Wi-Fi registration): \(password ?? "not found")")
        print("access-point key ([ap] SecKey): \(settings.secret("SecKey", in: "ap") ?? "not set")")
    }
}

/// The host table's shape, without its host IDs: its length, its count and what each host is.
func describeHosts(_ table: FujitsuUSB.NetworkSetup.HostTable, originals: [[UInt8]], test: [UInt8],
                   testName: String = "the made-up host") -> String {
    var text = "\(table.data.count) bytes, count \(table.count.map(String.init) ?? "none")"
    guard let ids = table.hostIDs else { return text + ", not the layout seen with one host" }
    text += ids.isEmpty ? ", no hosts" : ": " + ids.map { id in
        if id == test { return testName }
        return originals.firstIndex(of: id).map { "original host \($0 + 1)" } ?? "another host"
    }.joined(separator: ", ")
    return text
}

/// `usb hosts`: reads the host table, and with `tryAdd` writes a made-up host without clearing it, reads it, then
/// writes the original table back (CLR, then REG of each original) unless it came back unchanged.
@MainActor func hostTableCommand(_ scanner: USBScanner, tryAdd: Bool, tryTwo: Bool, backup: String?) async throws {
    let test = VENS.hostID(mac: [0x02, 0x53, 0x53, 0x00, 0x00, 0x01])
    if let mac = option("--pair", in: arguments).map(parseMAC) {
        let change = try await scanner.pair(hostID: VENS.hostID(mac: mac))
        let originals = change.before.hostIDs ?? []
        print("before: " + describeHosts(change.before, originals: originals, test: VENS.hostID(mac: mac), testName: "this device"))
        print("paired: " + describeHosts(change.after, originals: originals, test: VENS.hostID(mac: mac), testName: "this device")
              + "; register over Wi-Fi with --paired \(mac.map { String(format: "%02x", $0) }.joined(separator: ":"))")
        return
    }
    if arguments.contains("--unpair-all") {
        let change = try await scanner.unpairAll()
        let originals = change.before.hostIDs ?? []
        print("before: " + describeHosts(change.before, originals: originals, test: test))
        print("after: " + describeHosts(change.after, originals: originals, test: test))
        return
    }
    let before = try await scanner.readHostTable()
    let originals = before.hostIDs ?? []
    print("host table: " + describeHosts(before, originals: originals, test: test))
    guard tryAdd || tryTwo else { return }
    guard before.hostIDs != nil else { fail("the table is not in the layout seen with one host; not writing") }
    guard !before.contains(test) else { fail("the made-up host is already in the table; not writing") }
    if let backup {
        guard FileManager.default.createFile(atPath: backup, contents: Data(before.data),
                                             attributes: [.posixPermissions: 0o600]) else { fail("cannot write \(backup)") }
        print("saved the table to \(backup)")
    }
    let added: USBScanner.HostTableChange
    do {
        added = tryTwo ? try await scanner.replaceHosts(with: originals + [test]) : try await scanner.addHost(test)
    } catch {
        print("the write failed (\(error)); writing the original table back")
        let restored = try await scanner.replaceHosts(with: originals)
        print("table after the failed write: " + describeHosts(restored.before, originals: originals, test: test)
              + (restored.before == before ? " (unchanged)" : " (changed)"))
        print("restored: " + (restored.after == before ? "yes" : "NO: " + describeHosts(restored.after, originals: originals, test: test)))
        throw error
    }
    print((tryTwo ? "after CLR and a REG for each: " : "after REG without CLR: ") + describeHosts(added.after, originals: originals, test: test))
    print("originals all still there: " + (originals.allSatisfy(added.after.contains) ? "yes" : "no")
          + "; made-up host there: " + (added.after.contains(test) ? "yes" : "no"))
    guard added.after != before else { return print("the table did not change; nothing to restore") }
    let restored = try await scanner.replaceHosts(with: originals)
    print("restored with CLR and REG: " + (restored.after == before ? "yes, byte for byte"
          : "NO: " + describeHosts(restored.after, originals: originals, test: test)))
}

do {
    switch verb {
    case "usb":
        let connected = USBChannel.connected()
        print("ScanSnaps on USB: " + connected.map {
            String(format: "%04X:%04X", $0.vendorID, $0.productID) + ($0.model.map { " \($0.name)" } ?? "")
                + String(format: " at location %08X", $0.locationID)
        }.joined(separator: ", "))
        // With several connected, opening "the first" could reach a scanner another job is using: make the caller pick.
        var productIDs = ScanSnapModel.allUSBProductIDs
        if let name = option("--model", in: arguments) {
            guard let model = ScanSnapModel.matching(name: name) else {
                fail("unknown model \(name); use " + ScanSnapModel.usb.map { $0.name.lowercased() }.joined(separator: " or "))
            }
            guard model.supportsUSB else { fail("\(model) is not supported over USB: its USB commands are not known") }
            productIDs = model.usbIDs.map(\.productID)
        }
        let locationID = option("--location", in: arguments).map { text in
            guard let value = UInt32(text.hasPrefix("0x") ? String(text.dropFirst(2)) : text, radix: 16) else {
                fail("--location takes the hexadecimal location shown above")
            }
            return value
        }
        let candidates = connected.filter {
            productIDs.contains($0.productID) && (locationID == nil || $0.locationID == locationID)
        }
        if candidates.count > 1 {
            fail("\(candidates.count) ScanSnaps match; pick one with --model "
                 + ScanSnapModel.usb.map { $0.name.lowercased() }.joined(separator: "|") + " or --location <location>")
        }
        if candidates.count == 1, let warning = candidates[0].model?.untestedWarning { print("warning: " + warning) }
        let transport: USBTransport = switch option("--transport", in: arguments)?.lowercased() {
        case nil, "auto", "automatic": .automatic
        case "iousbhost", "host": .ioUSBHost
        case "iousblib", "lib": .ioUSBLib
        case let other?: fail("unknown transport \(other); use auto, iousbhost or iousblib")
        }
        let usbChannel = try USBChannel.open(transport: transport, productIDs: productIDs, locationID: locationID)
        print("USB transport: " + (usbChannel is IOUSBLibChannel ? "IOUSBLib" : "IOUSBHost")
              + (transport == .automatic ? " (automatic)" : ""))
        let channel: any SCSIChannel = tracing ? TracingSCSIChannel(base: usbChannel) : usbChannel
        if givenHost == "hosts" {
            do {
                try await hostTableCommand(USBScanner(channel: channel), tryAdd: arguments.contains("--try-add"),
                                           tryTwo: arguments.contains("--try-two"), backup: option("--backup", in: arguments))
            } catch {
                await channel.close()
                throw error
            }
            await channel.close()
            break
        }
        if givenHost == "wifi", arguments.contains("--reapply") {
            let clock = ContinuousClock()
            let started = clock.now
            let result: USBScanner.NetworkReapplying
            do {
                result = try await USBScanner(channel: channel).reapplyNetwork()
            } catch {
                await channel.close()
                throw error
            }
            await channel.close()
            print("re-applied the network in \(started.duration(to: clock.now).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1))))")
            print("on its network before: \(result.before.isJoined ? "yes" : "no"), after: \(result.after.isJoined ? "yes" : "no")")
            print("settings file unchanged: \(result.settingsUnchanged ? "yes" : "no")")
            print("computers paired for Wi-Fi before: \(result.before.hostCount.map(String.init) ?? "unknown"), after: "
                  + (result.after.hostCount.map(String.init) ?? "unknown"))
            break
        }
        if givenHost == "cloud-off" {
            do {
                try await USBScanner(channel: channel).turnOffCloudMode()
            } catch {
                await channel.close()
                throw error
            }
            await channel.close()
            print("ScanSnap Cloud mode is off: turn the scanner off and on; its Scan button should then stay blue")
            print("(only PFU's apps set ScanSnap Cloud up again)")
            break
        }
        if givenHost == "power-off" {
            func shown(_ value: VENS.PowerOff) -> String {
                let time = value.minutes.map { $0 % 60 == 0 ? "\($0 / 60) h" : "\($0) min" } ?? "never"
                return time + " (" + value.bytes.map { String(format: "%02x", $0) }.joined(separator: " ") + ")"
            }
            do {
                let scanner = USBScanner(channel: channel)
                if let setting = option("--set", in: arguments) {
                    let choices: [String: VENS.PowerOff.Choice] = ["1h": .oneHour, "2h": .twoHours, "4h": .fourHours,
                                                                   "8h": .eightHours, "never": .never]
                    guard let choice = choices[setting.lowercased()] else {
                        await channel.close()
                        fail("--set takes 1h, 2h, 4h, 8h or never")
                    }
                    let change = try await scanner.setPowerOff(choice)
                    print("power-off before: \(shown(change.before))")
                    print("power-off now: \(shown(change.after))")
                } else {
                    print("power-off: \(shown(try await scanner.readPowerOff()))")
                }
            } catch {
                await channel.close()
                throw error
            }
            await channel.close()
            break
        }
        if givenHost == "wifi", arguments.contains("--dhcp") || option("--fixed", in: arguments) != nil {
            let addressing: FujitsuUSB.NetworkSetup.Addressing
            if let address = option("--fixed", in: arguments) {
                guard let netmask = option("--netmask", in: arguments), let gateway = option("--gateway", in: arguments) else {
                    await channel.close()
                    fail("--fixed needs --netmask and --gateway")
                }
                addressing = .fixed(address: address, netmask: netmask, gateway: gateway)
            } else {
                addressing = .dhcp
            }
            let change: USBScanner.AddressChange
            do {
                change = try await USBScanner(channel: channel).setAddressing(
                    addressing, allowingOtherSubnet: arguments.contains("--other-subnet"))
            } catch {
                await channel.close()
                throw error
            }
            await channel.close()
            func shown(_ reading: USBScanner.NetworkSetupReading) -> String {
                let mode = reading.usesDHCP.map { $0 ? "DHCP" : "fixed" } ?? "unknown"
                guard let a = reading.addresses else { return mode }
                return "\(mode), \(a.address) netmask \(a.netmask) gateway \(a.gateway)"
                    + (reading.isJoined ? "" : " (not on its network)")
            }
            print("before: \(shown(change.before))")
            print("now: \(shown(change.after))")
            break
        }
        if givenHost == "rename" {
            let newName = arguments.first.flatMap { $0.hasPrefix("--") ? nil : $0 }
            let factory = arguments.contains("--factory")
            guard (newName == nil) != !factory else {
                await channel.close()
                fail("usb rename takes a new name, or --factory")
            }
            let change: USBScanner.Renaming
            do {
                let scanner = USBScanner(channel: channel)
                if let newName {
                    change = try await scanner.rename(to: newName)
                } else {
                    change = try await scanner.restoreFactoryName()
                }
            } catch {
                await channel.close()
                throw error
            }
            await channel.close()
            // The factory name holds the serial number: name it, never print it.
            func shown(_ settings: FujitsuUSB.NetworkSetup.Settings) -> String {
                guard let name = settings.scannerName else { return "none" }
                return name == settings.factoryName ? "the factory name (model and serial number)" : name
            }
            print("name before: \(shown(change.before.settings))")
            print("name now: \(shown(change.after.settings))")
            print("password unchanged; discovery announces the new name once the scanner is back on Wi-Fi")
            if change.after.settings.scannerName != change.after.settings.factoryName {
                print("the factory password cannot be derived from this name: pass the scanner's password "
                      + "(--password); `scansnip usb rename --factory` renames it back")
            }
            break
        }
        if givenHost == "recover" {
            let recovery: USBScanner.Recovery
            do {
                recovery = try await USBScanner(channel: channel).recover()
            } catch {
                await channel.close()
                throw error
            }
            await channel.close()
            print("dropped \(recovery.bytesDropped) bytes left queued by an earlier session")
            if let sense = recovery.pendingSense, sense.key != 0 {
                print("pending sense: \(sense)")
            } else {
                print("no sense pending")
            }
            if let identity = recovery.info.inquiry {
                print("answering: \(identity.vendor) \(identity.product), firmware \(identity.revision)")
            }
            print("hardware status: " + recovery.info.hardwareStatus.map { String(format: "%02x", $0) }.joined(separator: " "))
            break
        }
        if givenHost == "wifi", let ssid = option("--join", in: arguments) {
            // The passphrase is typed at the terminal without echo, never taken from the command line or printed.
            var buffer = [CChar](repeating: 0, count: 128)
            guard readpassphrase("Passphrase for \(ssid): ", &buffer, buffer.count, RPP_REQUIRE_TTY) != nil else {
                await channel.close()
                fail("--join needs a terminal to type the passphrase into")
            }
            let passphrase = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            buffer.withUnsafeMutableBufferPointer { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
            let clock = ContinuousClock()
            let started = clock.now
            let result: USBScanner.NetworkJoining
            do {
                result = try await USBScanner(channel: channel).joinNetwork(ssid: ssid, passphrase: passphrase)
            } catch ScannerError.networkJoinFailed(let code, let restored) {
                await channel.close()
                let reason = code == FujitsuUSB.NetworkSetup.joinFailedResult
                    ? "the scanner could not join (result 0x1000, as for a wrong passphrase)"
                    : String(format: "the scanner could not join (result 0x%x)", code)
                fail(reason + "; it saved that key anyway. "
                     + (restored ? "Rejoined the network it had before." : "It has no working network now: join again with the right passphrase."))
            } catch {
                await channel.close()
                throw error
            }
            await channel.close()
            print("joined in \(started.duration(to: clock.now).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1))))")
            print("on a network before: \(result.before.isJoined ? "yes" : "no"), after: \(result.after.isJoined ? "yes" : "no")")
            break
        }
        if givenHost == "mac" {
            let mac: [UInt8]
            do {
                mac = try await USBScanner(channel: channel).readWiFiMACAddress()
            } catch {
                await channel.close()
                throw error
            }
            await channel.close()
            print("Wi-Fi MAC address: \(VENS.macAddressText(mac))")
            let found = try await BroadcastBrowser(alwaysProbeSubnet: arguments.contains("--probe-subnet"))
                .browse(timeout: .seconds(5))
            if let same = found.first(where: { $0.announcement.hasMACAddress(mac) }) {
                print("the same scanner on Wi-Fi: " + describe(same))
            } else {
                print("not found on Wi-Fi (\(found.count) other scanner\(found.count == 1 ? "" : "s") answered)")
            }
            break
        }
        if givenHost == "wifi" {
            let reading: USBScanner.NetworkSetupReading
            do {
                reading = try await USBScanner(channel: channel).readNetworkSetup(listNetworks: arguments.contains("--networks"))
            } catch {
                await channel.close()
                throw error
            }
            await channel.close()
            printNetworkSetup(version: reading.version, settings: reading.settings, isJoined: reading.isJoined,
                              networks: reading.networks, pairedHosts: reading.hostCount.map(String.init) ?? "unknown",
                              reveal: arguments.contains("--reveal"))
            print("Wi-Fi MAC address: " + (reading.macAddress.map(VENS.macAddressText) ?? "not found"))
            break
        }
        // The touch panel (iX1500): read it, or add, update or remove this identity's user; listen --identity stands by as that user.
        let panelIdentityPath = option("--identity", in: arguments)
        var panelUser: USBScanner.PanelUser?
        if let panelIdentityPath, givenHost == "panel" || givenHost == "listen" {
            let adding = givenHost == "panel" && arguments.contains("--add-user")
            let identity = try panelIdentity(at: panelIdentityPath, in: arguments, create: adding,
                                             rename: givenHost == "panel" && arguments.contains("--update-user"),
                                             colorNote: givenHost == "listen" ? "; written when this user is chosen" : "")
            panelUser = USBScanner.PanelUser(identity: identity, profiles: panelTiles(for: identity, in: arguments))
        }
        if givenHost == "panel" {
            var configuration = USBScanner.Configuration()
            configuration.panelUser = panelUser
            let scanner = USBScanner(channel: channel, configuration: configuration)
            do {
                if arguments.contains("--add-user") {
                    guard let panelUser else { fail("usb panel --add-user needs --identity <file>") }
                    switch try await scanner.addPanelUser() {
                    case .added: print("user \"\(panelUser.identity.name)\" added: choose it on the touch panel while "
                                       + "`usb listen --identity` runs")
                    case .alreadyAdded: print("the scanner already lists this identity's user; nothing written")
                    }
                }
                if arguments.contains("--update-user") {
                    guard let panelUser else { fail("usb panel --update-user needs --identity <file>") }
                    switch try await scanner.updatePanelUser() {
                    case .updated: print("user \"\(panelUser.identity.name)\" updated on the panel")
                    case .unchanged: print("the panel already shows this user as configured; nothing written")
                    }
                }
                if arguments.contains("--remove-user") {
                    guard let panelUser else { fail("usb panel --remove-user needs --identity <file>") }
                    switch try await scanner.removePanelUser() {
                    case .removed: print("user \"\(panelUser.identity.name)\" and its tiles removed from the panel")
                    case .notOnPanel: print("the scanner does not list this identity's user; nothing written")
                    }
                }
                let reading = try await scanner.readPanel()
                let ours = panelUser.map { SSNR.hostIDText(mac: $0.identity.mac) }
                let users = reading.profiles.users?.users ?? []
                let chosenID = reading.profiles.users?.select?.id
                print("panel: \(reading.panel)")
                print("chosen user: " + (users.first { $0.hostID == chosenID }.map { "\"\($0.name)\"" } ?? "none listed")
                      + (chosenID != nil && chosenID == ours ? " (this identity's user)" : ""))
                print("users: " + users.map { "\"\($0.name)\" colour \($0.colorID.map(String.init) ?? "?")"
                                              + ($0.hostID == ours ? " (this identity's)" : "") }.joined(separator: ", "))
                print("the chosen user's tiles: " + (reading.profiles.profiles.isEmpty ? "none"
                    : reading.profiles.profiles.map { "\"\($0.name)\"" }.joined(separator: ", ")))
                if ours != nil, !arguments.contains("--remove-user"), !users.contains(where: { $0.hostID == ours }) {
                    print("this identity's user is not on the panel: run usb panel --add-user")
                }
            } catch {
                await channel.close()
                throw error
            }
            await channel.close()
            break
        }
        guard givenHost == "scan" || givenHost == "listen" else {
            let info = try await USBScanner(channel: channel).readInfo()
            if let identity = info.inquiry {
                print("product: \(identity.vendor) \(identity.product), firmware \(identity.revision)")
            }
            print("hardware status: " + info.hardwareStatus.map { String(format: "%02x", $0) }.joined(separator: " "))
            print("waiting to scan for ScanSnap Cloud: " + (info.isWaitingToScan ? "yes (a scan ends the wait first)" : "no"))
            if let limits = info.limits {
                let modes = [(limits.supportsColor, "colour"), (limits.supportsGray, "grey"), (limits.supportsLineArt, "line art")]
                    .filter(\.0).map(\.1).joined(separator: ", ")
                print("resolutions: \(limits.resolutions.lowerBound) to \(limits.resolutions.upperBound) dpi; standard: "
                      + limits.standardResolutions.map(String.init).joined(separator: ", "))
                print(String(format: "largest page: %.2f x %.2f in", limits.maximumWidthInches, limits.maximumLengthInches)
                      + "; modes: \(modes); feeder: \(limits.hasFeeder ? "yes" : "no"), duplex: \(limits.hasDuplex ? "yes" : "no")")
            } else {
                print("limits: not answered")
            }
            if let count = info.pageCount {
                print("pages fed: \(count.total); roller set: " + count.rollerSet.map(String.init).joined(separator: " and "))
            }
            await channel.close()
            break
        }
        let resolution = Int(option("--resolution", in: arguments) ?? "150") ?? 0
        guard [150, 200, 300, 600].contains(resolution) else { fail("--resolution is 150, 200, 300 or 600 over USB") }
        let colorMode: USBScanner.ColorMode = switch option("--color", in: arguments) ?? "color" {
        case "color": .color
        case "gray": .gray
        case "bw": .blackAndWhite()
        default: fail("--color is color, gray or bw over USB")
        }
        var configuration = USBScanner.Configuration(resolution: resolution, colorMode: colorMode)
        configuration.grayFromScanner = !arguments.contains("--gray-from-color")
        configuration.includeBacks = !arguments.contains("--front-only")
        configuration.cropsToPaper = !arguments.contains("--no-crop")
        configuration.maximumSheets = option("--sheets", in: arguments).flatMap(Int.init)
        configuration.panelUser = panelUser
        if let seconds = option("--next-sheet", in: arguments).flatMap(Int.init) { configuration.nextSheetTimeout = .seconds(seconds) }
        let showStatus = tracing
        configuration.onProgress = { progress in
            switch progress {
            case .waitingForSheet: print("Put a sheet in")
            case .sheetLoaded: print("sheet loaded")
            case .reading(let page): print("scanning page \(page + 1)")
            case .pageRead(let page, let lines): print("page \(page + 1): \(lines) lines")
            case .blankSheetSkipped: print("a sheet came back with no image")
            case .endedCloudWaiting: print("the scanner was waiting for ScanSnap Cloud: ended the wait")
            case .resumedCloudWaiting: print("put the scanner back to waiting for ScanSnap Cloud")
            case .finishing: print("ending the job")
            case .hardwareStatus(let bytes):
                if showStatus { print("hardware status: " + bytes.map { String(format: "%02x", $0) }.joined(separator: " ")) }
            case .untestedModel(let model): print("warning: " + (model.untestedWarning ?? "\(model) is not yet checked on hardware"))
            }
        }
        let out = URL(fileURLWithPath: option("--out", in: arguments) ?? ".")
        let scanner = USBScanner(channel: channel, configuration: configuration)
        // Firmware for --metadata: INQUIRY, as `scansnip usb` reads it. Without it the pages still get the rest.
        var info: USBScanner.Info?
        // The model from the USB product ID, for when INQUIRY is not read.
        let usbModel = candidates.count == 1 ? candidates[0].model : nil
        if writesMetadata {
            if writesSerial { print("the scanners give no serial number over USB: none written") }
            info = try? await scanner.readInfo()
        }
        if givenHost == "listen" {
            let scanOnButton = arguments.contains("--scan")
            if scanOnButton {
                do {
                    try BatchFolder.check(out)
                } catch {
                    await channel.close()
                    throw error
                }
            }
            let start = Date()
            func stamped(_ line: String) {
                print(String(format: "[%7.2f] ", Date().timeIntervalSince(start)) + line)
            }
            let listenTask = Task { () throws -> Int in
                var pages = 0
                var batch: BatchFolder?
                defer { batch?.removeIfEmpty() }
                for try await event in await scanner.standby(scanOnButton: scanOnButton) {
                    switch event {
                    case .standingBy:
                        stamped(panelUser != nil
                            ? "standing by as \"\(panelUser!.identity.name)\". Choose that user on the panel, then tap Scan "
                                + "on its tile with a sheet in (hold it 3 s for a long page); Ctrl-C to stop."
                            : "standing by. Press the Scan button" + (scanOnButton
                                ? " with a sheet in (on the iX500, hold it about 3 s for a long page)" : "") + "; Ctrl-C to stop.")
                    case .hardwareStatus(let bytes):
                        stamped("hardware status: " + bytes.map { String(format: "%02x", $0) }.joined(separator: " "))
                    case .button(let button):
                        stamped(button == .held ? "Scan button held" : "Scan button pressed")
                    case .scanStarted(let longPage):
                        batch?.removeIfEmpty()
                        batch = try BatchFolder.create(in: out)
                        stamped(longPage ? "scan started, long page (the button was held)" : "scan started")
                    case .page(let page):
                        let folder = try batch ?? BatchFolder.create(in: out)
                        batch = folder
                        let provenance = writesMetadata
                            ? ScanProvenance(page: page, info: info, model: usbModel, software: softwareName) : nil
                        let name = pageName(page)
                        let file = try folder.save(fileData(page, name: name, provenance: provenance), as: name)
                        pages += 1
                        stamped("saved \(file.relativePath): \(page.width) x \(page.height) at \(page.resolution) dpi")
                    case .scanEnded(let error):
                        batch?.removeIfEmpty()
                        batch = nil
                        stamped("scan ended" + (error.map { ": \($0)" } ?? "") + "; standing by")
                    case .recovered(let error):
                        stamped("a status read failed (\(error)); the scanner answers again, standing by")
                    case .panelUserChosen(let ours):
                        stamped(ours ? "this identity's user is chosen on the panel" : "another user is chosen on the panel")
                    case .profilesWritten:
                        stamped("this user's tiles written to the scanner")
                    case .tile(let profile):
                        stamped("Scan on tile " + (profile.map { "\"\($0.name)\"" } ?? "(none named)")
                                + (profile?.userID == panelUser?.identity.userID ? "" : ": not this user's, no scan")
                                + tileSettings(profile))
                    }
                }
                return pages
            }
            signal(SIGINT, SIG_IGN)
            let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
            interrupt.setEventHandler {
                print("stopping: ending any scan")
                listenTask.cancel()
            }
            interrupt.resume()
            let result = await listenTask.result
            await scanner.waitUntilIdle()
            interrupt.cancel()
            await channel.close()
            let count = try result.get()
            print("stopped: \(count) page\(count == 1 ? "" : "s") saved")
            break
        }
        // A task, so Ctrl-C can cancel it; the library then ejects what it picked and ends the job before the tool exits.
        // Stopping the process instead can leave the scanner mid-page, answering nothing.
        let scanTask = Task { () throws -> Int in
            let batch = try BatchFolder.create(in: out)
            defer { batch.removeIfEmpty() }
            var pages = 0
            for try await page in await scanner.scan() {
                let provenance = writesMetadata
                    ? ScanProvenance(page: page, info: info, model: usbModel, software: softwareName) : nil
                let name = pageName(page)
                let file = try batch.save(fileData(page, name: name, provenance: provenance), as: name)
                pages += 1
                print("saved \(file.relativePath): \(page.width) x \(page.height) at \(page.resolution) dpi, \(page.format)"
                      + ", sheet \(page.sheet + 1) \(page.side == .back ? "back" : "front")")
            }
            return pages
        }
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        interrupt.setEventHandler {
            print("stopping: ending the job")
            scanTask.cancel()
        }
        interrupt.resume()
        let result = await scanTask.result
        await scanner.waitUntilIdle()
        interrupt.cancel()
        await channel.close()
        let count = try result.get()
        if scanTask.isCancelled { print("stopped: \(count) page\(count == 1 ? "" : "s") saved") }

    case "decode-usb":
        guard let path = givenHost else { fail("decode-usb needs a capture file") }
        let bytes = max(0, Int(option("--bytes", in: arguments) ?? "16") ?? 16)
        let file = try [UInt8](Data(contentsOf: URL(fileURLWithPath: path)))
        let exchanges = Transcript.exchanges(try CaptureFile.bulkTransfers(in: file))
        if exchanges.isEmpty { print("no ScanSnap command blocks found") }
        for (index, exchange) in exchanges.enumerated() {
            print(String(format: "%4d ", index + 1) + Transcript.describe(exchange, bytesShown: bytes))
        }

    case "wifi-setup":
        let scanner = try await chosenScanner()
        print(describe(scanner))
        refuseIX1500(scanner, "wifi-setup (the iX1500's Wi-Fi setup is not known yet)")
        let client = WiFiScanner(transport: makeTransport(scanner.host), scanner: scanner,
                                 configuration: .init(clientMAC: WiFiScanner.Configuration.randomClientMAC(),
                                                      password: option("--password", in: arguments)))
        let reading = try await client.readNetworkSetup(listNetworks: arguments.contains("--networks"))
        printNetworkSetup(version: reading.version, settings: reading.settings, isJoined: reading.isJoined,
                          networks: reading.networks, pairedHosts: nil, reveal: false)

    case "info":
        let scanner = try await chosenScanner([.vens, .ssnr, .iX2500])
        print(describe(scanner))
        if scanner.wiFiProtocol == .iX2500 {
            let client = try webScanner(scanner)
            let info = try await client.readInfo()
            print("product: \(info.inquiry.vendor) \(info.inquiry.product), firmware \(info.inquiry.revision)")
            if let pages = info.pages { print("pages scanned: \(pages)") }
            if let pick = info.pickRoller { print("pick roller: \(pick)") }
            if let brake = info.brakeRoller { print("brake roller: \(brake)") }
            if arguments.contains("--feeder") {
                print(try await client.hopperHasPaper() ? "feeder holds paper" : "feeder empty")
            }
            break
        }
        if scanner.wiFiProtocol == .ssnr {
            let info = try await IX1500Scanner(transport: makeTransport(scanner.host)).readInfo()
            printInfo(info)
        } else {
            let client = WiFiScanner(transport: makeTransport(scanner.host), scanner: scanner,
                                     configuration: wifiConfiguration())
            printInfo(try await client.readInfo())
        }
        remember(scanner)

    case "power-off":
        let scanner = try await chosenScanner(changesSettings: arguments.contains("--set"))
        print(describe(scanner))
        refuseIX1500(scanner, "power-off (the iX1500 closed the connection on the iX500's E6 read)")
        let client = WiFiScanner(transport: makeTransport(scanner.host), scanner: scanner,
                                 configuration: wifiConfiguration())
        func shown(_ value: VENS.PowerOff) -> String {
            let time = value.minutes.map { $0 % 60 == 0 ? "\($0 / 60) h" : "\($0) min" } ?? "never"
            return time + " (" + value.bytes.map { String(format: "%02x", $0) }.joined(separator: " ") + ")"
        }
        if let setting = option("--set", in: arguments) {
            let choices: [String: VENS.PowerOff.Choice] = ["1h": .oneHour, "2h": .twoHours, "4h": .fourHours,
                                                           "8h": .eightHours, "never": .never]
            guard let choice = choices[setting.lowercased()] else { fail("--set takes 1h, 2h, 4h, 8h or never") }
            let change = try await client.setPowerOff(choice)
            print("power-off before: \(shown(change.before))")
            print("power-off now: \(shown(change.after))")
        } else {
            print("power-off: \(shown(try await client.readPowerOff()))")
        }
        remember(scanner)

    case "listen":
        let directory = URL(fileURLWithPath: option("--out", in: arguments) ?? ".")
        let scanOnButton = arguments.contains("--scan")
        if scanOnButton { try BatchFolder.check(directory) }
        guard let port = UInt16(option("--port", in: arguments) ?? "\(VENS.notificationPort)") else {
            fail("--port is a UDP port number")
        }
        let scanner = try await chosenScanner()
        print(describe(scanner))
        refuseIX1500(scanner, "listen; use scansnip ix1500 listen <address> --identity <file>")
        let settings = scanOnButton ? scanSettings(for: scanner) : nil
        let client = WiFiScanner(transport: makeTransport(scanner.host), scanner: scanner,
                                 configuration: wifiConfiguration())
        remember(scanner)
        let events = await client.standby(scanOnButton: settings, noticePort: port,
                                          listensForStartupNotice: !arguments.contains("--no-startup-port"))
        let start = Date()
        func stamped(_ line: String) {
            print(String(format: "[%7.2f] ", Date().timeIntervalSince(start)) + line)
        }
        let listenTask = Task { () throws -> Int in
            var pages = 0
            var batch: BatchFolder?
            defer { batch?.removeIfEmpty() }
            for try await event in events {
                switch event {
                case .listening(let port):
                    stamped("registered; listening for notices on UDP \(port). Press the Scan button"
                            + (scanOnButton ? " with a sheet in" : "") + "; Ctrl-C to stop.")
                case .notice(let notice, let bytes):
                    // Bytes 8-19: event, two sensor bytes, two panel bytes, counter. The lid-opened notice carries
                    // the scanner's IP and MAC at 20 and 24, so the rest is printed only for other notices.
                    let shown = notice.event == .lidOpened ? bytes[8..<20] : bytes[8...]
                    let hex = shown.map { String(format: "%02x", $0) }.joined(separator: " ")
                    stamped("notice \(notice.event), counter \(notice.counter): \(hex)")
                case .noticeFromAnotherAddress(let notice, let sender):
                    stamped("notice \(notice.event) from \(sender.map(String.init).joined(separator: ".")), not the "
                            + "scanner's address: another scanner, or this one with a new address (then stop and "
                            + "run again)")
                case .hardwareStatus(let status):
                    stamped("hardware status: " + status.map { String(format: "%02x", $0) }.joined(separator: " "))
                case .registeredAgain:
                    stamped("registered again after power-on")
                case .scanStarted(let longPage, let held):
                    batch?.removeIfEmpty()
                    batch = try BatchFolder.create(in: directory)
                    stamped("scan started" + (longPage ? ", long page" : "") + (held ? " (the button was held)" : ""))
                case .page(let page):
                    let folder = try batch ?? BatchFolder.create(in: directory)
                    batch = folder
                    let file = try folder.save(page.data, as: pageName(page))
                    pages += 1
                    stamped("page \(page.index + 1): \(page.data.count) bytes, \(file.relativePath)")
                case .scanEnded(let error):
                    batch?.removeIfEmpty()
                    batch = nil
                    stamped("scan ended" + (error.map { ": \($0)" } ?? "") + "; standing by")
                }
            }
            return pages
        }
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        interrupt.setEventHandler {
            print("stopping: releasing the scanner")
            listenTask.cancel()
        }
        interrupt.resume()
        let result = await listenTask.result
        await client.waitUntilIdle()
        interrupt.cancel()
        let count = try result.get()
        print("stopped: \(count) page\(count == 1 ? "" : "s") saved")

    case "owner":
        let home = ScanSnapHome.runningOnThisMac()
        print("ScanSnap Home on this Mac: " + (home.isEmpty ? "not running" : "running (\(home.joined(separator: ", ")))"))
        let scanner = try await chosenScanner([.vens, .ssnr])
        print(describe(scanner))
        if scanner.wiFiProtocol == .iX2500 { fail("iX2500 Wi-Fi ownership is unknown. Use info for device details.") }
        if scanner.wiFiProtocol == .ssnr {
            let identity = option("--identity", in: arguments).map { path -> IX1500Scanner.Identity in
                guard let data = FileManager.default.contents(atPath: path),
                      let identity = try? JSONDecoder().decode(IX1500Scanner.Identity.self, from: data) else {
                    fail("cannot read the identity in \(path)")
                }
                return identity
            }
            let transport = makeTransport(scanner.host)
            let client = identity.map {
                IX1500Scanner(transport: transport, configuration: .init(identity: $0, profiles: []))
            } ?? IX1500Scanner(transport: transport)
            let status = try await client.readStatus()
            remember(scanner)
            print("panel: \(status.panel); feeder \(status.hopperHasPaper.map { $0 ? "holds paper" : "empty" } ?? "unknown")")
            if status.panel == .scanButtonClient {
                print("held by a one-button client (as the ScanSnap iOS app): Scan goes to it"
                      + (status.chosenUser.map { "; \"\($0.name)\" gets the panel back when it leaves" } ?? ""))
            } else if let chosen = status.chosenUser {
                print("chosen on the panel: \"\(chosen.name)\", so Scan goes to its computer"
                      + (status.isThisUserChosen ? " (this identity's user)" : ""))
            } else {
                print("chosen on the panel: " + (status.chosenHostID == nil ? "nobody" : "a user the scanner does not list"))
            }
            print("users on the panel: " + (status.users.isEmpty ? "none listed"
                  : status.users.map { "\"\($0.name)\"" }.joined(separator: ", ")))
            if identity != nil, status.thisUser == nil { print("this identity's user is not on the panel: run ix1500 add-user") }
            break
        }
        let client = WiFiScanner(transport: makeTransport(scanner.host), scanner: scanner,
                                 configuration: wifiConfiguration())
        let owner = try await client.owner()
        remember(scanner)
        switch owner {
        case .nobody:
            print("held by: nobody (registered and released); a Scan-button press reaches no app until one stands by")
        case .computerOnUSB:
            print("held by: a computer over USB, which gets Scan-button presses until a client stands by over Wi-Fi "
                  + "(registering was accepted)")
        case .thisClient:
            print("held by: this client")
        case .anotherClient(let holder):
            guard let holder else {
                print("held by: another client that discovery does not name")
                break
            }
            let ip = holder.ipAddress.map(String.init).joined(separator: ".")
            let here = holder.ipAddress == scanner.localIPv4 ? ", on this Mac" : ""
            let what = switch holder.kind {
            case .mobile: "a mobile registration (the ScanSnap app, or an app using this package)"
            case .pairedHost: "a paired computer: ScanSnap Home"
            case .other(let status): "hold status \(status), not yet understood"
            }
            print("held by: \(ip)\(here), \(what); Scan-button presses go there")
        }

    case "discover":
        if let host = givenHost {
            print(describe(try await ScannerDiscovery.find(using: makeTransport(host))))
        } else {
            let browser = BroadcastBrowser(alwaysProbeSubnet: arguments.contains("--probe-subnet"))
            let found = try await browser.browse(timeout: .seconds(5))
            if found.isEmpty { print("No scanner answered.") }
            for scanner in found { print(describe(scanner)) }
        }

    case "scan":
        let directory = URL(fileURLWithPath: option("--out", in: arguments) ?? ".")
        let scanner = try await chosenScanner()
        print(describe(scanner))
        refuseIX1500(scanner, "scan; use scansnip ix1500 scan <address> for a mobile scan")
        let settings = scanSettings(for: scanner)
        let transport = makeTransport(scanner.host)
        let client = WiFiScanner(transport: transport, scanner: scanner, configuration: wifiConfiguration())
        remember(scanner)
        // Firmware for --metadata, read as `scansnip info` does (its own session, released before the scan).
        let info = writesMetadata ? try? await client.readInfo() : nil
        if writesMetadata, writesSerial, scanner.announcement.serialNumber == nil {
            print("the scanner was renamed, so its Wi-Fi name has no serial number: none written")
        }
        let batch = try BatchFolder.create(in: directory)
        defer { batch.removeIfEmpty() }
        print("Put a sheet in the scanner.")
        // On automatic the iX100 picks; ScanProvenance then reads it from the page's file if the file gives it.
        let resolution: Int? = switch settings {
        case .iX100(let parameters): [.dpi150: 150, .dpi200: 200, .dpi300: 300][parameters.resolution]
        case .iX500(let parameters, _): parameters.resolution
        }
        let pages: AsyncThrowingStream<WiFiScanner.Page, Error> = switch settings {
        case .iX100(let parameters): await client.scan(parameters)
        case .iX500(let parameters, let includeBacks): await client.scan(parameters, includeBacks: includeBacks)
        }
        // The scan runs as a task, so Ctrl-C or a failed write can cancel it; the tool then waits for the
        // library to end the job and release the scanner before exiting (an iX100 left mid-job stays busy).
        let pageResolution = resolution
        let scanTask = Task { () throws -> Int in
            var count = 0
            for try await page in pages {
                let name = pageName(page)
                let provenance = writesMetadata
                    ? ScanProvenance(page: page, scanner: scanner, info: info, resolution: pageResolution,
                                     software: softwareName, includingSerialNumber: writesSerial)
                    : nil
                let data = stampedData(name, original: page.data) { try page.data(stampedWith: provenance) }
                let file = try batch.save(data, as: name)
                count += 1
                print("page \(page.index + 1): \(page.data.count) bytes, \(file.relativePath). Put in another sheet, or wait to finish.")
            }
            return count
        }
        signal(SIGINT, SIG_IGN)
        let interrupted = Counter()
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        interrupt.setEventHandler {
            print("stopping: ending the job and releasing the scanner")
            _ = interrupted.next()
            scanTask.cancel()
        }
        interrupt.resume()
        let result = await scanTask.result
        await client.waitUntilIdle()
        interrupt.cancel()
        let count = try result.get()
        let skipped = await client.blankPagesSkipped
        let verb = interrupted.next() > 1 ? "stopped" : "done"
        print("\(verb): \(count) page\(count == 1 ? "" : "s")"
              + (skipped > 0 ? ", \(skipped) blank sheet\(skipped == 1 ? "" : "s") skipped (no image came back)" : ""))

    case "ix2500":
        guard givenHost == "scan", let host = arguments.first, !host.hasPrefix("--"),
              let output = option("--out", in: arguments) else {
            fail("use scansnip ix2500 scan <address> --out <dir>")
        }
        let profile = option("--profile", in: arguments).map { value in
            guard let id = UUID(uuidString: value) else { fail("--profile needs a UUID") }
            return id
        }
        let directory = URL(fileURLWithPath: output)
        let scanner = try await ScannerDiscovery.find(using: NetworkTransport(host: host))
        print(describe(scanner))
        let client = try webScanner(scanner)
        let code = scanner.announcement.ix2500Status?.requiresDeviceCode == true ? readDeviceCode() : nil
        let key = "scansnip.ix2500.connector"
        let connector = UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
        UserDefaults.standard.set(connector.uuidString, forKey: key)
        let batch = try BatchFolder.create(in: directory)
        defer { batch.removeIfEmpty() }
        print("Starting an experimental colour duplex scan at 300 dpi. Ctrl-C cancels the job.")
        let scanTask = Task {
            try await client.scan(connector: connector, deviceCode: code, profile: profile) { page in
                let file = try batch.save(page.data, as: pageName(page))
                print("page \(page.index + 1): \(page.data.count) bytes, \(file.relativePath)")
            }
        }
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        interrupt.setEventHandler { scanTask.cancel() }
        interrupt.resume()
        let result = await scanTask.result
        interrupt.cancel()
        print("done: \(try result.get()) pages")

    case "ix1500":
        guard let action = givenHost, ["scan", "listen", "add-user", "update-user", "remove-user"].contains(action) else {
            print(usage); exit(2)
        }
        guard let host = arguments.first, !host.hasPrefix("--") else { fail("ix1500 \(action) needs the scanner's address") }
        let direct = action == "scan"
        let scanButton = direct || (action == "listen" && arguments.contains("--scan-button"))
        let identity: IX1500Scanner.Identity
        if direct {
            let found = try await ScannerDiscovery.find(using: NetworkTransport(host: host))
            guard found.wiFiProtocol == .ssnr, found.model == .iX1500 || found.model == .iX1600 else {
                fail("ix1500 scan needs an iX1500 or iX1600 on Wi-Fi")
            }
            if let warning = found.untestedWarning { print(warning) }
            identity = .generate(name: "ScanSnip")
        } else {
            guard let identityPath = option("--identity", in: arguments) else { fail("ix1500 \(action) needs --identity <file>") }
            identity = try panelIdentity(at: identityPath, in: arguments, create: action == "add-user" || scanButton,
                                         rename: action == "update-user",
                                         colorNote: action == "listen" ? "; written when this user is chosen" : "")
        }
        let directory = URL(fileURLWithPath: option("--out", in: arguments) ?? ".")
        let profiles = scanButton ? [] : panelTiles(for: identity, in: arguments)
        var configuration = IX1500Scanner.Configuration(identity: identity, profiles: profiles)
        configuration.includeBacks = !arguments.contains("--front-only")
        if scanButton {
            configuration.mode = .scanButton
            let blackAndWhite = arguments.contains("--black-and-white")
            if blackAndWhite {
                configuration.parameters.colorMode = .blackAndWhite
                configuration.parameters.resolution = 600
            }
            if let dpi = option("--dpi", in: arguments) {
                let allowed = blackAndWhite ? VENS.ScanParameters.blackAndWhiteResolutions : VENS.ScanParameters.resolutions
                guard let value = Int(dpi), allowed.contains(value) else {
                    fail("--dpi takes " + allowed.map(String.init).joined(separator: ", ")
                         + (blackAndWhite ? " in black and white" : ""))
                }
                configuration.parameters.resolution = value
            }
        } else if arguments.contains("--black-and-white") {
            fail("--black-and-white needs --scan-button")
        }
        // IX1500Scanner asks for a long page (863 mm); this asks for the automatic size (373 mm), on which a longer
        // sheet jams (test plan 2.6b). At 600 dpi the automatic size is sent anyway (SSNR.wiFiParameters).
        if arguments.contains("--automatic-size") { configuration.parameters.pageSize = .automatic }
        let client = IX1500Scanner(transport: makeTransport(host), configuration: configuration)
        if direct {
            let batch = try BatchFolder.create(in: directory)
            defer { batch.removeIfEmpty() }
            print("Starting a mobile scan. No button press needed.")
            let job = Task {
                try await client.scan { page in
                    let file = try batch.save(page.data, as: pageName(page))
                    print("page \(page.index + 1): \(page.data.count) bytes, \(file.relativePath)")
                }
            }
            signal(SIGINT, SIG_IGN)
            let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
            interrupt.setEventHandler { job.cancel() }
            interrupt.resume()
            let result = await job.result
            interrupt.cancel()
            try result.get()
            print("Mobile scan finished")
            break
        }
        if action == "add-user" {
            switch try await client.addUser() {
            case .added:
                print("user \"\(identity.name)\" added: choose it on the touch panel while `ix1500 listen` runs")
            case .alreadyAdded:
                print("the scanner already lists this identity's user; nothing written")
            }
            exit(0)
        }
        if action == "update-user" {
            switch try await client.updateUser() {
            case .updated: print("user \"\(identity.name)\" updated on the panel")
            case .unchanged: print("the panel already shows this user as configured; nothing written")
            }
            exit(0)
        }
        if action == "remove-user" {
            switch try await client.removeUser() {
            case .removed: print("user \"\(identity.name)\" and its tiles removed from the panel")
            case .notOnPanel: print("the scanner does not list this identity's user; nothing written")
            }
            exit(0)
        }
        try BatchFolder.check(directory)
        let events = await client.standby()
        let start = Date()
        func stamped(_ line: String) {
            print(String(format: "[%7.2f] ", Date().timeIntervalSince(start)) + line)
        }
        let listenTask = Task { () throws -> Int in
            var pages = 0
            var batch: BatchFolder?
            defer { batch?.removeIfEmpty() }
            for try await event in events {
                switch event {
                case .connected where scanButton:
                    stamped("connected; listening on UDP \(identity.hostPort). The panel shows one Scan button for "
                            + "\"\(identity.name)\": press it with a sheet in; Ctrl-C to stop.")
                case .connected:
                    stamped("connected; listening on UDP \(identity.hostPort). Press Scan on one of this user's "
                            + "profiles with a sheet in; Ctrl-C to stop.")
                case .profilesWritten:
                    stamped("this user is chosen on the panel: its profile written to the scanner")
                case .chosenOnPanel:
                    stamped("this user is chosen on the panel")
                case .notChosenOnPanel:
                    stamped("another user is chosen on the panel: choose this one there for Scan to come here")
                case .statusChanged(let status):
                    stamped("status " + status.map { String(format: "%02x", $0) }.joined(separator: " "))
                case .waitingForPanel:
                    stamped("another user is chosen on the touch panel: choose this one there (trying again every 3 s)")
                case .notice(let notice):
                    stamped("notice \(notice.kind), counter \(notice.counter)")
                case .scanButton(let profile):
                    stamped("Scan pressed" + (scanButton ? "" : " with " + (profile.map { "\"\($0.name)\" on the panel" } ?? "no profile named"))
                            + tileSettings(profile))
                case .notOurProfile:
                    stamped("that profile is another user's: not scanning")
                case .scanStarted(_, let longPage, let held):
                    batch?.removeIfEmpty()
                    batch = try BatchFolder.create(in: directory)
                    stamped("scan started" + (held ? " (Scan held: long page)" : longPage ? ", long page" : ""))
                case .page(let page):
                    let folder = try batch ?? BatchFolder.create(in: directory)
                    batch = folder
                    let file = try folder.save(page.data, as: pageName(page))
                    pages += 1
                    stamped("page \(page.index + 1): \(page.data.count) bytes, \(file.relativePath)")
                case .scanEnded(let error):
                    batch?.removeIfEmpty()
                    batch = nil
                    stamped("scan ended" + (error.map { ": \($0)" } ?? "") + "; standing by")
                }
            }
            return pages
        }
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        interrupt.setEventHandler {
            print("stopping: leaving the scanner")
            listenTask.cancel()
        }
        interrupt.resume()
        let result = await listenTask.result
        await client.waitUntilIdle()
        interrupt.cancel()
        let count = try result.get()
        print("stopped: \(count) page\(count == 1 ? "" : "s") saved")

    default:
        print(usage)
        exit(2)
    }
} catch ScannerError.taken(let taker) {
    let who = switch taker {
    case .usb: "a computer over USB"
    case .mobileRegistration: "a mobile registration"
    case .other(let reason): "reason \(reason)"
    }
    fail("another client took the scanner (\(who)); this one no longer holds it")
} catch let error as ScannerError {
    fail("\(error)")
} catch let error as BatchFolder.SaveError {
    fail("\(error). The scan stopped there: no later page was saved")
} catch {
    fail("\(error)")
}

/// A tile's settings chosen on the panel, as `; panel: black and white, front only, quality auto`, or "".
func tileSettings(_ profile: SSNR.Profile?) -> String {
    guard let settings = profile?.scanSettings else { return "" }
    let mode = settings.colorMode.map { "\($0)" } ?? "unknown mode"
    let sides = settings.sides.map { $0 == .both ? "both sides" : "front only" } ?? "unknown sides"
    let quality = settings.quality.map { "quality \($0)" } ?? "unknown quality"
    return "; panel: \(mode), \(sides), \(quality)"
}
