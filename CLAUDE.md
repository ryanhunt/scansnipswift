# CLAUDE.md

Guidance for AI coding agents (and humans) working on scansnipswift: Swift packages for Fujitsu/Ricoh ScanSnap
scanners, for iOS, iPadOS and macOS apps, with no UI. Read docs/DEVELOPER-GUIDE.md for the API and its configuration (client
timeouts, ports, the scanner's stored settings), docs/PROTOCOL-iX500-WiFi.md before touching Wi-Fi code, and
docs/ROADMAP.md for what is next.

## Ground rules

- **This repository is public. Never commit anything personal:** scanner serial numbers (they are also in the
  Wi-Fi name, `iX500-<serial>`, and the last four characters are the factory Wi-Fi password), real IP or MAC
  addresses (use `192.0.2.x` and locally administered MACs such as `02:...`), host IDs read from a real
  scanner, host names, emails, or text from scanned documents.
- **Never commit scans or packet captures.** `.gitignore` blocks images, PDFs, pcaps, `scans/` and
  `captures/`. Test data is synthetic, built in code.
- **Hardware the maintainer owns: iX500, iX100 and iX1500** (the iX1500 since 2026-12-05: over Wi-Fi
  discovery, `IX1500Scanner`'s reads, its own panel user and a scan from its tile, also from an iPhone in one-button mode;
  over USB on a Mac, scans with the iX500's sequence, the setup reads, and the panel (our user added, updated and removed, Scan from its tile); and on an iPad through the driver: scans, and the panel from the demo app). Do not claim support for other models. Anything not run on one of those is "not yet
  checked on hardware", and docs must say so. The maintainer has no plans to buy more (2026-12-06), so other models are
  driven from public information only: `ScanSnapModel.hardwareCheck` `.untested(basis:)`, the nearest checked sequence
  (`usbSequence`, `wiFi`), a warning (`untestedWarning`, `USBScanner.Progress.untestedModel`, the log), and no setup
  writes. Never mark one `.checked` without a run on hardware, and never drive an undocumented dialect.
- **Licences.** Upstreams are MIT: [holgerkrupp/Scan](https://github.com/holgerkrupp/Scan) (Swift),
  [elte0/scansnack](https://github.com/elte0/scansnack) (Python) and
  [thomergil/open-scansnap](https://github.com/thomergil/open-scansnap) (Python; its `AGENTS.md` holds
  hardware-tested iX500 notes). Code adapted from any of them keeps the credit in LICENSE and a comment
  naming the file and upstream commit; facts taken from them are credited in a comment or the docs.
  - **Do not copy GPL code.** SANE's `fujitsu` backend, open-scansnap's SANE fork (branch `vens`, where its
    Wi-Fi and USB transport live) and [bramheerink/scansnap](https://github.com/bramheerink/scansnap) are
    GPL. Several of Scan's USB files are ports of SANE or copy its tables, so for Scan's
    `FujitsuSCSIOverUSB/` and `EpjitsuUSB/` folders take **facts only** (command bytes, offsets, quirks,
    observed behaviour) and write the code fresh.
  - The package stays MIT with no copyleft code, so closed-source apps can use it.
  - **No third-party dependencies.** Scan's USB layer links Homebrew's libusb (LGPL) and needs sandbox
    exceptions; this package must use Apple frameworks (IOUSBHost on macOS, DriverKit on iPadOS).

## Commands

```bash
swift build && swift test                       # macOS; no scanner needed
xcodebuild -scheme ScanSnip-Package -destination 'generic/platform=iOS Simulator' build
swift build --package-path Tools/scansnip       # the hardware-check tool
swift test --package-path Tools/scansnip        # its saved scanner and batch folders; no scanner needed
Tools/scansnip/.build/debug/scansnip scan <scanner IP> --trace [--dump <dir>]
Tools/scansnip/.build/debug/scansnip owner <iX1500 IP> [--identity <file>]   # who is chosen on its panel; no registration (info and discover take it too)
Tools/scansnip/.build/debug/scansnip listen <scanner IP> [--scan]   # hold the scanner, print notices; --scan scans on the Scan button
Tools/scansnip/.build/debug/scansnip usb scan --model ix100 --out <dir>   # on USB, plugged straight into the Mac; --model or --location is required with both scanners plugged in
Tools/scansnip/.build/debug/scansnip usb wifi [--networks]   # iX500's Wi-Fi setup over USB, read only, no secrets
Tools/scansnip/.build/debug/scansnip usb wifi --reapply      # rejoin its current network (a write; ask first)
Tools/scansnip/.build/debug/scansnip usb wifi --join <SSID>  # join another network; the user types the passphrase (a write; ask first)
Tools/scansnip/.build/debug/scansnip usb wifi --dhcp | --fixed <ip> --netmask <m> --gateway <g>   # the scanner's address (a write; ask first)
Tools/scansnip/.build/debug/scansnip usb rename <name> | --factory   # the name discovery announces (a write; ask first)
Tools/scansnip/.build/debug/scansnip [usb] power-off [--set 1h|2h|4h|8h|never]   # iX500 automatic power-off, Wi-Fi or USB (--set is a write; ask first)
Tools/scansnip/.build/debug/scansnip usb listen --model ix500 [--scan]   # stand by for the Scan button over USB, print status changes
Tools/scansnip/.build/debug/scansnip usb mac                 # the scanner's Wi-Fi MAC over USB (no writes), then find it on Wi-Fi
Tools/scansnip/.build/debug/scansnip usb cloud-off           # iX100: turn ScanSnap Cloud mode off for good (runs erase_token; a write; ask first)
Tools/scansnip/.build/debug/scansnip usb panel [--identity <file>]          # iX1500: the panel's users and tiles over USB (no writes)
Tools/scansnip/.build/debug/scansnip usb panel --add-user --identity <file> # iX1500: add our panel user over USB (a write; ask first)
Tools/scansnip/.build/debug/scansnip usb panel --update-user --identity <file> [--name <n>] [--color <id>] # iX1500: its name, colour, tile (a write; ask first)
Tools/scansnip/.build/debug/scansnip usb panel --remove-user --identity <file> # iX1500: remove it, another user chosen (a write; ask first)
Tools/scansnip/.build/debug/scansnip usb listen --identity <file> --scan    # iX1500: stand by as that user, scan from its tile (writes its tiles; ask first)
Tools/scansnip/.build/debug/scansnip usb recover             # drop what a killed session left queued, then identify (no writes)
Tools/scansnip/.build/debug/scansnip usb --transport iousblib        # any usb command: auto (default), iousbhost or iousblib
Tools/scansnip/.build/debug/scansnip decode-usb captures/<file>.pcapng   # commands in a USB capture
cd Examples/ScanSnipDemo && xcodegen generate && xcodebuild -project ScanSnipDemo.xcodeproj -target ScanSnipUSBDriver -sdk driverkit build CODE_SIGNING_ALLOWED=NO   # the iPad driver, unsigned
```

`--trace` prints each command and the shape of each reply (Wi-Fi frames, or USB commands with their status); `--dump` also saves raw image reads. For the demo
app: `cd Examples/ScanSnipDemo && xcodegen generate`, build with `-allowProvisioningUpdates`, install with
`xcrun devicectl device install app`, launch with `... process launch <bundle id> -- -scannerHost <ip>
-autoScan YES`, and read its log with `devicectl device copy from --domain-type appDataContainer --source
Documents/scansnip-log.txt`. Both stay
local: scans and dumps can hold documents, so keep them out of the repo.

## Layout

| Path | Role |
|---|---|
| `Sources/ScanSnipProtocol/VENS*.swift` | iX500 Wi-Fi wire format, no I/O: framing, discovery and notices, registration, SCSI-tunnel commands and scan parameters |
| `Sources/ScanSnipProtocol/SCSISense.swift` | Sense data and paper problems, shared by USB and Wi-Fi |
| `Sources/ScanSnipProtocol/ScanSnapModel.swift` | The models this package knows: USB IDs, duplex, touch panel, Wi-Fi protocol (`.vens`, `.ssnr` or `.undocumented`), `usbSequence` (`.duplexJPEG`, `.iX100` or `.s1500`; `ScanSnapModel.usb` lists the USB ones), `hardwareCheck` (`checked` lists the three run on hardware; the rest are untested, with `untestedWarning`) |
| `Sources/ScanSnipProtocol/VENSiX100.swift` | iX100 scan settings, the sheet-loaded bit, joining multi-read pages |
| `Sources/ScanSnipProtocol/FujitsuUSB.swift` | USB wire format: the 31-byte command block, status packet, scan CDBs, window data (colour or grey) and the limits page (`VitalProductData`); the page counters (`READ COUNT`, `PageCount`) are in `FujitsuUSBPageCount.swift` |
| `Sources/ScanSnipProtocol/FujitsuUSBS1500.swift` | The S1500, S510 and S500's USB scan (`FujitsuUSB.S1500`), from holgerkrupp/Scan's S1500 transcripts: a window per side, the 1024-entry gamma, the read-image control, 32 KiB reads, colour layouts; not checked on hardware |
| `Sources/ScanSnipProtocol/FujitsuUSBiX500.swift` | The iX500's USB scan as ScanSnap Home sends it: both sides, JPEG tables, side reads, page size, fixing the JPEG's height |
| `Sources/ScanSnipProtocol/VENSPowerOff.swift` | Automatic power-off: `E6` over Wi-Fi, `GET`/`SET POWOFF TIME ` over USB, the values Home writes |
| `Sources/ScanSnipProtocol/VENSWiFiTool.swift` | Control command `0x40`: the same setup reads over Wi-Fi (iX100), request and reply framing |
| `Sources/ScanSnipProtocol/NetworkSetup.swift` | The Wi-Fi setup session over USB (`SETUP NET CMD`, iX500 and iX100): read requests, the reply header, the network list, the settings INI, decoding and encoding its secrets, the join (`0x1006`, its result code), the address (`0x1003`, DHCP or fixed) and the name (`0x1002` with the port write `0x100A`), the scanner's Wi-Fi MAC in the network state; the iX100's ScanSnap Cloud sign-out (`0xF001`, `0xF003` with `erase_token`'s path only); `USBScanner.readNetworkSetup`, `readWiFiMACAddress`, `reapplyNetwork`, `joinNetwork`, `setAddressing`, `rename` and `turnOffCloudMode` send it |
| `Sources/ScanSnipUSB/` | The USB client: `SCSIChannel`, `BulkCommand` (the framing every channel shares), `IOUSBHostChannel` (macOS, unsandboxed), `IOUSBLibChannel` (macOS, sandboxed or not), `USBChannel` (`USBTransport`: `open()` picks one, `connected()`, the shared registry walk), `DriverKitChannel` (iPadOS), the `USBScanner` actor |
| `Sources/CScanSnipIOUSBLib/` | macOS only: C calls into IOKit's IOUSBLib plug-in (`IOUSBInterfaceInterface300`: open, bulk pipes, `ReadPipeTO`/`WritePipeTO`, stall clears) for `IOUSBLibChannel`; COM-style C that Swift cannot call cleanly |
| `Sources/CScanSnipDriverKit/` | C client for the iPadOS driver (IOKit has no Swift module on iOS) and the selector contract the driver includes |
| `Drivers/ScanSnipUSBDriver/` | The DriverKit driver extension for M-series iPads (C++ `.iig`/`.cpp`, personality, entitlements, Settings bundle); built and embedded by the demo's `ScanSnipDemoUSB` target |
| `Sources/ScanSnipMetadata/` | Optional `ScanProvenance`: scan information into JPEG/PNG/TIFF without re-encoding (ImageIO), and into a `PDFDocument`'s info; the page initialisers are in `ScanSnipScanner` and `ScanSnipUSB`. Same shape as phastphotoswift's |
| `Sources/ScanSnipHomeImages/` | macOS only: model pictures from the user's installed ScanSnap Home (asset names `icn_<model>_s` and `<model>` in its `Assets.car`, and `SshResident.app`'s `<model>.png`, as of Home 4.2). Never copy them into the repo: they are PFU's |
| `Sources/ScanSnipCapture/` | Tooling: reads USB captures (pcap/pcapng, USBPcap or usbmon) and rebuilds the commands; `scansnip decode-usb`, docs/CAPTURING-USB.md |
| `Sources/ScanSnipScanner/` | The Wi-Fi client: transport protocols, Network.framework transport, discovery (`ScannerDiscovery`, BSD-socket `BroadcastBrowser`), the `WiFiScanner` actor |
| `Sources/ScanSnipTesting/` | The `ScanSnipTesting` product, for apps' tests: `SimulatedScanner` (an in-memory iX100 or iX500 that keeps the rules learned on hardware; extend it when a new one is found) and `FakeIX1500`. Our tests reach their internals with `@testable import`; `Tests/ScanSnipTestingTests` uses only the public API |
| `Tools/scansnip/` | A separate package: the command-line tool for checking against real scanners. `ScansnipSupport` holds what is tested: which scanner a command with no address may use (`savedOrOnlyScanner`, `SavedScanner`), `BatchFolder`, a new folder per scan that never replaces a file (the demo app compiles both files), and `strayWords`, which stops a command given an address where it would not be read (a new option that takes a value goes in `valueOptions`) |
| `Examples/ScanSnipDemo/` | A SwiftUI demo app (XcodeGen `project.yml`): `ScanSnipDemo` (Wi-Fi) and `ScanSnipDemoUSB` (iPad, driver embedded); team and bundle IDs only in the git-ignored `Config/Local.xcconfig` |
| `docs/DEVELOPER-GUIDE.md` | The full API and each model's behaviour, for app developers and AI agents; the README is the short overview |
| `docs/PROTOCOL-iX500-WiFi.md` | Copy of ScanSnack's iX500 protocol notes, then open-scansnap's findings; our hardware findings go in its last section |
| `docs/PROTOCOL-iX100-WiFi.md` | Our own iX100 notes from hardware and an iOS-app capture |
| `docs/PROTOCOL-iX1500-WiFi.md` | Our iX1500 notes on top of ScanSnack's: the touch panel's profile list (version 3), ScanSnap Home adding the scanner, our own user and tile; and ScanSnap Home for Windows driving the panel over USB |
| `Sources/ScanSnipProtocol/SSNRUSB.swift` | The iX1500's panel calls over USB (`SSNR.USBPanel`: the five `SETUP PROF INFO` steps); MODE SELECT page `2C` is `FujitsuUSB.PanelMode` |
| `Sources/ScanSnipProtocol/SSNR.swift`, `Sources/ScanSnipScanner/IX1500Scanner.swift` | The iX1500's `ssNR` wire format, and the client that adds its own panel user (`addUser`), stands by as it, rewrites its tiles whenever that user is chosen, and scans from them; `readInfo` and `readStatus` (the chosen user) without registering |

## Scanner facts that cost time to learn (from the upstreams)

- **iX500 Wi-Fi pairing is USB-only.** The scanner's host table (the computers allowed on Wi-Fi) is written
  only over USB, with SEND DIAGNOSTIC commands (`CLR HOSTID ADATA`, then `REG HOSTID DATA `); pairing clears
  the table, so it evicts every other computer; it holds one computer: `REG` without `CLR`, and a second `REG` after
  one, are refused (`ff 00`, table unchanged; checked 2026-11-30, firmware 0U00). An unknown host ID gets −7. ScanSnap Home's host ID for a
  Mac is its `en1` (else `en0`) MAC shifted left 16 bits (`VENS.hostID(mac:)`).
- **A renamed iX500 hides its serial** (2026-11-30): after ScanSnap Home's setup named it `ix500`, discovery
  announced that name, so the factory password cannot be derived; pass `Configuration.password`. Keep the
  password in the keychain (`security add-generic-password -a scansnip -s scansnip-ix500 -w`), never in chat.
- **Mobile registrations skip the host table.** The ScanSnap iOS app registers with reserve mode 1 (body
  offset 4) and a zero host ID, and the scanner checks only the password (`Registrant.mobile`). Reserve mode
  0 without pairing gets −6. Checked on the iX100 (firmware 0V00) and the iX500 (0U00, 2026-11-30).
- **The Scan button reaches a mobile registration** (iX500 and iX100, 2026-11-30): register with a notification
  port (any port), keep heartbeats going, and the scanner sends event `0x01` to it; `WiFiScanner.standby(scanOnButton:)`
  then scans on the same registration. An iX100 in Cloud mode sends the press to the registered host, not the cloud,
  and feeds over Wi-Fi. The notice is the same for a press and a 3-second hold: read the hardware status after
  it (byte 4 `21`, `VENS.scanButton`) and scan the iX500 with `PageSize.longPage`, or a receipt over 373 mm is cut. Holding it makes the scanner busy (−4) for everyone else; on iOS it works only
  while the app runs.
- **The same scanner on USB and Wi-Fi: its MAC address** (iX500, firmware 0U00, 2026-12-05): the network state
  (`SETUP NET CMD` `0x07`) holds the scanner's Wi-Fi MAC as text at 304, the same as the discovery reply's at 28
  (`USBScanner.readWiFiMACAddress`, `Announcement.hasMACAddress`). The serial would not do: a renamed scanner hides it. The MAC holds no part of the serial, so it gives no factory password.
- **The Scan button over USB is a 0.1 s pulse** (iX500, firmware 0U00, 2026-12-05): no notices on USB, so poll the
  hardware status (`USBScanner.standby`, every 40 ms). Byte 4 is `01` for about 0.1 s as a press is let go; a hold is
  `20` while still down (once the button flashes), `21` for about 0.1 s on release, then `00`. A 100 ms poll caught
  each pulse only once. A button scan must not wait for a next sheet: one put in for the next press was pulled in.
- **Discovery names the Wi-Fi holder** (iX500 and iX100, 2026-12-01): the IP at 120 is the holder's from registration
  until release, then 0.0.0.0; the state word's last byte is `03` for a mobile registration (`VENS.Announcement.holder`).
  The host ID at 124 is no guide. ScanSnap Home holding the iX100's or iX500's USB showed as `02`
  (with both plugged in it took only the iX100's), still accepted a Wi-Fi
  registration, and got the button only until a Wi-Fi client stood by, which then got it instead (Home did nothing).
  `WiFiScanner.owner()` settles it by registering and releasing (`.computerOnUSB` for `02`).
- **A mobile registration takes the iX500 from a paired host** (state `04`, ScanSnap Home's way in, seen with Home for
  Windows; 2026-12-01) and gets the Scan button; Home takes it back once it is free; a mobile holder blocks everyone (−4). So `owner()` must not register over a paired holder.
  Pairing a device over USB works (`USBScanner.pair`, then `Configuration.pairedHostID`); `CLR` of an empty table
  answers `80 00`, which is success (byte 0 & 0x7F).
- **Notice `0x11` means the scanner was taken** (iX500, 2026-12-03): sent to the holder's notification port the
  moment another client takes it; byte 17 says who (`00` USB, `01` a mobile registration; `VENS.Notice.Event.taken`).
  `standby` then ends with `ScannerError.taken` and sends no release. ScanSnap Home's Wi-Fi framework names every notice (`ReleaseForForceRelease` for this one; table in the protocol
  notes). It cost several rounds of guessing (host table, paper, power-off) before the names were read from Home.
- **A standby that loses its registration says nothing** (iX500, 2026-12-21, `listensForStartupNotice: false`):
  after the lid was closed and opened, and after 70 s without heartbeats, the stream stayed open with no error and
  no button notice; heartbeats alone do not register again. The lid-closed notice does arrive on the button port.
  Discovery shows it (no holder, state `01`); a new `standby` registers at once. ScanSnap Home for macOS then
  binds 53220 itself and shows no port warning.
- **Register before any other control command, and always end a job.** The iX100 closes a status request
  sent before registering. A job released without `D6` leaves it answering −4 (busy) to everyone until it is
  power-cycled.
- **iX100: feed only a loaded sheet.** `C2` byte 3 bit 7 clears when a sheet reaches the slot; byte 2 bit 7
  sets once it is loaded. Feed on byte 2 (`VENS.iX100SheetReady`), as the iOS app does.
- **iX100: blank sheets come back with no image** (a read of just the chunk header and end of medium): the
  scanner's own blank-page removal, `D4` byte 8 `E0` (`80` turns it off; iOS-app captures, 2026-11-30;
  `IX100ScanParameters.removesBlankPages`). It looked like a protocol bug for several rounds: test with marked
  sheets, and do not read an empty page as a client bug. ScanSnap Home does not use it for the iX500 over USB (same
  commands with removal on or off; it drops blank sides on the computer), but the iX500 over Wi-Fi honours byte 8
  `E0` too (`ScanParameters.removesBlankPages`, off by default; 2026-11-30).
- **iX100: two slips side by side are two images of one feed** (2026-12-01): after image 0, `C2` byte 2 still reads
  loaded; send `E0` and read index 1 in the same job, as the iOS app does. A `D6` straight after the first read
  drops the second slip without an error, which looked like the crop keeping one document.
  Over USB the scanner splits nothing: one uncropped full-width image holds both slips (host-side work).
  The iX500 never splits them (Wi-Fi, 2026-12-01): one whole-width image per side holds both. It did not detect
  two small slips at all (3 × 4 in, pushed down); longer items were detected.
- **iX100: big pages come in several reads,** each after the first starting with 43 bytes to drop
  (`VENS.iX100ContinuationPrefixLength`); the chunk number stays 0.
- **Discovery without an address works on iOS.** Network.framework cannot broadcast, so `BroadcastBrowser` uses
  BSD sockets. A development build on iOS 27.2.1 broadcast without the multicast entitlement, though Apple
  documents that it is needed (request it before shipping); where a broadcast is refused or unanswered, the
  browser probes each address on the subnet (unicast needs no entitlement).
- **A low iX100 battery looks like a protocol bug.** At 6% it dropped sessions after 35-57 s. The status reply
  (`VENS.ControlStatus`, or `scansnip info`) gives the level; check it first.
- **iOS background:** about 30 s of `beginBackgroundTask` time; a suspended app cannot end a job, so stop with
  `stopAfterCurrentSheet()` while time remains (the demo app shows how).
- **Send each control command the moment the 16-byte greeting arrives.** An iX100 left waiting about a second
  closes the connection with no answer, which looks like a protocol error. It cost three wrong guesses.
- **The client MAC is the session identity, but need not be real.** A registration starts a reservation
  keyed to the frame's MAC; other MACs get −4 until it ends. The scanner accepts any MAC, so send a stable,
  locally administered one per host (macOS and iOS hide the real one).
- **Reservations expire.** Without heartbeats (`VENS.heartbeatFlag`, at least every 10 s) the scanner drops
  a reservation about 40 s after registration. Control command `0x12` releases it.
- **The Wi-Fi command set is not the USB one.** Wi-Fi uses vendor CDBs `C2 D5 D8 E9 D4 E0 28 D6` and rejects
  SET WINDOW, OBJECT POSITION, SCAN and the like (sense 5/20/00). USB uses Fujitsu's SCSI-over-USB set
  (SET WINDOW, OBJECT POSITION, READ, etc.) inside a 31-byte wrapper.
- The iX500 always scans colour and both sides, as JPEGs. ScanSnack's notes say Wi-Fi pages arrive rotated by
  180°, but a slip loaded top edge first came upright over Wi-Fi and USB (2026-11-30); over Wi-Fi the scanner's
  password is the settings file's `PwdCode`. The JPEG has the sheet's height at 300 dpi but the whole 373 mm window's at
  600 dpi (5224 × 8808; 2026-12-12): `WiFiScanner` reads the image information after each sheet and cuts to its lines. Over Wi-Fi the iX500 crops to the paper with the iX1500's iOS-app block (`cropsToPaper`, on by default), in colour at 150, 200, 300 and 600 dpi at the automatic size, and as a long page below 600 dpi, a Scan-button hold included (checked 2026-12-13, firmware 0U00: a slip came back 1731 × 1202 of 2608 at 300 dpi; 609 and 642 of 1296 at 150, 843 and 819 of 1728 at 200; a long page and a hold 780 to 980 wide of 2608; three sheets in a job; 2414 and 2410 of 5216 at 600 dpi, one sheet and three; blank-page removal with the block at 300 dpi). **The iX1500 hung on the block at 600 dpi; the iX500 did not.** **A long page at 600 dpi jams the iX500** (2026-12-13, Home's block: the settings were taken, the strip fed, then sense 3/80/01): `WiFiScanner` refuses it, and a hold at 600 dpi scans a long page at 300 dpi. Over USB the iX500 crops too (below). Straight after USB runs one Wi-Fi registration was refused as busy (discovery state `02`); it cleared within a minute, as the USB cable was unplugged (cause not known).
  The image index is one byte counting sides, so start a new job before 128 sheets (`VENS.maximumSheetsPerJob` is 120).
- A feed that reports "feeder empty" (3/80/03) is also how a job ends: check the hopper bit in the hardware
  status before telling the user the feeder is empty.
- End the job (`D6`) on a new connection once the scan connection is closed; it is not answered before.
  It ends the job, not the reservation.
- iX100: speaks the iX500's `VENS` Wi-Fi protocol, with its own scan settings (`VENS.iX100ParameterBlock`:
  80 bytes, or 128 with automatic colour) and sequence (no `E9`; `D6` answered on the scan connection). It
  crops pages, picks resolution and colour on automatic settings, and sends black and white as a G4 TIFF. See
  docs/PROTOCOL-iX100-WiFi.md.
- **iX100 over USB** (checked 2026-11-29): `04C5:13F4`, one vendor-class interface with bulk OUT `0x02` and bulk
  IN `0x81`, no driver attached, so IOUSBHost opens it from a plain process. The 31-byte command block and
  13-byte status work (INQUIRY and hardware status answered), but the Wi-Fi vendor commands are refused
  (`D9`, `E7`: sense 5/20/00), so USB scanning needs Fujitsu's SCSI set. Wi-Fi stays up while USB is plugged
  in. It did not enumerate at all through a Thunderbolt dock: plug it straight into the Mac.
- **iX100 in ScanSnap Cloud mode waits for the cloud** (checked 2026-11-29). Cloud mode is a setting on the
  scanner; while it waits (Scan button purple after power-on, hardware status byte 16 bit 2) every paper command
  answers 3/80/33, even inside a `SETUP NET START` session. ScanSnap Home ends the wait on finding the scanner
  (USB capture on Windows): `END WAITING SCAN`, then four MODE SELECT page `2C` writes, and the `2C` writes alone
  are what end it. It stays ended (blue) until the scanner is turned off, or until page `2C` with `07`, which
  Home sends on quitting, starts it again. `USBScanner` ends it before a scan and restarts it after. `END WAITING
  SCAN` alone looked like a fix and was not. The iX100 sends USB lines top edge first
  (no rotation) with samples inverted.
- **iX100 in Cloud mode: a USB scan just after power-on can fail** (2026-12-12): page `2C` `05` answered 3/80/33, or the
  wait ended and the first image read overran (`0xe00002e8`) and hung the scanner until restarted with its cable
  unplugged. The same sequence worked minutes later, with the sheet loaded first too, so neither the sheet nor the
  order of the writes is the cause (it looked like a library bug; it was not). The fix is to turn Cloud mode off:
  `USBScanner.turnOffCloudMode()` (`scansnip usb cloud-off`) runs ScanSnap Home's `erase_token` (`SETUP NET CMD`
  `0xF001` 1, `0xF003` with that path only, `0xF001` 0); after a power cycle the button stayed blue, byte 16 `80`, and
  hardware status byte 6 went from `20` to `00`. Page `2C` `07` then starts no wait (GOOD, byte 16 stayed `80`); only PFU's apps turn it back on.
- **iX500 over USB** (checked 2026-11-30, firmware 0U00): `04C5:132B`, one vendor-class interface with no driver
  attached, USB 3 on the Mac. INQUIRY, the limits page and hardware status answer as on the iX100. The feeder
  sensor is hardware status byte 3 bit 7 (set while empty, as over Wi-Fi); the iX100's byte 2 "loaded" bit
  stays clear. USB captures of ScanSnap Home for Windows (`docs/CAPTURING-USB.md`) gave its find, scan and
  Wi-Fi setup sequences. Home scans the iX500 in colour JPEG, both sides, even for grey or one side, and so
  does `USBScanner`: two windows, `READ` with the side in byte 5, no feeder select or lamp. Each JPEG's frame
  header gives the window's length; the 16-byte page size read after the sheet gives the real one
  (`FujitsuUSB.settingJPEGHeight`). Over USB pages come upright, not rotated as over Wi-Fi.
- **An iX100 that fails a USB read mid-page can stay stuck** (2026-11-30, cause unknown) until restarted with its cable
  unplugged; closing the feed guide was not enough. Run scans with `--trace`, which prints every USB command.
- **iX500 over Wi-Fi: no blank-page removal at 600 dpi** (2026-12-04): `D4` byte 8 `E0` at 600 dpi made the first
  read come back empty after 45 s and hung the scanner's Wi-Fi (orange light) until it was power-cycled; it looked
  like an iPhone problem until the Mac did the same with only that byte changed. `ScanParameters.invalidReason`
  refuses it.
- **iX500 over Wi-Fi: an empty feeder sensor is not the end** (2026-12-04): the scanner picks the next sheet while
  reading one, so the last sheet can leave the sensor early; the job ended with it half fed. Feed (`E0`) once more:
  3/80/03 means nothing was picked. Test stacks with sheets labelled 1F/1B, 2F/2B, 3F/3B.
- **Renaming changes `[system] ScannerName` only** (Home for Windows over USB, 2026-12-03): `0x1002` (name, and
  `PwdCode` as the file holds it) then `0x100A` (the port, unchanged); the scanner's own access point keeps
  `iX500-<serial>` (`[ap] Essid`), which `scansnip usb rename --factory` renames back to. Checked on the iX500 (2026-12-05: discovery
  showed the new name at once, the password still registered); `--factory` on both, and the iX100 the same (its factory password worked again).
- **A renamed scanner's factory password cannot be guessed** (2026-12-04): the factory name is `iX500-` and ten
  capitals and digits (checked over USB, `[ap] Essid`); `ix500-scansnip` once made the client send `snip`, refused as a
  wrong password. `Announcement.serialNumber` now takes only a factory-shaped name, so a renamed scanner gives
  `ScannerError.passwordRequired`. Over USB the settings file still names the access point `iX500-<serial>`.
- **iX500: never leave a job open with paper in the feeder** (2026-11-30). The scanner starts picking the next
  sheet while it reads one; a scan that stopped without ending the job was followed by a jam on the next scan (Scan
  button flashing orange; open the ADF, remove it, power-cycle). Halt and cancel instead, which ejects the sheet
  unscanned. A slip put back by hand once answered 3/80/03 (no paper): press it in firmly.
- **IOUSBHost is refused in the App Sandbox; IOUSBLib is not** (macOS 27.2, iX1500, 2026-12-12): a process with
  `com.apple.security.app-sandbox` and `com.apple.security.device.usb` gets `kIOReturnNotPermitted` (`0xE00002E2`) from
  `IOServiceOpen` inside `IOUSBHostInterface(__ioService:)`, with no sandbox denial logged and nothing else holding the
  interface, so it looked like a held scanner. The error the init throws carries `kIOReturnInternalError`
  (`0xE00002C9`, `IOUSBHostErrorDomain`, nothing under it), not `0xE00002E2`: a fallback keyed to that code never fired
  until the real error was read. IOUSBLib (`IOCreatePlugInInterfaceForService` with `kIOUSBInterfaceUserClientTypeID`,
  `IOUSBInterfaceInterface300`, `USBInterfaceOpen`, `ReadPipeTO`/`WritePipeTO`) opens it and scans, sandboxed and not
  (iX1500 and iX500: info, page count, MAC and a two-sided scan from a sandboxed `.app`; iX100: info and MAC).
  `USBChannel.open()` picks `IOUSBLibChannel` when sandboxed (or on that refusal) and `IOUSBHostChannel` otherwise;
  keep both. A bare CLI signed with app-sandbox dies with SIGTRAP at launch: test sandboxed code from an `.app`, and
  have that app delete its own output (its container is closed to other processes).
- **A Wi-Fi holder blocks USB feeds with 3/80/33** (iX500, 2026-12-12): while ChockaDocs's agent held it with a mobile
  registration (discovery state `03`, holder this Mac), every USB feed answered 3/80/33, which reads like an iX100's
  cloud wait. Check discovery's holder before blaming USB. The iX100's own 3/80/33 that day was its cloud wait just
  after power-on (next bullet), the same over both transports.
- **ScanSnap Home's helper `SshResident` holds the USB interface** from login; quit ScanSnap Home rather than
  killing it (killing it while it held the scanner left the iX100 answering nothing until power-cycled, as
  did a run aborted mid-command). An iX100 asleep drops off USB entirely; the first command after waking can
  fail once.
- **iPadOS USB goes through our driver extension** (checked 2026-11-29 on the iX100 and 2026-11-30 on the iX500, iPad
  Pro M1, iPadOS 27.2.1; one personality per model in the driver's `Info.plist`; 0.4.9 through a USB hub with two scanners
  on it, 2026-12-13: `DriverKitChannel.open()` takes the first the driver lists, so plug in only the one to use): the
  `ScanSnipDemoUSB` app embeds `Drivers/ScanSnipUSBDriver`, the user turns it on in Settings > General > Drivers,
  and `DriverKitChannel` frames commands exactly as on the Mac. Only M-series iPads; never iPhone. Read
  `Drivers/ScanSnipUSBDriver/README.md` before changing the driver (buffers mapped read-only that crash it,
  signing). The driver's process exists only while a scanner is attached: "not connected" is first a cable, power or
  sleep problem. Raise `SCANSNIP_DRIVER_VERSION` to replace a running driver (above whatever another project last
  installed under the same IDs). On the iPad the iX100 sometimes drops off USB by itself and returns seconds later
  (`0xE00002ED`, `0xE00002D8`, `0x10000003`; a new driver registry entry ID): not a protocol bug, retry. An app
  killed mid-read leaves the rest of the page queued: the next first read overruns and writes time out until it is
  read. `DriverKitChannel` drains it before its first command (checked: 260 KB dropped after a kill 3 s into a
  600 dpi page, then info and a scan worked). The maintainer's local build reuses
  the bundle IDs of another project's DriverKit harness, whose profiles exist; new IDs need one build in Xcode's GUI.
- **The iX500's Wi-Fi setup reads over USB with no preamble, secrets included** (checked 2026-11-30):
  `SETUP NET START` right after TEST UNIT READY. The settings file's `SecKey`s, `SecKeyHex`s and `PwdCode` decode
  with the iX500 key (each `SecKeyHex` is the PBKDF2 pre-shared key of its `SecKey`), so the result is secret:
  print shapes, never values (`scansnip usb wifi` does; only `--reveal` prints passwords, for the user to run).
  `PwdCode` is the password Wi-Fi registration takes (checked on the iX500, 2026-11-30).
- **Resetting the iX500's Wi-Fi** (Home's Wi-Fi tool, Maintenance > Initialize, USB only; captured 2026-11-30):
  `SETUP NET CMD` `0x1008`, after `0xF003` runs `erase_token` on the scanner (never send `0xF003` another path).
  Name and password go back to `iX500-<serial>` and the serial's last four, the network and host table are
  emptied, but `WifiMode` stays 0, so the scanner shows an orange light and starts no network of its own. Its own
  access point's passphrase (`[ap] SecKey`) is the whole serial.
- **iX100 Direct Connect needs only the serial** (2026-11-30): hold Scan and open the feed guide (Wi-Fi switch
  on) and the scanner runs its own network `iX100-<serial>` until turned off; its passphrase is the whole serial
  (`[ap] SecKey`, the same on the iX500), and `scansnip discover` and `info` worked there with the factory
  password. Home's Direct Connect choice over USB (`SETUP NET CMD` `0x1013`) left it on the home network. No
  such mode is documented for the iX500.
- **The iX100 hands out the same setup over Wi-Fi** (checked 2026-11-30, firmware 0V00): control command `0x40`
  carries the `SETUP NET CMD` reads (`VENS.WiFiTool`, `WiFiScanner.readNetworkSetup`, `scansnip wifi-setup`), with no
  START or END, to any client registered with the scanner's password (the factory one by default). The settings
  file holds the home network's key: anyone who can read the serial's last four can learn it.
- **Capturing the iOS app:** with the iPhone on USB, `rvictl -s <UDID>` (UDID from `xcrun devicectl list
  devices`) adds interface `rvi0`; the user runs `sudo tcpdump -i rvi0 -s 0 -w captures/<name>.pcap` (BPF
  needs root, and commands typed into a new Terminal-panel tab can be lost while fish starts). Scan a sheet
  with a pen mark (not a document; blank ones are removed), then `rvictl -x <UDID>`. Captures hold the serial
  and password: keep them in `captures/`.

- **iX1500 next to the other two** (firmware AB00, 2026-12-06): it answers only the `ssNR` discovery probe, so every
  discovery round sends both (`VENS.discoveryProbes`); its 144-byte reply has the iX500's fields at the same offsets
  (`Announcement.wiFiProtocol` is `.ssnr`). INQUIRY, `C2` and `D9` (the page count three times) answer on the scan
  channel with no registration; the iX500's `E6` power-off read made it close the connection. `WiFiScanner` and
  `locate`'s default (`wiFiProtocols: [.vens]`) leave it out, so no model gets another's Wi-Fi sequence.
- **iX1500 over USB** (`04C5:159F`, firmware AB00, 2026-12-06): one vendor-class interface, no driver, USB 3, as the
  iX500. INQUIRY, limits, hardware status (feeder bit at byte 3, as the iX500), the `SETUP NET CMD` reads (version
  `03.03`, more `[system]` keys), the host table, the MAC and `GET POWOFF TIME ` all answer as on the iX500, and the
  iX500's scan sequence works unchanged (both sides, in order, cut to the sheet), so `USBScanner` gives it that. Its
  Scan button does not: polling saw no press, because the panel offers Scan only to a host holding a panel user (it
  showed Home's user, Scan greyed, "The device is not responding"). The setup writes and `setPowerOff` refuse it.
  `standby()` needs `Configuration.panelUser` on it and then drives the panel as below: checked from a Mac
  (2026-12-08): taps and a hold on its tile scanned, and `addPanelUser` added a user, `updatePanelUser` renamed it and
  `removePanelUser` removed it (no pairing step). 600 dpi, grey and black and white also work, without Home's extra pages
  `3A 2F 2B` (2026-12-08); `scan()` cuts a sheet over 376 mm (no jam), and a hold on the tile scans it whole. Another user
  chosen and back during `standby()` gets our tiles written again (3 s) and Scan works; after we let go our user shows
  greyed, "The device is not responding", as Home's does.
- **The iX500 crops over USB with page `3C` `80 80 80 80`** (firmware 0U00, 2026-12-13): the iX1500's pages, overscan off
  (never automatic width with it on). 150, 300 and 600 dpi, a three-sheet stack and a Scan-button hold (a long page) came
  back cropped: 1206 × 1728 of 2608 at 300 dpi, **2434 of 5224 at 600 dpi** (the iX1500 crops only the length there). On by
  default (`cropsToPaperOverUSB`); the tool's `usb scan --no-crop` turns it off. **It lost a sheet:** with the crop page,
  the third of three sheets was fed and pushed out unscanned, twice. The status read `00 00 80 80` (byte 2 bit 7 a picked
  sheet, byte 3 bit 7 the feeder sensor empty) and `USBScanner` took it as the end. `waitForSheet` now takes byte 2 bit 7 as
  paper on every duplex JPEG model; test stacks of three each time. docs/PROTOCOL-iX500-WiFi.md.
- **iX1500 over USB: Home drives the panel with the Wi-Fi JSON calls** (USB captures of Home for Windows,
  2026-12-07): each `0x41` sub (`0x0210` take the panel, `0x0100` read, `0x0110` write, `0x0200` which tile,
  `0x0410` let go) goes through `SETUP PROF INFO ` in five SEND/RECEIVE DIAGNOSTIC steps; the write needed no
  pairing step. A tile's tap or hold shows only in `C2` byte 4 (no notice), and MODE SELECT page `2C` brackets each
  step (`04` before a scan, `05` after the job, `16`/`17` around a write). `CONF DATA` was never sent. Layouts in
  docs/PROTOCOL-iX1500-WiFi.md, "Over USB". The sub code is big-endian there (`02 10`), the `SETUP NET CMD` opcode
  little-endian: reading one as the other gave wrong names once. Our own calls (2026-12-08): `0x0100` answers with
  nothing before it; the announce does not choose our user (choose it on the panel); byte 4 can hold `20` from an
  old hold, so take only a change to `01` or `21`, and it reads `00` again after each scan. A host cannot choose the
  panel's user: a `0x0110` with `conn_user.select` changed was refused (0.2 s), so only the panel chooses.
- **iX1500 over USB: it picks the next sheet while reading one** (iPad, 2026-12-06): after the second of three sheets
  the feeder bit read empty with byte 2 bit 7 set (`00 00 80 80`, a sheet already picked), and the feed that ends the
  job pushed the third out unscanned; the panel then stayed on its scanning screen until a later scan ended cleanly
  (page `2C` `05` clears it, below).
  `USBScanner` takes byte 2 bit 7 as paper on the iX1500 and feeds once more before ending (3/80/03 means none). On a
  Mac the same stack had come through, by timing: test stacks of three or more on each host.
  **Stopping early drags in the next sheet** (Mac, 2026-12-09): halt and cancel eject the picked sheet, as on the
  iX500, but drag the next part-way in (a jam on the panel, byte 2 bit 7 still set). Discharge (`31 00`) alone moved
  nothing; load (`31 01`) then discharge ejects it and drags in the next. `USBScanner` repeats that until byte 2
  clears, so a stop empties the feeder unscanned. It looked like a jam until the sheets were labelled: label them.
  Such an end left the panel on its scanning screen; MODE SELECT page `2C` `05` (Home's "job over") clears it (2026-12-10).
- **iX1500: the scanner keeps only the chosen panel user's profiles** (2026-12-06). Choosing another user on the
  panel empties the list until that user's host writes its profiles, which needs the pairing registration (`0x11`
  flag 5, `0x0110`, flag 0; a plain write is refused). A tile written once is gone after the next switch; it looked
  like our `0x0410` had wiped it. `IX1500Scanner` rewrites its tiles whenever its user is chosen.
  The same paired write renames or removes a user or tile (2026-12-06): a user left out of `conn_user.users` is
  deleted, though Home's writes never dropped one (it writes back every user it read). Remove a user only while
  another is chosen (`removeUser()` refuses otherwise).

- **iX1500: one Scan button needs no panel user** (2026-12-06): the ScanSnap iOS app registers in mode 1 (`0x11` body
  offset 4 = 1, no host ID, its name at 96), sends no JSON call, and the panel shows "Scan to the mobile device" and one
  Scan button whichever user is chosen, even with ScanSnap Home connected; `0x12` gives the panel back. `C2` byte 16 is
  `c0` meanwhile. Same from a Mac (`IX1500Scanner` `.scanButton`); it scanned with our usual sequence. The tiles and
  pairing are only for a computer that wants several destinations.
- **iX1500: start each job with `SSNR.startJob`** (`D5` byte 3 = 1, as the iOS app; 2026-12-06): with the iX500's `D5` the
  panel's sheet count runs on from scan to scan (since power-on), which looked like a bug in our sheet handling.
- **iX1500: settings changed on the panel come with the tile** (2026-12-13): a tile changed there to simplex and
  black and white gave `paper_handling` `single`, `color_mode` `monochrome` in the `0x0200` reply after Scan; the
  scanner still scans what the host asks. Tile scans follow them (`SSNR.ScanSettings`, `followsPanelSettings`;
  checked over Wi-Fi and USB the same day: front only, black and white). Written by us (`PanelProfile.scanSettings`)
  the panel shows them: `normal`/`fine`/`superfine`/`excellent` are Normal/Better/Best/Excellent; a change made on the
  panel lasts one scan, then the tile shows what we wrote.
- **iX1500: a hold shows only from a tile** (2026-12-06): holding a tile's Scan 3 s (button turns yellow) gives `C2`
  byte 4 `21` then `20` after the notice, as on the iX500; a press `01`. The `20` stays until the next press (the
  light goes back to blue after the scan), so only the first read after the notice counts. In one-button mode a hold
  (twice, up to 5 s) read `01` or `00` and never turned the button yellow: that screen has no long-page hold. The tile reply (`0x0200`) is the same for both.
- **iX1500: the panel's counters and settings over USB** (2026-12-07): `READ COUNT` (total, then the roller set twice)
  and `DEBUG,E2T,RED  W` (a 512-byte table; power-off at `0x0E6`); "save to a cloud service" is `cldSvChk` in the
  settings file's `GuiInformation` JSON. The panel's only counter reset is the roller set's, and nothing writes it
  back: never ask for a reset to map a counter. While a panel settings screen is open (`C2` byte 16 `d0`),
  `SETUP NET START` answers `80`.
- **iX1500: it crops to the paper itself** (2026-12-09): over Wi-Fi with the iOS app's `D4` block
  (`SSNR.croppingParameterBlock`), over USB with MODE SELECT page `3C` `80 80 80 80` (automatic width and length,
  deskew, overscan off; `croppingModePages`); Home's blocks bring the whole width and Home crops on the computer.
  `cropsToPaper` (on by default) on both paths. Automatic width with Home's overscan on (`80 80 00 C0`) hung the scanner
  until power-cycled. Not checked on the iX500. Over USB at 600 dpi only the length is cut (the page size read gave the
  window's width, 5224 pixels, twice; 300 dpi on the same sheet cropped; 2026-12-12).
- **iX1500 over Wi-Fi at 600 dpi: no long page, no cropping** (2026-12-11): `D4` with the long page was refused
  (05/26/00) with cropping on and off; the cropping block at the automatic size was taken, then the first read never
  came and the scanner answered nothing until power-cycled. Home's block at the automatic size worked. The library
  sends 600 dpi through `SSNR.wiFiParameters` (automatic size, uncropped) and holds a long page at 300 dpi. The first
  refusal looked like the long window alone; only a run with each setting told them apart.
  Byte 13 `00` and leaving out `E9` (as the iOS app) hung it the same way (2026-12-12): the iX1500 does not crop colour at
  600 dpi; the app offers colour only up to 300.
- **iX1500 black and white over Wi-Fi doubles the window's resolution** (2026-12-12): the iOS app's "B&W 600 dpi" sends a
  300 dpi black-and-white window and gets a clean, cropped G4 TIFF at 600 dpi. A 600 dpi window gave a full-width TIFF
  marked 1200 dpi with broken G4 data. The limits page (Wi-Fi and USB) says 600 dpi at most; ScanSnap's 1200 dpi
  black and white is made in software. `ScanParameters.colorMode` `.blackAndWhite` takes the pages' resolution (300, 400,
  600) and sends half (`SSNR.blackAndWhiteParameterBlock`, no `E9`); with byte 1 = 3 both sides came back cropped and at
  the sheet's length at all three, long page too (2026-12-12).
- **iX1500: a plugged-in USB cable hides the one-button screen** (2026-12-09): the Wi-Fi registration is accepted but
  the panel stays on "The device is not responding" (`C2` byte 16 `80`) and Scan never arrives; unplug the cable.
- **iX1500: long pages jam at the automatic size** (2026-12-06): a receipt over 373 mm stopped with sense 3/80/01, not
  cut as on the iX500, so `IX1500Scanner` always asks for `.longPage`. Its JPEGs then have the whole window's height
  (grey below) only for a long sheet; the image information after each sheet (the iX500's USB page size layout) gives
  the real lines, and each side is cut to them.

## Conventions

- Swift 6 language mode, strict concurrency, no warnings. No third-party dependencies.
- Keep the README short and in Simple Technical English (short sentences, active voice, one idea each). API detail,
  per-model behaviour and settings go in docs/DEVELOPER-GUIDE.md.
- Tests use Swift Testing. Add a check for any new parser, constant or byte layout, and break the code once
  to see the test fail. Work out expected bytes by hand or from the protocol notes, not by running the code.
- Keep the protocol layer pure (no sockets, no Foundation networking); transports and sessions go in a
  separate target.
