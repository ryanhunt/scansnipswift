# Developer guide

To check your connection first, [set up the scanner and make a test scan](SETUP.md).

For developers and AI coding agents who integrate scansnipswift into an app. It holds the full API, what each path
does on each model, the client settings, the scanner's stored settings, and how to test. The
[README](../README.md) gives the overview; [ROADMAP.md](ROADMAP.md) gives what was checked on hardware, and when; the
protocol notes ([iX500](PROTOCOL-iX500-WiFi.md), [iX100](PROTOCOL-iX100-WiFi.md),
[iX1500](PROTOCOL-iX1500-WiFi.md), [iX2500](PROTOCOL-iX2500-WiFi.md)) give the wire formats this code rests on.

Rules that save time:

- Only the **iX500**, **iX100** and **iX1500** are checked on hardware. Other models carry
  a warning (`ScanSnapModel.untestedWarning`).
- Use `WiFiScanner` for the iX500, iX100 and experimental iX110 on VENS, `IX1500Scanner` for the
  iX1500 and experimental iX1600, and `IX2500Scanner` for the experimental iX2500 HTTPS client. Check `DiscoveredScanner.wiFiProtocol`.
  Use `USBScanner` for every model over USB.
- Quit ScanSnap Home before you use USB: its helper holds the USB interface.
- Always let a scan end its job (`waitUntilIdle()`); a scanner left mid-job can stay busy until it is turned off.
- On iOS, stop with `stopAfterCurrentSheet()` before the app is suspended.

## Supported models

| Model | USB | Wi-Fi | Notes |
|---|---|---|---|
| iX500 | scans both sides with `USBScanner` (macOS; iPadOS through `Drivers/ScanSnipUSBDriver`, checked at 150 and 300 dpi; colour pages are the scanner's JPEGs) | scans both sides with `WiFiScanner.scan(_:includeBacks:)` (checked at 150, 300 and 600 dpi from a Mac and an iPhone; 200 not yet; no blank-page removal at 600) | Duplex sheet feeder. The mobile client uses the scanner password on all platforms. A paired host needs USB pairing first. |
| iX1500 | scans both sides with `USBScanner` on a Mac, with the iX500's sequence (checked at 150 and 300 dpi, three sheets in order, 2026-12-06), and reads its setup (Wi-Fi settings, host table, MAC, power-off). On an iPad Pro (M1) through the driver: info, and three sheets at 300 dpi in order (2026-12-06). For a single short tap on an existing computer tile, use [`standbyOnExistingTile(_:)`](BUTTONS.md#one-existing-computer-tile-over-ix1500-usb). For saved-user standby, `standby()` with `Configuration.panelUser` takes the panel, writes that user's tile and scans when it is tapped (a hold scans a long page), and `readPanel()`, `addPanelUser()`, `updatePanelUser()` and `removePanelUser()` read and manage the user, built from captures of ScanSnap Home for Windows and all checked from a Mac and, through the driver, an iPad Pro (M1) (2026-12-08). Also checked on a Mac (2026-12-08): 600 dpi, grey and black and white (made on the device), a stop after the first sheet, and a long page from a hold on the tile (a 752 mm receipt whole); `scan()` cuts a sheet longer than 376 mm without a jam. The setup writes and `setPowerOff` are refused, none tried on it | `IX1500Scanner` can [scan directly over Wi-Fi](#foreground-scan-action-over-wi-fi) without a profile. For panel scanning it adds its own user to the touch panel (`addUser()`), writes its tiles whenever that user is chosen, and scans both sides when Scan is pressed on one (`standby()`; checked at 300 dpi from a Mac, 2026-12-06); or, as the ScanSnap iOS app, holds the panel with one Scan button and no user or tiles (`Configuration.Mode.scanButton`, checked from a Mac, 2026-12-06). Discovery, `readInfo()` (firmware, page counts) and `readStatus()` (who is chosen on the panel) need no registration (checked 2026-12-06). | Duplex sheet feeder with a touch panel. No setup writes or power-off setting on either path; the setup reads only over USB. From an iPhone (the demo app, one-button mode, 2026-12-06): stacks of up to twenty sheets in order, a 752 mm receipt whole, and a scan sent to the background that stopped cleanly after the current sheet; the panel-user mode from an iPhone, and the iPad (the same code), not yet run. [Notes](PROTOCOL-iX1500-WiFi.md). |
| iX100 | scans with `USBScanner` (macOS; iPadOS on M-series iPads through `Drivers/ScanSnipUSBDriver`; ends ScanSnap Cloud's wait first) | scans with `WiFiScanner` (checked from a Mac, an iPhone and an iPad) | One sheet at a time, single-sided, battery. [Notes](PROTOCOL-iX100-WiFi.md). |

### Models not yet checked on hardware

These models are in `ScanSnapModel` with `hardwareCheck` `.untested(basis:)`: nobody has run them with this package.
The implementation draws on related models, public specifications, ScanSnap Home and bundled
firmware. See [the evidence for each model](ROADMAP.md#scansnap-home-and-firmware-findings).
Scans may fail, jam or misfeed. Try one disposable sheet first.

| Model | USB | Wi-Fi |
|---|---|---|
| iX1600 (`04C5:1632`, `05CA:03CB`) | the iX500's sequence, as the iX1500 | `IX1500Scanner` (`ssNR`), as the iX1500; `standby` also reads its Scan button [from the hardware status](ROADMAP.md#public-wi-fi-notes-for-other-models) |
| iX1400 (`04C5:1630`, `05CA:03CA`) | the iX500's sequence | none (no Wi-Fi) |
| iX1300 (`04C5:162C`, `05CA:03C9`) | the iX500's sequence (feeder only, not the Return slot) | not driven: it speaks `VENS` ([public notes](ROADMAP.md#public-wi-fi-notes-for-other-models)), but this package has no scan settings for it |
| iX500 EE (`04C5:13F3`) | the iX500's sequence | matched as the iX500 if it announces itself so |
| S1500 and S1500M (`04C5:11A2`), S510 (`1155`), S510M (`116F`), S500 (`10FE`), S500M (`1135`) | the S1500's sequence (`USBSequence.s1500`, `FujitsuUSB.S1500`) | none (no Wi-Fi) |
| iX110 / Ricoh iX100 family (`05CA:03C8`, provisional) | iX100 simplex | experimental iX100 jobs and standby on a VENS announcement |
| iX2400 (`05CA:03E3`) | extended duplex JPEG, 300 or 600 dpi | none |
| iX2500 (`05CA:031A`) | extended duplex JPEG, 300 or 600 dpi, no panel users | experimental HTTPS scanning |

The S1500's sequence follows the command transcripts and model profiles of holgerkrupp/Scan's S1500 driver
(commit f3ea75a), which its author ran on an S1500 and an S510M; this package has not. It is Fujitsu's SCSI set as
SANE's `fujitsu` backend sends it: the feeder, four MODE SELECT pages (`3A`, buffering, and `39` may be refused, as by
the S510M), one window per side (`includeBacks` false asks for the front only), a 1024-entry gamma table, the lamp;
then per sheet a feed, TEST UNIT READY until ready, SCAN, each side's pixel size, and reads of the sides in turns, each
side's first after a read-image control (`F1 10`), each up to 32 KiB of whole lines. The pages are raw: `.rgb8` or
`.gray8` (grey from the scanner unless `grayFromScanner` is false), or `.blackAndWhite1` made from grey; `side` and
`sheet` are set. On an S510 colour SET WINDOW tries RGB pixels, BGR pixels, then planes, keeping the first it takes,
as SANE does. The hardware status is 12 bytes (feeder at byte 3 bit 7, as the iX500). Their Scan button (byte 4, as
the iX500) is polled by `standby` as on the iX500. Resolutions: 150 to 600 dpi (the S1500 also 400).

The clients warn when they drive one: `ScanSnapModel.untestedWarning` and `DiscoveredScanner.untestedWarning` give
text to show the user, `USBScanner` reports `Progress.untestedModel` once, and both `USBScanner` and
`ScannerDiscovery.locate` log a warning (subsystem `ScanSnip`). Setup writes over USB (Wi-Fi network, address, name)
are refused on them. USB `standby()` on the iX1500 and iX1600 uses a saved panel user.
Only the iX1500 also supports [one existing tile](BUTTONS.md#one-existing-computer-tile-over-ix1500-usb).
On the iX2500 use
`USBScanner.scan()` directly. Its panel commands are disabled. The iPad driver assumes interface 0 and
configuration 1 for all Ricoh IDs. The driver requires both USB vendor entitlements.

### Experimental iX2500 Wi-Fi

Not yet checked on hardware. The example below finds an iX2500 and reads its firmware, counters and feeder status.

```swift
let found = try await ScannerDiscovery.locate(remembered: nil, wiFiProtocols: [.iX2500])
let client = try IX2500Scanner(scanner: found)
let info = try await client.readInfo()
let loaded = try await client.hopperHasPaper()
```

The reads above do not create a session. Scanning opens its own session. Persist a random connector
UUID once per installation. Show `found.untestedWarning` before feeding. With an existing output
directory and a scanner that needs no device code, an app can save both sides like this.

```swift
let count = try await client.scan(connector: savedConnector) { page in
    let url = outputDirectory.appendingPathComponent("page-\(page.index).jpg")
    try page.data.write(to: url, options: .withoutOverwriting)
}
```

The client requests 300 dpi colour duplex JPEG. Each callback must finish saving its page before
returning. Throw on a failed save. Cancellation and errors attempt to end the job and release the
scanner. If `found.announcement.ix2500Status?.requiresDeviceCode == true`, pass the owner's
provisioned code as `deviceCode:`. On a real iX2500 this is a key approved on the panel, which this package
cannot request ([details](PROTOCOL-iX2500-WiFi.md#findings-from-a-real-scanner)). An existing profile UUID can be supplied as `profile:`.

```sh
scansnip discover 192.0.2.20
scansnip info 192.0.2.20 --feeder
scansnip ix2500 scan 192.0.2.20 --out scans/
```

The CLI prompts privately when a code is required. It saves only the random connector ID in
preferences. Use `--profile <uuid>` to specify a profile. Both `info` and `ix2500 scan` use system
TLS trust by default. To trust an independently verified scanner leaf certificate explicitly,
use `--certificate <scanner.der>` or pass its DER data as `trustedCertificate:` at initialisation.
Keep raw responses private. See [protocol details and limits](PROTOCOL-iX2500-WiFi.md).

## Packages

| Product | What it does |
|---|---|
| `ScanSnipProtocol` | Wire formats only, no I/O: the Wi-Fi protocol of the iX500 and iX100 (`VENS`: discovery, notices, registration, the SCSI tunnel, scan parameters for each model), the iX1500's `ssNR` dialect (`SSNR`: framing, registration and pairing, the touch panel's users and profiles as JSON), SCSI sense data, and the model table (`ScanSnapModel`). |
| `ScanSnipScanner` | Talks to a scanner over Wi-Fi: `BroadcastBrowser` lists the scanners on the network, `ScannerDiscovery.locateSelected` finds the one the user chose (saved address, then a broadcast search), `WiFiScanner` scans pages from the iX100 and the iX500, stands by for the Scan button, says who holds the scanner, and reads or sets the iX500's automatic power-off. `IX1500Scanner` is the iX1500's client: its own panel user and tiles, Scan from those tiles or from one Scan button as the iOS app does, firmware and page counts, and who is chosen on the panel. `IX2500Scanner` implements experimental HTTPS scanning. Discovery finds these models and their variants, and `DiscoveredScanner.wiFiProtocol` says which client to use. |
| `ScanSnipUSB` | Talks to a scanner over USB: on macOS `USBChannel.open()` opens it with Apple's IOUSBHost (`IOUSBHostChannel`) or, in the App Sandbox, IOKit's IOUSBLib (`IOUSBLibChannel`), no driver, no libusb; `DriverKitChannel` through the ScanSnip driver extension (iPadOS, M-series iPads), `USBScanner` scans pages in colour, grey (the scanner's own) or black and white (made from grey on the device), and reads the scanner's limits (`readInfo().limits`: resolutions, largest page, colour modes) and, on the iX500 and iX1500, its page counters (`readInfo().pageCount`: total sheets and the roller set, from `READ COUNT` as ScanSnap Home reads them; the iX100 is not asked). On the iX500 it scans both sides of each sheet as ScanSnap Home does, colour pages as the scanner's own JPEGs. It stands by for the Scan button (`standby(scanOnButton:)`, reading the hardware status as ScanSnap Home does; a 3 s hold scans an iX500 as a long page). On the iX1500 it drives the touch panel as ScanSnap Home does over USB: its panel user, that user's tiles, and Scan from them (`Configuration.panelUser`). It also does the scanner's setup over USB: reading the Wi-Fi settings, joining a network, DHCP or a fixed address, pairing, automatic power-off. |
| `ScanSnipMetadata` | Optional: `ScanProvenance` writes where and how a page was scanned (scanner, firmware, date and time, resolution, size, colour, side) into JPEG, PNG and TIFF pages without re-encoding them, and into a `PDFDocument` the app made. |
| `ScanSnipTesting` | For an app's test target, not the app: in-memory scanners that speak the Wi-Fi protocols. `SimulatedScanner` is an iX100, or an iX500 after `setModel("ScanSnap iX500")`: find it with `ScannerDiscovery.find(using: scanner.transport, ...)`, give `WiFiScanner` that transport, load sheets (`loadSheet`, `setDuplexSheets`), stand by and call `pressScanButton(held:)`; `events`, `heartbeats` and `registeredMAC` say what the client did. `FakeIX1500` is a transport for `IX1500Scanner`: in `.scanButton` mode a Scan notice (`FakeIX1500.scanNotice`), sheets and the hardware status; for a panel user the profile list, a user chosen on the panel later (`choose(_:profileList:)`) and the lists written (`profileWrites`); and what the client sent (`sheetsFed`, `dataOut`). Both follow the protocol notes and the hardware runs, not every firmware; there is no USB fake. |
| `ScanSnipHomeImages` | Optional, macOS only: pictures of each model from the user's installed ScanSnap Home (`ScanSnapHomeImages`): the list icon and the larger picture as `NSImage`s, and the picture's PNG file path. They are PFU's artwork, so this package ships none; with Home not installed every lookup gives nil, and apps should keep their own picture for that. |
| `ScanSnipCapture` | Tooling, not needed by apps: reads USB captures (pcap/pcapng from USBPcap or Linux usbmon) and rebuilds the scanner commands in them (`scansnip decode-usb`; see [docs/CAPTURING-USB.md](CAPTURING-USB.md)). |

Requires iOS 16 / macOS 13 or later and Swift 6.

## Usage

This example uses an iX100 over Wi-Fi. For an iX500, use the
[duplex scan example](../README.md#scan-over-wi-fi-with-an-ix100-or-ix500).
For other models, see [the iX1500](#the-ix1500) or [experimental iX2500 Wi-Fi](#experimental-ix2500-wi-fi).

```swift
import ScanSnipProtocol
import ScanSnipScanner

// Once, and whenever the user wants another scanner: list those this client can drive, and save the one chosen.
let found = try await BroadcastBrowser().browse()
let chosen = askTheUser(toChooseFrom: found.filter { $0.isUsable(with: [.vens]) })
savedScanner = chosen.remembered                                 // address, name and identity; keep it on the device

// Before each scan: that scanner, and no other.
let scanner = try await ScannerDiscovery.locateSelected(savedScanner)
savedScanner = scanner.remembered                                // its address can change
let transport = NetworkTransport(host: scanner.host)
let client = WiFiScanner(transport: transport, scanner: scanner,
                         configuration: .init(clientMAC: savedClientMAC))  // randomClientMAC() once, then keep it
// `folder`: a new one for each scan. Page numbers start at 0 again, so a second scan would replace the first one's files.
for try await page in await client.scan(.init(colorMode: .automatic)) {
    try page.data.write(to: folder.appendingPathComponent("page-\(page.index).\(page.format == .tiff ? "tif" : "jpg")"),
                        options: .withoutOverwriting)
}
print("blank sheets skipped:", await client.blankPagesSkipped)

// Battery, firmware and page count (not while a scan runs).
let info = try await client.readInfo()
print(info.status?.batteryPercent ?? -1, info.inquiry?.revision ?? "", info.counters?.pages ?? 0)
```

`Configuration.onProgress` reports where a scan is (waiting for a sheet, sheet loaded, reading page *n*, the
battery level read on registering), for status in the UI. On iOS a scan keeps going for the background time
the app asks for with `beginBackgroundTask` (about 30 s on iOS 27); call `stopAfterCurrentSheet()` when it
runs low, so the page in hand is kept and the scanner is released before the app is suspended (a suspended
app cannot end a job, and an iX100 left mid-job stays busy until it is turned off and on). The demo app does
this.

`locateSelected` finds the scanner the user chose, and no other. It compares the model and Wi-Fi MAC address saved in
`RememberedScanner.identity`, so a new address or a new name does not matter. It tries the saved address first, then
searches the local network with `BroadcastBrowser` and stops as soon as that scanner answers. Use it before every scan,
standby and settings change:

- `ScannerError.selectedScannerNotFound`: that scanner did not answer. Others may have, and none was used. Ask the user
  to turn it on, or to choose another scanner.
- `ScannerError.selectionUnverified`: the record has no identity, because version 0.5.13 or earlier saved it. Nothing was
  contacted. Ask the user to choose the scanner again; do not take the first one a search finds, which may be another.
- `ScannerError.unsupportedModel`: the saved model is driven in none of the `wiFiProtocols` given. Nothing was contacted.
  Pass `[.vens, .ssnr]` if the app also drives the iX1500 (`IX1500Scanner`).
- `ScannerError.network`: there is no network to search. A refused local-network permission shows up here or as
  `selectedScannerNotFound`.

A new record has no identity (`remembered.identity` is nil) only when the scanner's reply gave no MAC address. Every
checked model gives one. For a scanner that does not, `locateSelected` cannot work: have the user type its address, and
use `ScannerDiscovery.find(using:)` with that.

The MAC address picks a scanner out and does not authenticate it: another device can claim any address. Keep the
record on the device and out of logs.

`locate(remembered:)` treats the remembered scanner as a preference. It looks for the remembered name, and when that
scanner is not there **it returns another one**. Use it only where any scanner will do. To list every scanner, call
`BroadcastBrowser().browse()`, and pick from those where `isUsable(with:)` is true; for an address the user typed,
`ScannerDiscovery.find(using:)`. Searching
broadcasts the discovery probe with BSD sockets; where a broadcast is refused, or no scanner at all answers two rounds
of it, it probes each address on the subnet instead. An iPhone on iOS 27.2.1 broadcast without the multicast entitlement (development build).

To see why a search found nothing, pass a browser with `onReport`, for example `locate(remembered:browser:
BroadcastBrowser(onReport: { log.info("\($0, privacy: .public)") }))`. Each browse then reports a `BrowseReport`
per interface: broadcasts sent and failed, with the errno (`broadcastErrno`); whether the subnet was probed one
address at a time, why (`probeReason`) and how many addresses; probe failures; and whether each scanner answered a
broadcast or a probe. Its `description` holds no addresses unless `reportIncludesAddresses` is set. Sends that fail
at once (`everySendFailed`, errnos such as `EHOSTUNREACH`) mean nothing left the host, often a network policy
such as macOS's Local Network privilege not yet granted; sends that succeed with no reply mean no scanner answered.
Apple's TN3179 names no errno for a blocked send, and a denied send that reported success would look like silence;
neither case has been checked on a Mac with the privilege denied. On macOS, launchd agents and login items need the
privilege (only daemons, root and tools run from Terminal get it automatically), and TN3179 says the alert is not
shown to a process that exits right after the operation fails.

`scan` waits for a sheet, scans each one put in until none comes within `nextSheetTimeout`, and always ends
the job and releases the scanner, even after an error or when you stop iterating. That clean-up finishes in
the background: `await client.waitUntilIdle()` before scanning again or letting the app suspend. If a job
cannot be ended, the scanner is left to drop the session by itself rather than released mid-job, which
would leave an iX100 busy until it is turned off and on. On iOS, add
`NSLocalNetworkUsageDescription` to your Info.plist; a refused local-network permission shows up as
`ScannerError.network`.

Over USB on a Mac:

```swift
import ScanSnipUSB

let channel = try USBChannel.open()                                // the first ScanSnap on USB, sandboxed or not
let scanner = USBScanner(channel: channel, configuration: .init(resolution: 300, colorMode: .gray))
for try await page in await scanner.scan() {
    save(page.data, format: page.format, width: page.width, height: page.height)   // lines top edge first
}
await channel.close()
```

With more than one ScanSnap plugged in, pick one: `USBChannel.connected()` lists them without opening any
(vendor and product IDs, model, and `locationID`, the port). Use `open(productIDs: ScanSnapModel.iX1600.usbIDs.map(\.productID))` or
`open(locationID:)` to open one. The scanners give no USB serial number, so two of the same model are told apart
by port. The tool takes `scansnip usb --model ix100|ix500` or `--location <location>`, and refuses to guess when
more than one could match.

**Sandboxed apps: which transport.** macOS has two ways to a USB device, and `ScanSnipUSB` offers both.
`USBScanner` works the same on either: they differ only in how the bytes reach the scanner (each frames commands
with the same `BulkCommand`).

| Transport | Channel | Works in |
|---|---|---|
| IOUSBHost (`USBTransport.ioUSBHost`) | `IOUSBHostChannel` | Unsandboxed processes only |
| IOUSBLib (`USBTransport.ioUSBLib`) | `IOUSBLibChannel` | The App Sandbox, and unsandboxed processes |

IOUSBHost is refused the scanner's interface in the App Sandbox, even with the USB entitlement:
`IOUSBHostInterface` gets `kIOReturnNotPermitted` (`0xE00002E2`) from `IOServiceOpen` and throws an error with
`kIOReturnInternalError` (`0xE00002C9`). The sandbox logs no denial, so it looks like another app holds the scanner.
IOKit's older IOUSBLib plug-in (`IOUSBInterfaceInterface300`) opens the same interface sandboxed. Checked from a
sandboxed app over IOUSBLib (macOS 27.2, 2026-12-12): the iX1500 (firmware AB00) and the iX500 (0U00) read info, the
page count and the Wi-Fi MAC and scanned a sheet, both sides at 150 dpi; the iX100 (0V00) read info and the MAC.
Unsandboxed, the same reads worked over both transports on all three. The iX100's scan is not yet checked over IOUSBLib:
it refused to end its ScanSnap Cloud wait (`3/80/33` to the first page `2C` write) over IOUSBHost as well, which turning
Cloud mode off (`turnOffCloudMode()`) avoids.

A Wi-Fi client holding the scanner blocks USB scans: an iX500 held by a mobile registration (another app on the Mac
standing by over Wi-Fi) answered every feed over USB with `3/80/33`, the same refusal as an iX100 waiting for the cloud.
`WiFiScanner.owner()` or discovery (`VENS.Announcement.holder`) names the holder.

`USBChannel.open()` (`transport: .automatic`, the default) picks for you: IOUSBLib when the process is sandboxed
(`USBChannel.isSandboxed`), otherwise IOUSBHost, and IOUSBLib if IOUSBHost is still refused as the sandbox refuses it
(`kIOReturnNotPermitted` or `kIOReturnInternalError`). Unsandboxed apps get IOUSBHost, as before. Name one to force
it:

```swift
let channel = try USBChannel.open(transport: .ioUSBLib)   // or IOUSBLibChannel.open(), IOUSBHostChannel.open()
```

A sandboxed app needs two entitlements, and nothing else for USB:

```xml
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.device.usb</key><true/>
```

This applies to a sandboxed login item or helper too. Run a sandboxed build from an `.app` bundle: a bare
command-line executable signed with `com.apple.security.app-sandbox` is killed at launch (SIGTRAP). The tool takes
`scansnip usb ... --transport auto|iousbhost|iousblib`; it runs unsandboxed, so `auto` gives IOUSBHost there.

Neither transport needs Apple's approval: `com.apple.security.device.usb` is an ordinary sandbox entitlement. What
App Review is likely to accept, and why a temporary-exception entitlement for IOUSBHost is the risky route, is in
[docs/research/mac-app-sandbox-usb-and-app-review.md](research/mac-app-sandbox-usb-and-app-review.md). Apple staff
prefer IOUSBHost and called the IOUSBLib workaround "less than ideal", so IOUSBLib could be restricted one day. The
fallback then is the iPad's DriverKit driver as a macOS system extension:
[docs/plans/macos-driver-extension.md](plans/macos-driver-extension.md) (a plan, reviewed, not built; such a driver
would hold the scanner from ScanSnap Home and other apps while it is matched).

On the iX500 each sheet gives two pages, front then back (`page.side`, `page.sheet`; `includeBacks = false` drops
the backs). Colour pages are JPEG files (`page.format == .jpeg`), compressed by the scanner as for ScanSnap Home;
grey and black and white are made on the device from them. Pages come out upright over USB. Stopping before the
feeder is empty (`maximumSheets`, `stopAfterCurrentSheet()`) ejects the next sheet unscanned, since the scanner
has already started to pick it (checked 2026-11-30). On the iX1500 each sheet ejected drags the next part-way in,
so a stop ejects every sheet left in the feeder, unscanned, about a second each (checked 2026-12-09): load only
the sheets to scan.

An iX100 in ScanSnap Cloud mode (its Scan button purple) refuses to feed over USB until a computer ends its wait
for the cloud. `scan` does that first, as ScanSnap Home does (checked on an iX100, 2026-11-29), and puts the
scanner back to waiting when it ends (`Configuration.resumesCloudWaiting`), as Home does when it quits, so the
Scan button sends to the cloud again (both checked on an iX100, 2026-11-29). If the scanner still refuses, `scan` throws `ScannerError.paper`
with `SCSISense.PaperProblem.heldByCloudOrMobile`. Just after the scanner is turned on in Cloud mode a USB scan can
fail that way, or hang the scanner mid-read until it is restarted with its cable unplugged; the same scan works
minutes later (checked on an iX100, 2026-12-12). For USB scanning, turn Cloud mode off: `USBScanner.turnOffCloudMode()`
(`scansnip usb cloud-off`) runs the scanner's own `erase_token`, as ScanSnap Home's Wi-Fi tool does, and from the next
power-on the Scan button stays blue and `scan` has no wait to end (checked on an iX100, 2026-12-12). Only PFU's apps
set ScanSnap Cloud up again. ScanSnap Home's background helper holds the USB connection while it runs, so quit
ScanSnap Home first.

On an iPad, iPadOS gives apps no USB access of their own: the app embeds the driver extension in
[Drivers/ScanSnipUSBDriver](../Drivers/ScanSnipUSBDriver/README.md), the user turns it on in Settings > General >
Drivers, and `DriverKitChannel` talks to it. `USBScanner` is the same:

```swift
let channel = try DriverKitChannel.open()       // the driver embedded as "<app bundle ID>.Driver"
let scanner = USBScanner(channel: channel, configuration: .init(resolution: 300))
```

It needs an iPad with an M-series chip (iPadOS 16+), not an iPhone, and a paid developer team. Checked on an iPad Pro
12.9-inch (5th generation, M1) with iPadOS 27.2.1 on 2026-11-29: the driver loaded for the iX100, and info and a
colour, grey and black-and-white pages at 150 dpi, colour at 300 and 600 dpi (38.7 MB in 7.8 s), and three sheets in
one job came over USB. On the iPad the iX100 sometimes dropped off USB and came back seconds later, mid-session;
the scan then fails with a "dropped off USB" error and the next one works. An app killed mid-scan left the scanner
refusing commands until its leftover data was read, so `DriverKitChannel` now reads and drops that before its first
command; checked on the iPad after kills at the start of a page read and 3 s into a 600 dpi page. The driver matches the
iX500 too: on the same iPad on 2026-11-30 (driver version 31), info answered and a sheet scanned both sides at 150 dpi
(two 1304 × 712 JPEGs in 2.6 s) and at 300 dpi (two 2608 × 1432 JPEGs, 7.4 MB). 200 and 600 dpi, several sheets and drop-offs are not yet checked with the iX500
on the iPad.

0.4.9 on the same iPad, through a USB hub (2026-12-13): the iX500 read its info with the page count and scanned a
sheet at 300 dpi, both sides; the iX1500 read its info with the page count and scanned a sheet cropped to the paper on
the scanner (1211 × 1720 at 300 dpi), both sides. With both scanners on the hub, `DriverKitChannel.open()` opened the
first service the driver listed (the iX500) in that release.

The current `open()` requires exactly one match. For a hub, list the services of your embedded driver
and let the user choose an attachment. Enumeration sends no scanner commands. On an M1 iPad Pro
with iPadOS 27.3 (2026-12-20), the iX100, iX500 and iX1500 on one hub each matched their USB
inquiry and returned distinct Wi-Fi MAC addresses. Direct registry property reads did not identify
the models. Matching the driver personalities by vendor and product did.

If your app embeds another USB driver, give each extension a separate bundle ID and enable
both in Settings. Pass the ScanSnip extension’s bundle ID to `attachedScanners`. In the
[four-scanner hub test](ROADMAP.md#done), ScanSnip listed the three ScanSnaps and PhastPhoto
listed the Epson FF-680W. Unplugging the FF-680W left the iX500 available and vice versa.

```swift
let scanners = try DriverKitChannel.attachedScanners(driverBundleID: driverBundleID)
// In the selection handler, selected is the chosen Attachment from scanners.
let channel = try DriverKitChannel.open(attachment: selected)
let scanner = USBScanner(channel: channel)
```

Close the channel with `await channel.close()` on success, failure and cancellation. Refresh the list
after a disconnect or reset. Even an identical model can have a different owner. Never save the
temporary `id` or automatically choose another entry. To match Wi-Fi discovery before opening, use
`try await selected.readWiFiMACAddress()` (opens and closes just this service). With a channel already
open, use `try await scanner.readWiFiMACAddress()`. Compare the result with `announcement.hasMACAddress(_:)`.
Keep the address private. If unavailable or ambiguous, leave the transports unpaired.

The protocol layer underneath builds and parses packets without opening sockets:

```swift
import ScanSnipProtocol

// A UDP discovery probe for port 52217, and its reply. `clientMAC` is any stable, locally administered
// MAC: the scanner keys the session to it and does not check it against the real one.
let probe = VENS.probe(hostIP: myIPv4, hostMAC: clientMAC, replyPort: replyPort)
if let scanner = VENS.Announcement(replyBytes), scanner.knownModel?.wiFi == .vens {
    print(scanner.name, scanner.ipAddress, scanner.hasRegisteredHost)

    // Register on TCP 53219 the way the ScanSnap iOS app does: the password alone, no pairing. Send it as
    // soon as the scanner's 16-byte greeting arrives. (A Mac paired by ScanSnap Home can instead register
    // as `.pairedHost(hostID: VENS.hostID(mac: en1MAC))`.)
    let body = try VENS.registrationBody(
        interfaceVersion: scanner.interfaceVersion, hostIP: myIPv4,
        password: userPassword ?? scanner.factoryPassword, registrant: .mobile, date: .now, timeZone: .current)
    let frame = VENS.clientFrame(command: VENS.ControlCommand.register.rawValue, mac: clientMAC, body: body)
}

// Scan settings for the SCSI tunnel on TCP 53218.
let settings = VENS.ScanParameters(resolution: 300, pageSize: .automatic, detectsDoubleFeed: true)
let setParameters = VENS.scsiFrame(mac: clientMAC, cdb: VENS.Command.setParameters,
                                   output: VENS.parameterBlock(settings))
```

Things worth knowing (details in [docs/PROTOCOL-iX500-WiFi.md](PROTOCOL-iX500-WiFi.md) and
[docs/PROTOCOL-iX100-WiFi.md](PROTOCOL-iX100-WiFi.md)):

- **No pairing needed for a mobile registration.** The ScanSnap iOS app registers with reserve mode 1 and
  no host ID (`Registrant.mobile`), and the scanner checks only the password. Checked on the iX100 from a
  Mac and an iPhone, and on the iX500 from a Mac (2026-11-30).
- **Paired hosts are set up over USB.** Only USB commands add a computer to the iX500's host table, and
  pairing removes every other computer: the iX500 holds one paired computer. It refuses `REG HOSTID DATA` unless `CLR
  HOSTID ADATA` comes first, and refuses a second `REG` after one (answered `ff 00`, table unchanged; 2026-11-30). `USBScanner.readHostTable()` reads it and
  `replaceHosts(with:)` writes it as ScanSnap Home does. None of this is needed to scan with this package, which
  registers with the scanner's password. ScanSnap Home's host ID for a Mac is its `en1` MAC shifted left 16
  bits (`VENS.hostID(mac:)`).
- **Answer the greeting at once.** Each control command gets its own connection; send it as soon as the
  16-byte greeting arrives, or the iX100 closes the connection without answering.
- **Sessions expire.** Send a heartbeat probe (`VENS.heartbeatFlag`) at least every 10 seconds, or the
  scanner drops the session about 40 seconds after registering. `VENS.ControlCommand.release` ends it.
- **The iX500 always scans colour, both sides.** Grey and single-sided output are done on the host, and so is
  cropping on the iX500 only where it is not asked for: over Wi-Fi the scanner crops at every resolution at the
  automatic size, and over USB at every resolution (see "Cropping to the paper" below).
  So is blank-page removal in ScanSnap Home, which sends the same USB commands with it on or off; over Wi-Fi the
  scanner can drop blank sides itself (`ScanParameters.removesBlankPages`, off by default): a receipt's blank back
  is dropped and its front kept (checked 2026-11-30). Pages came upright over Wi-Fi and USB with the sheet loaded top edge first (ScanSnack's
  notes say rotated by 180° over Wi-Fi). The iX100 does more itself: it crops the page,
  picks the resolution and colour on automatic settings (`VENS.IX100ScanParameters`), and sends black and
  white as a Group 4 TIFF.
- **One client at a time.** Before registering, `WiFiScanner.standby` checks fresh discovery
  against the selected scanner's IP address, model and MAC. A reported USB, mobile or paired
  holder raises `ScannerError.registrationRefused(.busy)`. Wait for the other host to release.
  The firmware can still accept a competing registration between discovery and registration.
- **A held Scan button** (iX500, held until the light flashes): `WiFiScanner.standby(scanOnButton:onHold:noticePort:oneBatch:listensForStartupNotice:)`
  scans `onHold` for a hold, and without it scans `scanOnButton` as a long page when its page size is automatic.
  `.scanStarted(longPage:held:)` reports both: `held` for a hold, `longPage` for a long-page job. Pass the same job as
  both to scan a hold like a press and tell them apart by `held` (simulated tests only, not yet on hardware).
- **Who holds it, and so gets the Scan button.** `WiFiScanner.owner()` registers and releases at once: `.nobody`,
  `.thisClient` (scanning or standing by), `.computerOnUSB`, or `.anotherClient(holder)`, where the holder comes from
  discovery (`VENS.Announcement.holder`: its address, and `.mobile` or `.pairedHost`, a computer ScanSnap Home
  paired). A computer on USB gets the presses only until a client stands by over Wi-Fi, which takes them (iX500 and
  iX100 with ScanSnap Home on USB, 2026-12-01). On a Mac, `ScanSnapHome.runningOnThisMac()` says whether ScanSnap Home or its
  helper `SshResident` runs here (checked with Home 4.1.0). Checked on both scanners free and held by a mobile
  registration, and on the iX500 held by ScanSnap Home for Windows over Wi-Fi (state 4, `.pairedHost`). `scansnip owner` runs both.
- **A mobile registration takes the scanner from a paired host** (iX500, 2026-12-01; ScanSnap Home for Windows
  included), and then gets the Scan button; a mobile holder blocks everyone. Home takes a free scanner back by itself,
  so an app that wants the button keeps standing by. So `owner()` does not register over a paired holder, and an app needs no pairing.
- **Pairing a device** (iX500 over USB): `USBScanner.pair(hostID:)` makes the host table just that device, unpairing
  every other computer, ScanSnap Home's included; `unpairAll()` empties it. The device then registers as a paired host
  with `WiFiScanner.Configuration.pairedHostID` (for a phone or iPad, `VENS.hostID(mac:)` of its stable client MAC).
  Checked on the iX500 (2026-12-01); `scansnip usb hosts --pair <mac>`, then `--paired <mac>` on Wi-Fi commands.
- **The iX100 removes blank pages itself.** A sheet it judges blank comes back with no image; `WiFiScanner`
  counts it in `blankPagesSkipped` and yields no page. This is on by default, as in ScanSnap's apps; set
  `IX100ScanParameters.removesBlankPages` to false to get blank sheets as pages. Test with sheets that have a
  mark.
- **Feed only a loaded sheet.** The iX100's hardware status shows a sheet at the slot (byte 3) before it is
  loaded (byte 2, `VENS.iX100SheetReady`); `WiFiScanner` waits for the second, as the iOS app does.

### The iX1500

#### Foreground Scan action over Wi-Fi

**Checked on the iX1500 from a Mac, firmware AB00, 2026-12-16.** Use `.scanButton` for a temporary
mobile registration. Calling `scan(onPage:)` starts the scan immediately with no profile or button
press. Calling `standby()` waits for the physical Scan button. The demo exposes both actions.
The CLI command for the first is `scansnip ix1500 scan <address> --out scans/`.
When opening the view, use discovery and
optionally `readInfo()` or `readStatus()`. Keep one client for the view. Only the app's Scan action
should call `scan(onPage:)`. Do not start `standby()` or add a panel user.

```swift
// After discovery of the iX1500. The identity is local and no profiles are installed.
var config = IX1500Scanner.Configuration(identity: .generate(name: "My App"), profiles: [])
config.mode = .scanButton
config.parameters = VENS.ScanParameters(pageSize: .longPage)
config.includeBacks = true
let client = IX1500Scanner(transport: NetworkTransport(host: scanner.host), configuration: config)

// In the Scan action only. Deliver each page promptly to your app's page store.
try await client.scan { page in
    try await store.append(page)
}
```

One call attempts one job, up to the usual sheet limit. It uses the app's settings, ignores tile and
hold settings and never opens a notice listener. A second operation on this client throws
`ScannerError.alreadyScanning`. Cancel the calling task when closing the view, or request
`stopAfterCurrentSheet()` for a graceful stop. Await completion or `waitUntilIdle()` before reuse.
A throwing page handler aborts the job. Pages already delivered remain with the app.

Load paper first. The client checks for an idle panel and paper before registering. The panel
temporarily switches to mobile mode. The client checks the mobile state and feeder before starting
the job and attempts to release the scanner on success, failure or cancellation. A simultaneous
claim is still possible. See the [hardware check](PROTOCOL-iX1500-WiFi.md#app-initiated-mobile-scan-without-a-profile).

Omitting `config.mode = .scanButton` leaves the default `.panelUser` mode. Its direct scan is the
[experimental unregistered attempt](PROTOCOL-iX1500-WiFi.md#app-initiated-scan-without-registration)
that failed at StartJob on this scanner. It never falls back to mobile registration.

#### Scanning from the panel

For the temporary **Scan to the mobile device** screen over Wi-Fi, disconnect USB, use
`IX1500Scanner.Configuration.mode = .scanButton` with empty profiles and call
`standby(oneBatch: true)`. Wait for `.connected` before prompting for a press. No saved
panel user is required. See [button capabilities](BUTTONS.md) for other models and transports.

For a dedicated saved user, the scanner keeps only the chosen user's tiles. The following
example adds a user once with the owner's consent. Keep that identity for subsequent runs.

```swift
// `savedScanner`: the one the user chose from `BroadcastBrowser().browse()`, as in "Usage" above.
let scanner = try await ScannerDiscovery.locateSelected(savedScanner, wiFiProtocols: [.vens, .ssnr])
guard scanner.wiFiProtocol == .ssnr else { /* an iX500 or iX100: use WiFiScanner */ return }
let transport = NetworkTransport(host: scanner.host)

// Who is chosen on the panel, the users it lists, and firmware and page counts: no registration needed.
let status = try await IX1500Scanner(transport: transport).readStatus()
print(status.chosenUser?.name ?? "nobody", status.users.map(\.name))

// Once: a user of our own (keep the identity, e.g. in the keychain or app support, and reuse it).
let identity = IX1500Scanner.Identity.generate(name: "My App", colorID: 8)
let tile = SSNR.PanelProfile(id: myTileID, name: "My App", iconID: 78)   // 66 to 91 are the letters A to Z
let client = IX1500Scanner(transport: transport, configuration: .init(identity: identity, profiles: [tile]))
_ = try await client.addUser()
// Then: choose the user on the panel; Scan on its tile scans here. Each scan needs a folder of its own, since page
// numbers start at 0 again.
var folder = scans
for try await event in await client.standby() {
    switch event {
    case .scanStarted:
        folder = scans.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    case .page(let page):
        try page.data.write(to: folder.appendingPathComponent("page-\(page.index).jpg"), options: .withoutOverwriting)
    default: break
    }
}
```

**Which user is chosen.** Right after `.connected`, `standby()` reports the panel's chosen user as it finds it:
`.chosenOnPanel` when it is this user, `.notChosenOnPanel` when it is another; then again each time the panel changes
it. Show the app as ready only while this user is chosen. Standby requires an idle panel
before registration. If the panel is not idle (another host connected or pairing, a Scan-button client, or its user
list or settings open), or the scanner reports that the user is not chosen during registration, `.waitingForPanel`
comes first and the client retries every `retryInterval`, registering nothing until the panel is free (in both
modes; since 0.5.13, as in 0.5.8). `scan(onPage:)` throws `ScannerError.panelBusy(state)` instead, with the state the
panel showed (`SSNR.PanelState`: `.connected`, `.pairing`, `.scanButtonClient` or `.other(0xD0)`). 0.5.11 and 0.5.12
threw `unexpectedReply("iX1500: panel busy")` or `unexpectedReply("iX1500: cannot confirm the panel is idle")` in both
places. Over USB, `USBScanner` still reports a busy panel as `unexpectedReply`.

**Settings for a dedicated user’s tile.** A person can change a tile's scan settings on the panel: colour, grey or black
and white, one side or both, and the quality. The scanner reports them with the tile when Scan is pressed
(`SSNR.Profile.scanSettings`: changed to simplex and black and white on the iX1500, firmware AB00, 2026-12-13, the
reply said `single` and `monochrome`). By default a tile's scan follows them (`followsPanelSettings`, on both
`IX1500Scanner.Configuration` and `USBScanner.Configuration`), in place of the app's settings for that scan:

| Panel | Over Wi-Fi (`IX1500Scanner`) | Over USB (`USBScanner`) |
|---|---|---|
| One side | backs dropped | backs dropped |
| Black and white | made on the scanner (`.blackAndWhite`) | made on the device from the scan |
| Grey | colour, as no grey mode is known over Wi-Fi | made on the device |
| Colour | colour | colour |
| Normal, Better, Best, Excellent | 150, 200, 300, 600 dpi; 300, 400, 600, 600 in black and white | the same, rounded down to 150, 200, 300 or 600 |
| Automatic | the app's setting (black and white at the app's colour resolution doubled) | the app's setting |

The `resolution` values `normal`, `fine`, `superfine` and `excellent` show on the panel as Normal, Better, Best and
Excellent (checked by writing each, 2026-12-13). A combination the scanner does not take keeps the app's settings. The
settings come with `.scanStarted` (Wi-Fi) and `.tile` (USB) either way; set `followsPanelSettings` to false to ignore
them. The app's own settings apply again to the next scan. A hold stays a long page whatever the tile says: over
Wi-Fi colour at 600 dpi goes at 300 there, as the iX1500 refuses a long page at 600. `SSNR.buttonScanParameters` gives
the settings a Wi-Fi button scan uses (press or hold, the tile's settings), for an app to record them. Over USB a hold
is always a long page at the followed resolution (a long page at 600 dpi over USB not yet checked). Checked on the iX1500 (2026-12-13) with the tile set to
simplex and black and white and the app's settings colour and both sides: over Wi-Fi one G4 TIFF at 600 dpi (the
app's 300 doubled), front only; over USB one one-bit page at the app's 150 dpi, front only. ScanSnap Home does the same on the computer: it always asks
the scanner for colour and both sides.

**Showing the app's settings on the tile.** Give the tile `scanSettings` and the panel shows them, so a person sees
what a scan will do and can change it there for one scan:

```swift
let settings = SSNR.ScanSettings(colorMode: .color, sides: .both,
                                 quality: SSNR.ScanSettings.Quality(resolution: 300, blackAndWhite: false))  // Best
let tile = SSNR.PanelProfile(id: myTileID, name: "My App", iconID: 78, scanSettings: settings)
```

The panel offers Auto, Color, Gray and B & W for colour mode (`.automatic`, `.color`, `.gray`, `.blackAndWhite`)
and Auto, Normal, Better, Best and Excellent for quality (`.automatic`, `.normal`, `.better`, `.best`, `.excellent`).
Pass `.automatic` to show Auto. `Quality(resolution:blackAndWhite:)` returns a fixed level or nil.

When writing a tile, ScanSnip writes `auto` for an explicit `.automatic`. A nil field uses the template default
(automatic colour and quality, both sides). The difference matters when checking an existing tile. For example,
if the tile shows Best, requesting `.automatic` for quality triggers a rewrite to Auto. Passing nil for quality
leaves Best alone unless another change requires a rewrite.

When both fields show Auto, ScanSnip keeps the app's colour mode and resolution over Wi-Fi and USB. It does
not detect colour or choose a resolution from the paper size. If you choose a specific colour mode with Auto
quality, see the table above for how Wi-Fi adjusts the resolution.

A change made on the panel lasts for one scan. The tile then shows the written settings again without a rewrite.
On the iX1500 over USB (2026-12-13), changing a duplex tile to simplex scanned the front only, then the tile
returned to duplex.

**One Scan button instead of a user and tiles**, as the ScanSnap iOS app connects: set `configuration.mode =
.scanButton`. No `addUser()`, no pairing, nothing written to the scanner. While `standby()` runs the panel shows
"Scan to the mobile device", the identity's name and one Scan button, whichever user was chosen (even with ScanSnap
Home connected), and each press scans with `configuration.parameters`; when it stops, the panel goes back to the user
chosen before. The simple choice for an app that picks its own scan settings (checked from a Mac and an iPhone at
300 dpi, 2026-12-06; `scansnip ix1500 listen <address> --scan-button --identity <file>`).

```swift
var configuration = IX1500Scanner.Configuration(identity: identity, profiles: [])
configuration.mode = .scanButton
for try await event in await IX1500Scanner(transport: transport, configuration: configuration).standby() {
    if case .page(let page) = event { /* ... */ }
}
```

**Black and white made on the scanner.** By default the iX1500 sends colour JPEGs, as ScanSnap Home asks for them.
Set `colorMode` to `.blackAndWhite` to have the scanner make one-bit CCITT Group 4 TIFFs, cropped to the paper, as the
ScanSnap iOS app gets them:

```swift
configuration.parameters = VENS.ScanParameters(resolution: 600, pageSize: .longPage, colorMode: .blackAndWhite)
// Each .page(page) then has page.format == .tiff.
```

In black and white, `resolution` is the pages' resolution: 300, 400 or 600 dpi (the panel's Normal, Better and Best).
The iX1500 returns black and white at twice the window's resolution, so the library sends a window of half of it
(`ScanParameters.windowResolution`; `SSNR.blackAndWhiteParameterBlock`) and no `E9`, as the app does. A 600 dpi window
gave broken G4 data marked 1200 dpi, so the library never sends one. Only the automatic size and a long page are
taken (they are what crops), and `cropsToPaper` has no effect: black and white is always cropped. The TIFFs come as
the scanner sent them, with no cutting. A hold keeps the resolution. `WiFiScanner` refuses black and white: the iX500
scans colour only.

Checked from a Mac in one-button mode (2026-12-12, one marked sheet each): 600 dpi at the automatic size and as a long
page, then 400 and 300 dpi as a long page. Both sides came back each time, cropped to the sheet and at its own length,
as clean G4 TIFFs at the resolution asked for. Not yet checked: a sheet longer than the automatic size, a stack, and an
iPhone. Try it with `scansnip ix1500 listen <address> --scan-button --black-and-white --identity <file>
[--dpi 300|400|600]`.

`stopAfterCurrentSheet()` ends a scan once the sheet being read is done (both its sides come back and the job is
ended), for an iOS app about to run out of background time; standing by goes on (checked from an iPhone in the
background, 2026-12-06).

### Cropping to the paper

By default the iX1500 crops each side to the paper itself (the iX500 too: over Wi-Fi at every resolution at the automatic size, over USB at every resolution; below), so pages arrive without the grey backing beside them:

| Path | Setting | Checked |
|---|---|---|
| Wi-Fi (`IX1500Scanner`) | `VENS.ScanParameters.cropsToPaper`, at `.automatic` and `.longPage` size (`SSNR.parameterBlock`), not at 600 dpi colour; black and white always | a sheet at 300 dpi, long page, one-button mode, 2026-12-09 |
| USB (`USBScanner`) | `USBScanner.Configuration.cropsToPaper` (`FujitsuUSB.DuplexJPEGWindow.croppingModePages`); the iX1500 at 600 dpi: the length only | iX1500: three sheets at 300 dpi, 2026-12-09; a sheet at 300 and twice at 600 dpi, 2026-12-12. iX500: a sheet at 150, 300 and 600 dpi, three sheets at 300 dpi, a Scan-button hold, 2026-12-13 |

**600 dpi over USB** (checked from a Mac, 2026-12-12): the iX1500 cuts each side to the sheet's length but keeps the
window's whole width (8.7 in, 5224 pixels), with grey backing beside the paper. Crop the width in the app. Grey and black
and white are made from the same scan, so they are the same. At 300 dpi the same setting crops both. The iX500 crops the
width at 600 dpi too (2434 of 5224 pixels, 2026-12-13).

Turn it off to get the whole window's width, as ScanSnap Home asks for it (Home crops on the computer). A fixed page
size (A4, Letter and so on) is never cropped. The iX100 crops at its automatic page size over Wi-Fi
(`VENS.IX100ScanParameters`). The iX500 over Wi-Fi crops at 150, 200, 300 and 600 dpi at the automatic size, and as a long page below 600 dpi (`VENS.iX500ParameterBlock`, the iX1500's iOS-app
block; checked 2026-12-12 and 2026-12-13: a slip 1731 × 1202 of 2608 at 300 dpi, 609 and 642 pixels wide of 1296 at 150, 843 and 819 of 1728 at 200, a long page and a Scan-button hold 780 to 980 wide of 2608, three sheets in one job; 600 dpi: 2414 and 2410 wide of 5216, and three sheets; blank-page removal below 600 dpi together with it), and gets Home's whole width at a fixed size. A long page at 600 dpi is refused (it jammed the iX500, 2026-12-13), and a Scan-button hold at 600 dpi scans a long page at 300 dpi. The iX500
over USB crops at 150, 300 and 600 dpi and on a Scan-button hold (2026-12-13: a sheet 1206 × 1728 of 2608 at 300 dpi, 2434 of 5224 at 600 dpi, a long page 987 wide); the iX100 over USB is not yet checked with a crop setting and gets Home's whole width whatever
`cropsToPaper` says (`ScanSnapModel.cropsToPaperOverUSB`, true for the iX1500 and the iX500). Over USB, the
automatic-width bit with Home's overscan left on hung an iX1500 until it was turned off and on; the library never
sends that.

**The iX1500 over USB at 600 dpi** cuts only the length: each side keeps the whole window's width (5224 pixels).
Colour and grey come that way; crop them in the app. Black and white is made on the device, and its light grey
backing (about 220 of 255) would turn white, so `USBScanner` first finds the paper's columns in the grey image
(`PaperEdges`: white paper is 247 to 253 there, its edge a shadow of about 195) and cuts the page to them, 1/100 in
wider each side. Checked 2026-12-13: a sheet about 104 mm wide came 2468 and 2469 pixels wide of 5224, front and back.
When the edges are not clear (paper reaching a side, an uneven backing, paper no brighter than it) the page keeps the
whole width, so a page 5224 wide is uncropped.

**The iX500's page length over Wi-Fi** (checked from a Mac, 2026-12-12): at 300 dpi the JPEG already has the sheet's
length (2608 × 1424 for a small slip); at 600 dpi it has the whole 373 mm window (5224 × 8808, grey below a 2768-line
sheet). `WiFiScanner` reads the image information after each sheet and cuts both sides to the sheet's lines (at
600 dpi the width stays the window's only with `cropsToPaper` off or at a fixed size). Pages are never lengthened.

**600 dpi colour over Wi-Fi** (checked from a Mac, 2026-12-11): the iX1500 refuses a long page there, cropping on or off, and
the cropping settings hung it until it was turned off and on. `IX1500Scanner` sends every 600 dpi scan through
`SSNR.wiFiParameters`: the automatic size (373 mm; a longer sheet jams) and no cropping, so pages keep the grey backing
beside the paper; crop them in the app. A hold at 600 dpi scans a long page at 300 dpi, and an `onHold` long page at
600 dpi is sent at the automatic size. `scanStarted`'s `longPage` reports what was sent.

Every scan asks for a long page (863 mm, `PageSize.longPage`): with the automatic size the iX1500 stops a longer
sheet, such as a receipt, with a jam rather than cutting it. Holding a tile's Scan for 3 s or more (the button turns
yellow) is reported as `scanStarted(_, longPage:, held: true)`. By default a hold scans `Configuration.parameters` as
a long page; `standby(onHold:)` names other settings for a hold, sent as given (simulated tests only, not yet on
hardware). With the default settings a press is `longPage: true, held: false`. In `.scanButton` mode a hold reads as a
press, so that mode relies on the default and `onHold` is not used.
A long page's JPEG has the window's height, so `IX1500Scanner` cuts it to the sheet's length from the image
information; shorter sheets come back at their own length (checked at 300 dpi, 2026-12-06). Each scan also restarts
the panel's sheet count (`SSNR.startJob`).

Quit ScanSnap Home before `addUser()`: the scanner pairs with one computer at a time. `WiFiScanner` refuses an
iX1500 (`ScannerError.unsupportedModel`), and so do `scansnip scan`, `listen`, `power-off` and `wifi-setup`; `scansnip
discover`, `info` and `owner` take it, and `scansnip ix1500 scan`, `add-user`, `update-user`, `remove-user` and `listen` drive `IX1500Scanner`.

Over USB, `USBScanner` scans an iX1500 as it scans an iX500 (`scansnip usb scan --model ix1500`) and reads its setup
(`scansnip usb info`, `wifi`, `mac`, `hosts`, `power-off`). The setup writes and `setPowerOff` throw
`ScannerError.unsupportedModel` on it.

An iX1500 can [scan one batch from an existing computer tile](BUTTONS.md#one-existing-computer-tile-over-ix1500-usb)
without saving the iPad as a panel user. Its temporary mobile screen is verified only over Wi-Fi.

For a dedicated saved user, follow ScanSnap Home for Windows. It manages the panel
over USB with the Wi-Fi JSON calls inside `SETUP PROF INFO` diagnostics (`SSNR.USBPanel`), and `USBScanner` does the
same (checked on 2026-12-08: taps and a hold on its tile scanned from a Mac, and taps from an iPad Pro
(M1) through the driver): set `Configuration.panelUser` (the same `IX1500Scanner.Identity`
as over Wi-Fi is the same user), add the user once with `addPanelUser()` (or `IX1500Scanner.addUser()` over Wi-Fi),
then `standby()` writes its tiles whenever it is chosen on the panel and scans when Scan is tapped on one (a hold scans
a long page). Without a panel user `standby()` refuses an iX1500. `readPanel()` reads the users and tiles without
writing. `updatePanelUser()` writes the user's name and colour, and its tiles while it is chosen; `removePanelUser()`
takes the user and its tiles off the panel while another user is chosen. Both match `IX1500Scanner`'s `updateUser()`
and `removeUser()` over Wi-Fi and were checked on 2026-12-08 (`scansnip usb panel`, `usb panel --add-user`,
`--update-user`, `--remove-user`, `usb listen --identity <file> --scan`).

Only the panel chooses its user: neither the announce nor a list write with another user selected does (the scanner
refused that write, 2026-12-08). When another user is chosen and then this one again, `standby()` writes its tiles
again (within about 3 s) and Scan works. When it stops it lets go of the panel, which then shows the user greyed with
"The device is not responding", as after ScanSnap Home quits; an iOS app should stop standing by when it goes to the
background, as the demo app does. While one host stands by, Scan was seen active even with another user chosen (iPad,
2026-12-08); what a tap there does is not yet known.

```swift
var configuration = USBScanner.Configuration(resolution: 300)
configuration.panelUser = .init(identity: identity, profiles: [tile])
let scanner = USBScanner(channel: try USBChannel.open(), configuration: configuration)
_ = try await scanner.addPanelUser()        // once; then choose the user on the panel
for try await event in await scanner.standby() {
    if case .page(let page) = event { save(page) }
}
```

## Configuration and setup

For a first scan, follow the [setup guide](SETUP.md). Store the client settings in your app.
These include timeouts and the details that identify the app to the scanner. The scanner keeps
its own settings, such as the network name and power-off time. Use the
[settings API](#the-scanners-stored-settings) to change them.

Choose the Wi-Fi client for the model that discovery reports.

| Scanner | Client | How to start a scan |
|---|---|---|
| iX100, iX500, experimental iX110 | `WiFiScanner` | Use the scan parameters for that model. The iX110 must answer with the iX100 protocol. |
| iX1500, experimental iX1600 | `IX1500Scanner` | Set `mode` to `.scanButton` and call `scan` to start from the app. Use `standby` to wait for a button press. |
| Experimental iX2500 | `IX2500Scanner` | Use the [HTTPS client](#experimental-ix2500-wi-fi). A device code or profile may be necessary. |

### Client settings: timeouts and registration

The next table applies to `WiFiScanner.Configuration`.

| Setting | Default | What it does |
|---|---|---|
| `clientMAC` | required | The MAC this client sends; the scanner keys the session to it. Any stable, locally administered address (`randomClientMAC()` once per device, then store it). |
| `password` | nil | The scanner's password; nil uses the factory one (the serial's last four), worked out from the name the scanner announces. A renamed scanner hides its serial, so pass the password (on the iX500 it is the settings file's `PwdCode`, which `readNetworkSetup` returns as `password`). |
| `pairedHostID` | nil | Register as this paired host (`VENS.hostID(mac:)`) instead of as a mobile client; needs the ID in the iX500's host table (`USBScanner.pair(hostID:)`). Nil registers as the ScanSnap mobile apps do: no pairing, and the Scan button still works. |
| `commandTimeout` | 15 s | Each control or SCSI command's reply. |
| `readTimeout` | 60 s | One page image (feeding and scanning a sheet takes several seconds). |
| `firstSheetTimeout` | 180 s | Waiting for the first sheet. |
| `nextSheetTimeout` | 10 s | Waiting for each further sheet; when it passes, the job ends normally. |
| `pollInterval` | 0.5 s | How often the paper sensor is read while waiting. |
| `heartbeatInterval` | 5 s | Heartbeats keep the reservation; the scanner drops one about 40 s after registering without them (send at least every 10 s). |
| `onProgress` | nil | Where a scan is, for UI status and diagnosis. |

Around it: `NetworkTransport(host:connectTimeout:)` (10 s per connection); `ScannerDiscovery.locateSelected(_:
addressTimeout:browseTimeout:)` and `locate(remembered:addressTimeout:browseTimeout:)` (4 s at the saved address, then
a search of up to 6 s); `ScannerDiscovery.find(using:
timeout:)` (10 s at one address); `BroadcastBrowser().browse(timeout:)` (5 s).

`USBScanner.Configuration` (USB, macOS and iPadOS):

| Setting | Default | What it does |
|---|---|---|
| `resolution` | 150 | 150, 200, 300 or 600 dpi. On the iX2400 and iX2500, 150 and 200 select 300 dpi. |
| `colorMode` | `.color` | `.color`, `.gray` or `.blackAndWhite(threshold:)` (made on the device from grey). |
| `grayFromScanner` | true | Ask the scanner for grey (a third of colour's data); the iX500 always sends colour. |
| `model` | nil | Picks the command sequence; nil reads it from INQUIRY. |
| `includeBacks` | true | On a duplex scanner, return the back of each sheet after the front. |
| `maximumSheets` | nil | End after this many sheets (the iX500 ejects one it had started to pick; the iX1500 ejects every sheet left). |
| `commandTimeout` | 10 s | An ordinary command. |
| `readTimeout` | 30 s | One image read (the first waits while the sheet feeds). |
| `firstSheetTimeout`, `nextSheetTimeout` | 180 s, 10 s | As over Wi-Fi. |
| `pollInterval` | 0.2 s | The paper sensor while waiting. |
| `buttonPollInterval` | 0.04 s | `standby`: the hardware status, for the Scan button (the iX500 shows a press for about 0.1 s). |
| `buttonReleaseWait` | 10 s | `standby`: after a hold shows, how long to wait for the button to be let go before scanning. |
| `buttonSheetTimeout` | 3 s | `standby`: how long a button scan waits for a sheet; it ends once the feeder is empty, with no next-sheet wait. |
| `resumesCloudWaiting` | true | iX100: put ScanSnap Cloud's wait back after a scan that ended it. |
| `onProgress` | nil | As over Wi-Fi. |

For the VENS Wi-Fi client, `scansnip` accepts `--password`, `--paired <mac>` and `--next-sheet <seconds>`.

### Ports

Discovery uses UDP **52217**. The iX2500 uses HTTPS on TCP **443** for the scan.
The VENS and ssNR clients use TCP **53218** for scans and TCP **53219** for control.
VENS also uses UDP **52217** for heartbeats. The following ports receive notices.

- **The notification port** (`VENS.notificationPort`, 55265, ScanSnap Home's): where the scanner sends the Scan
  button, the lid closing and notice `0x11` (taken by another client) to the client holding it. The client names it
  when it registers, so any port works: `WiFiScanner.standby(scanOnButton:onHold:noticePort:oneBatch:)` takes it, and 0 picks a free
  one. ScanSnap Home's helper has 55265 on a Mac where it runs; `scansnip listen --port n` sets it.
- **The startup-notice port** (`VENS.startupNoticePort`, 53220): where the scanner announces itself after the lid is
  opened, broadcast and to the registered host. This one is a **stored setting** (`[conn] ReadyNotificationPort` in
  its settings file). `standby` listens on 53220 when it is free. ScanSnap Home's Wi-Fi tool changes it over USB
  (`SETUP NET CMD 0x100A`, captured 2026-12-03; docs/PROTOCOL-iX500-WiFi.md); this package does not send that write
  yet.

**Leaving the startup-notice port to ScanSnap Home** (iX500 and iX100, since 0.5.12). ScanSnap Home can use 53220
too. When another program binds it first, Home warns that its startup notification port is occupied. An app whose
helper stands by from login meets this. Pass `listensForStartupNotice: false`:

```swift
for try await event in await client.standby(scanOnButton: job, noticePort: 0, listensForStartupNotice: false) {
    // ...
}
```

`standby` then binds only `noticePort` (0 still means any free port) and never opens 53220. Button notices, the
lid-closed notice and notice `0x11` are unchanged: they go to `noticePort`. The default, `true`, behaves as before.
The `IX1500Scanner` never binds 53220, so it has no such option.

The cost: the lid-opened notice is not heard, so `.registeredAgain` never comes. After the scanner is turned off and
on, its registration is gone, the standby stream stays open, and no button notice arrives. The app must notice
by itself and stand by again:

- Run discovery from time to time (`ScannerDiscovery`). The reply's holder (`VENS.Announcement.holder`) is no
  longer this client once the scanner has restarted, or the scanner does not answer while it is off.
- When this happens, and when the computer wakes from sleep, drop the stream and call `standby` again. This
  registers again.

- The lid-closed notice still arrives on `noticePort` (`.notice` with `.lidClosed`). Take it as the sign that the
  registration is about to be lost.

**Checked on the iX500** (2026-12-21, Wi-Fi only, no USB cable, from a Mac on macOS 27.2.1 with
`scansnip listen --port 0 --no-startup-port --scan`; ScanSnap Home for macOS on the same Mac):

1. Standby bound one UDP port and left 53220 free. A press of the Scan button scanned both sides.
2. ScanSnap Home, started while the standby ran, showed no port warning. Its helper bound 53220. The standby kept
   the scanner (discovery state `03`).
3. Lid closed: the lid-closed notice arrived. Lid opened: nothing arrived, and a press of the Scan button did not
   reach the standby. The stream stayed open, with no error. Discovery gave no answer while the scanner was off, then
   no holder (state `01`).
4. A new `standby`, with Home still running, registered at once. A press scanned both sides.
5. In place of sleep, the standby's process was frozen for 70 s, so it sent no heartbeats. The scanner dropped the
   registration (no holder, state `01`). The resumed standby did not get it back and reported no error. A new
   `standby` registered at once.

**Not yet checked on hardware:** the iX100; a real sleep and wake of the computer; a press of the Scan button after
that freeze; and ScanSnap Home holding the same scanner (over USB or as a paired Wi-Fi host) at the same time. The
simulated tests cover the option with `SimulatedScanner.openLid()` and `boundNoticePorts`.

### The scanner's stored settings

| Setting | Read | Write | Checked on hardware |
|---|---|---|---|
| Wi-Fi setup (network, name, password, keys, mode) | `USBScanner.readNetworkSetup(listNetworks:)`, `scansnip usb wifi`; on the iX100 also over Wi-Fi, `WiFiScanner.readNetworkSetup`, `scansnip wifi-setup` | — | read on the iX500 and iX100 (2026-11-30) and the iX1500 (2026-12-06) |
| The scanner's Wi-Fi MAC address (links a scanner on USB to the same one on Wi-Fi) | `USBScanner.readWiFiMACAddress()`, `macAddress` in either read, `scansnip usb mac`; match with `VENS.Announcement.hasMACAddress(_:)` | — | iX500 (2026-12-05) and iX1500 (2026-12-06); not the iX100 |
| Rejoin the current network | | `USBScanner.reapplyNetwork()`, `scansnip usb wifi --reapply` | iX500 and iX100 (2026-11-30) |
| Join another network | the network list in the read | `USBScanner.joinNetwork(ssid:passphrase:)`, `scansnip usb wifi --join` | iX500 (2026-11-30); not the iX100 |
| IP address: DHCP or fixed | `addresses` in the read | `USBScanner.setAddressing(_:allowingOtherSubnet:)`, `scansnip usb wifi --dhcp`, `--fixed … --netmask … --gateway …` | iX500 (2026-12-03); not the iX100 |
| Automatic power-off | `WiFiScanner.readPowerOff()`, `USBScanner.readPowerOff()` | `setPowerOff(_:)` on either (1, 2, 4, 8 h or never), `scansnip power-off --set`, `scansnip usb power-off --set` | iX500 over Wi-Fi and USB (2026-12-03); not the iX100. The iX1500: read over USB (2026-12-06); the write refused on both paths, and over Wi-Fi the read too, as it closed the connection (2026-12-06) |
| iX1500 touch-panel users | `IX1500Scanner.readStatus()`, `scansnip owner` (names only; the profile list also holds ScanSnap Cloud tokens, never kept); over USB `USBScanner.readPanel()`, `scansnip usb panel` | `IX1500Scanner.addUser()`, `updateUser()`, `removeUser()`; `scansnip ix1500 add-user`, `update-user`, `remove-user`; over USB `USBScanner.addPanelUser()`, `updatePanelUser()`, `removePanelUser()`, `scansnip usb panel --add-user`, `--update-user`, `--remove-user` | iX1500 over Wi-Fi (2026-12-06) and USB (2026-12-08) |
| iX1500 tiles (profiles) | | written by `IX1500Scanner.standby()` whenever its user is chosen: name, icon (66-91 letters), user and tile colours 1-8; over USB by `USBScanner.standby()` with `Configuration.panelUser` | iX1500 over Wi-Fi (2026-12-06) and USB (2026-12-08) |
| Paired computers (host table) | `USBScanner.readHostTable()`, `scansnip usb hosts` | `pair(hostID:)`, `unpairAll()`, `replaceHosts(with:)`, `scansnip usb hosts --pair`, `--unpair-all` | iX500 (2026-11-30 to 12-01); the iX1500's read (2026-12-06), its writes refused |
| Scanner name | in the read (`[system] ScannerName`) | `USBScanner.rename(to:)`, `restoreFactoryName()`, `scansnip usb rename <name>`, `--factory` | iX500 and iX100, `--factory` on both (2026-12-05) |
| Scanner password | in the read (`password`) | not yet: Home sends it in the same write (`0x1002`), captured | — |
| Startup-notice port | in the read (`[conn] ReadyNotificationPort`) | sent unchanged with a rename (`0x100A`); not changed on its own yet | — |
| ScanSnap Cloud mode (iX100) | `FujitsuUSB.isWaitingToScan` in the hardware status (the wait, not the setting) | `USBScanner.turnOffCloudMode()`, `scansnip usb cloud-off` (off only) | iX100 (2026-12-12) |
| Wi-Fi mode, the scanner's own access point, reset | in the read (`WifiMode`, `[ap]`) | not planned without a capture; opcodes are never tried blind | — |

All writes go over USB except the power-off time, which a mobile registration can also set over Wi-Fi. Blank-page
removal, resolution and colour are per scan, not stored.

**Reading.** `readNetworkSetup(listNetworks:)` changes nothing and returns the settings file (`settings`, sections of
`key=value`), whether the scanner is on its network, the networks it sees and how many computers are paired. The
scanner's password (`password`) and its Wi-Fi keys (`settings.secret("SecKey", in: "wlan")`, `"ap"` for its own
access point) come back decoded, so treat the result as secret and never log it. Over Wi-Fi,
`WiFiScanner.readNetworkSetup(listNetworks:)` reads the same from an iX100 (control command 0x40); there is no host
table over Wi-Fi. The scanner gives it to any client that knows its password, which is the serial's last four unless
changed, and the settings file includes the key of the network it joins.

**The same scanner on USB and Wi-Fi.** `readWiFiMACAddress()` reads only the network state, in its own setup session
(no writes), and returns the scanner's Wi-Fi MAC address; a discovered scanner with `announcement.hasMACAddress(mac)`
is the same one. This works for a renamed scanner too, whose Wi-Fi name no longer carries the serial number.

```swift
let mac = try await usbScanner.readWiFiMACAddress()
let sameOnWiFi = try await BroadcastBrowser().browse(timeout: .seconds(5))
    .first { $0.announcement.hasMACAddress(mac) }
```

**Network.** `reapplyNetwork()` joins the network the scanner is already set up for again (only a network saved as
WPA2/AES, or MIX/AUTO as the iX100 saves it; the scanner leaves Wi-Fi for a few seconds): the iX500 and the iX100 each
came back on Wi-Fi with their settings unchanged. `joinNetwork(ssid:passphrase:)` joins a WPA2/AES network the scanner
can see, as ScanSnap Home's Wi-Fi settings do: the iX500 joined its own network, another one and an iPhone's hotspot.
It matches the name whatever its apostrophe or quote style (`Network.named`: an iPhone names its hotspot with `’`,
which the iX500 listed as `'`) and joins with the name the scanner listed. It takes `WifiMode` 0 (the iX500) or 2
(automatic, the iX100), and the join carries the authentication and cipher the scanner saved for its network
(`MIX`/`AUTO` on the iX100), else the network's own. It refuses a passphrase that cannot be WPA2 (8 to 63 printable
characters) before writing. A wrong passphrase is answered after about 13 s with a failure code, and the scanner keeps
the wrong key in place of the one that worked (seen in a capture of ScanSnap Home, 2026-11-30). `joinNetwork` then
re-sends the join of the network the scanner had before and throws `ScannerError.networkJoinFailed(result:restored:)`,
which says whether the scanner is back on that network (checked on an iX500: `0x1000` after 14 s, then back on its
network with the right key). `reapplyNetwork()` throws the same error if the scanner cannot rejoin.

**Address.** `setAddressing(_:allowingOtherSubnet:)` switches the scanner between `.dhcp` and
`.fixed(address:netmask:gateway:)`, as ScanSnap Home's Wi-Fi tool does (`0x1003`). The scanner takes the address at
once and does not check it, so a fixed address outside its network's subnet leaves it out of reach over Wi-Fi until
USB sets it back: this refuses one unless `allowingOtherSubnet` is set, and refuses a malformed address, netmask or
gateway either way. On an iX500 (2026-12-03) its own leased address made fixed, a move to another fixed address
(answering there about 20 s later), DHCP again, and a refused address outside the subnet all behaved so. A scanner
moved to a new address is found again by `ScannerDiscovery.locateSelected`, which searches when the saved address does
not answer.

**Automatic power-off.** `readPowerOff()` and `setPowerOff(_:)` read and set the iX500's power-off time, over Wi-Fi
(`E6`, as Home for macOS does) or USB (`SET POWOFF TIME `, as Home for Windows does), with the values Home offers:
1, 2, 4 or 8 hours, or never. Each was set and put back to 4 h on hardware (2026-12-03). The iX100's values are not
yet known.

**Pairing.** None is needed to scan: this package registers with the scanner's password. `pair(hostID:)` makes the
iX500's host table just that one device, which unpairs every other computer, ScanSnap Home's included; see "Things
worth knowing" above.

**Name and password.** A scanner renamed in ScanSnap Home announces that name instead of `iX500-<serial>`, so its
factory password cannot be worked out: pass `Configuration.password` (without it, `WiFiScanner` throws
`ScannerError.passwordRequired`). Only a name of the factory shape, `iX500-` and capitals and digits, gives a serial,
so a name such as `ix500-scansnip` is not mistaken for one.

`rename(to:)` renames the scanner over USB as ScanSnap Home does: the name and password write (`0x1002`) with the
new name and the password exactly as the settings file holds it, then the startup-notice port write (`0x100A`) with
the port unchanged. Names are 1 to 64 letters, digits and `-` (the Wireless Setup Tool's rule). Only
`[system] ScannerName` changes: the scanner's own access point keeps `iX500-<serial>` (`[ap] Essid`). **After a rename
the factory password can no longer be worked out from discovery**, so Wi-Fi clients need `Configuration.password`
(the settings file's `PwdCode`, which `readNetworkSetup` returns as `password`). `restoreFactoryName()` (`scansnip usb
rename --factory`) renames it back to `[ap] Essid`, after which the serial shows again. Checked on an iX500 (firmware 0U00, 2026-12-05): renamed, discovery announced the new name at once, a Wi-Fi registration with the unchanged password worked, then renamed back and to its factory name and again (`--factory` gave the factory name and password back),
and on the iX100 (firmware 0V00, 2026-12-05): renamed from its factory name, discovery announced the new name, registration needed the password and took it, then `--factory` put the factory name back and the factory password worked again. `scansnip discover` prints a name the owner gave, never a factory one.
Renaming over Wi-Fi is not supported: ScanSnap Home for macOS, connected to the iX500 over Wi-Fi, offered no way to rename it and sent no setup command (2026-12-05).

**Recovering.** `recover()` gets a scanner that an earlier session left mid-command answering again, then identifies
it. It clears halts, reads and drops anything still queued, wakes the scanner, reads any pending sense, then reads
INQUIRY, the limits and the hardware status. ScanSnap Home's "Recover USB" button sends no USB reset (capture,
2026-11-30), only its usual find sequence; `recover()` sends that sequence's reads but not its writes. It cannot help a
scanner that has stopped answering altogether: turn that one off and on. Run on a healthy iX500 (2026-11-30); not yet
on a scanner left stuck mid-read.

## Scan information in files (optional)

Off unless the app asks: `ScanProvenance` (in `ScanSnipMetadata`) holds the scanner's make and model, firmware,
the date and time with its time zone offset, resolution, pixel size, colour, side, sheet and page, and the
software. It writes them as standard tags (TIFF `Make`, `Model`, `Software`, `DateTime`, `X/YResolution`; EXIF
`DateTimeOriginal`, `DateTimeDigitized`, `OffsetTime*`, `PixelX/YDimension`, `UserComment`; XMP `xmp:CreatorTool`,
`xmp:CreateDate`, `xmp:ModifyDate`, `aux:Firmware`, and a one-line `dc:description` when the file has none), so Finder, Preview,
Photos and `exiftool` show them. The compressed image is copied, not re-encoded (the iX100's Group 4 TIFFs
included), and tags already in the file are kept; the file itself is no longer byte for byte the scanner's. An empty
`ScanProvenance` writes nothing, and in a PDF the app's own `Subject`, `Creator` and `Keywords` are kept (the
keywords are added to). JPEG, PNG and TIFF only: HEIC is not checked. Checked on hardware with the iX500's colour JPEGs over USB
(2026-11-30); Wi-Fi pages and USB grey or black and white not yet. It has the same shape as `ScanProvenance` in phastphotoswift.

```swift
import ScanSnipMetadata

// Wi-Fi: size, colour and (unless given) resolution come from the page's own file; info adds the firmware.
let provenance = ScanProvenance(page: page, scanner: scanner, info: try? await client.readInfo(), software: "MyApp 1.0")
try page.data(stampedWith: provenance).write(to: url)     // nil writes the page as it came

// USB: JPEG pages are stamped as they are; pages of raw pixels get it as you encode them.
let provenance = ScanProvenance(page: page, info: info, software: "MyApp 1.0")
provenance.addImage(cgImage, to: destination)              // instead of CGImageDestinationAddImage

// PDF: merges Title, Author, Subject, Creator, Producer, Keywords, CreationDate and ModDate into a document
// your app built (this package does not make PDFs).
provenance.write(to: pdfDocument, title: "Receipt")
```

**The serial number is opt-in.** It identifies the scanner, and on Wi-Fi its last four characters are the factory
password, so it is written (EXIF `BodySerialNumber`) only when you set `serialNumber` or pass
`includingSerialNumber: true`, and never into a PDF or the summary line. Over Wi-Fi it comes from the scanner's
name, so a renamed scanner has none; the scanners give none over USB. `scansnip scan` and `scansnip usb scan` take
`--metadata`, and `--metadata-serial` adds the serial; if writing it fails, the page is saved without it and the
scan goes on.

Limits of Apple's writers (macOS 27.2): TIFF files get no EXIF `OffsetTime*` or `UserComment` (the offset is still in
`xmp:CreateDate`, the summary in `ImageDescription`); PNG files get `xmp:CreateDate` and `xmp:ModifyDate` without the offset; and PDFKit
writes the PDF's Info dictionary but no XMP, and on macOS 26 replaces `Producer`, `CreationDate` and `ModDate` with its
own when it saves (macOS 27 keeps them). `DateTimeOriginal` is the scan time, since for a document the scan is
the original; set `marksScanAsOriginal = false` for photo prints.

## Development

```bash
swift build && swift test
```

```bash
xcodebuild -scheme ScanSnip-Package -destination 'generic/platform=iOS Simulator' build
```

The tests need no scanner. They check byte layouts against the published protocol notes and run the client
against a simulated iX100 that behaves as the real one did, using documentation addresses (192.0.2.x),
locally administered MACs and made-up serial numbers.

To try a real scanner from a Mac, build the `scansnip` tool (its own package, so this one stays library-only):

```bash
swift build --package-path Tools/scansnip
```

```bash
Tools/scansnip/.build/debug/scansnip scan 192.0.2.20 --color auto --out ~/Desktop/scans --trace
```

`--trace` prints every command and the shape of each reply (never the password or image data).

Each scan saves its pages in a new folder in the `--out` directory, such as `scan-20261222-221500/scan-001.jpg` and
`scan-001-back.jpg`, or `usb-page-1.jpg` over USB. A second scan in the same second gets `-2`. No earlier file is ever
replaced, and with `listen` each press of the Scan button gets its own folder. The tool prints each saved path; a
script that read fixed names such as `usb-page-1.jpg` has to read them from there.

Given no address, a command uses the scanner used last, found by its MAC address, and stops with an error when that one
does not answer. Giving an address saves that scanner. With none saved a command uses the only scanner that answers, and
does not save it, since nobody chose it. A record from an earlier version has no MAC address: give the scanner's address
once to save it again. `power-off --set` needs a saved scanner or an address. An address goes right after the command,
before the options; anywhere else the tool stops rather than use another scanner.

`swift test --package-path Tools/scansnip` tests the saved scanner, the batch folders and the words on the command line.
The demo app compiles the same `BatchFolder.swift` and `SavedScanner.swift`.

`Examples/ScanSnipDemo` is a small SwiftUI app on `ScanSnipScanner` for iPhone and iPad. Generate its project
with [XcodeGen](https://github.com/yonaskolb/XcodeGen), and to run it on a device put your team and bundle ID
in `Config/Local.xcconfig` (see `Config/Local.xcconfig.example`):

```bash
cd Examples/ScanSnipDemo && xcodegen generate && open ScanSnipDemo.xcodeproj
```

Its `ScanSnipDemoUSB` target is the same app for M-series iPads with the USB driver embedded and a USB section
(scan, scanner info, and standing by for the Scan button or, on an iX1500, a tile of its own panel user, which it
adds and removes; all over USB); see [Drivers/ScanSnipUSBDriver](../Drivers/ScanSnipUSBDriver/README.md) for signing
and turning the driver on.
