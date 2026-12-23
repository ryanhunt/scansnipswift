# scansnipswift

Swift packages for Fujitsu/Ricoh **ScanSnap** document scanners. Use them in iOS, iPadOS and macOS apps.

Your app supplies the user interface. The packages find the scanner, start a scan and return
one image for each scanned side. They can also read scanner information and add scan details to files.

**[Set up a scanner and make a test scan](docs/SETUP.md)**

## Status

[Version **0.5.15**](https://github.com/ryanhunt/scansnipswift/releases/tag/0.5.15)
makes `IX1500Scanner.standby()` take a Scan press from the status of an iX1600. That model was seen
to send no notice for the button. This is not yet checked on an iX1600. The iX1500 works as before.

[Version **0.5.14**](https://github.com/ryanhunt/scansnipswift/releases/tag/0.5.14)
adds `ScannerDiscovery.locateSelected`. It finds the scanner that the user chose by its MAC address.
It never takes a different scanner. An app that saved its scanner with an earlier version must
[ask the user to choose it again](#scan-over-wi-fi-with-an-ix100-or-ix500) one time. The `scansnip`
tool and the demo app now put each scan in a new folder.

[Version **0.5.13**](https://github.com/ryanhunt/scansnipswift/releases/tag/0.5.13)
makes the iX1500 wait for a busy panel again over Wi-Fi. `standby()` reports `.waitingForPanel`,
and `scan(onPage:)` throws `ScannerError.panelBusy`. Since 0.5.12 an app can leave the startup-notice
port (UDP 53220) to ScanSnap Home. Pass `listensForStartupNotice: false` to `WiFiScanner.standby` on
the iX500 and iX100.
Standby then binds only the button notification port, and ScanSnap Home does not warn
that its port is occupied. The app does not hear the lid-opened notice, so it must
[find the scanner and stand by again](docs/DEVELOPER-GUIDE.md#ports) after the scanner
restarts. The default is unchanged. Checked on the iX500 (2026-12-21), not yet on the iX100.

[Version **0.5.11**](https://github.com/ryanhunt/scansnipswift/releases/tag/0.5.11)
adds [scan actions by model and transport](docs/BUTTONS.md). Use
`ScanSnapModel.buttonCapabilities(over:)` to decide which buttons to show.

- Pass `oneBatch: true` to standby to release after one scan attempt. Wi-Fi standby
  checks ownership before registering and filters duplicate and foreign notices.
- On iX500 Wi-Fi, a stack could feed completely while the app received only the first
  pair of images. This release fixes a race between paper detection and feeding.
- On iX1500 USB, `USBScanner.standbyOnExistingTile(_:)` accepts a short press on a
  chosen computer tile without saving the app as a user. The displayed sheet count
  restarts for each USB batch. **Scan to the mobile device** remains Wi-Fi only.

[Hardware tests](docs/ROADMAP.md#where-each-path-stands) returned all six images from
three duplex sheets on both models over Wi-Fi on iPhone and USB on M-series iPad.

[Version **0.5.9**](https://github.com/ryanhunt/scansnipswift/releases/tag/0.5.9) lets apps
choose a scanner on an iPad USB hub and inspect Wi-Fi discovery results with
`BroadcastBrowser.onReport`. Cancelling an iX1500 Wi-Fi scan in the front-page callback
now stops delivery before the back.

Version 0.5.8 limits the profile description shown on the iX1500 Scan button to 48 characters over Wi-Fi and USB.

Version 0.5.7 fixes overlong iX1500 panel user and tile names over Wi-Fi and USB.
The package removes apostrophes and limits each name to 29 UTF-8 bytes, including collision suffixes.

Version 0.5.6 adds direct Wi-Fi scans from an app on the iX1500. It also adds
[experimental support](#other-models) for the iX110, iX2400 and iX2500 and recognises
more Ricoh USB devices. Before version 1.0, a new minor version can change the API.

## Supported models

The maintainers have tested these models on hardware. The table lists the connections they used.

| Scanner | Wi-Fi | USB | What you can do |
|---|---|---|---|
| iX100 | Mac, iPhone, iPad | Mac, M-series iPad | Scan one side of one sheet at a time. Start from the app or use the scanner button over Wi-Fi. |
| iX500 | Mac, iPhone, iPad | Mac, M-series iPad | Scan both sides of a stack. Start from the app or the scanner. |
| iX1500 | Mac, iPhone, iPad | Mac, M-series iPad | Scan both sides. Start from the app, use the mobile Scan button or select a tile on the touch panel. |

We [started Wi-Fi scans from the app](docs/ROADMAP.md#direct-wi-fi-scans-on-iphone-and-ipad)
on an iPhone XR and an iPad Pro with all three scanners. The iX500 and iX1500 returned
both sides at 300 dpi on both devices.

**iX1500 Wi-Fi.** Load paper and leave the panel idle. Tap **Scan** in the demo app or use
`scansnip ix1500 scan <address> --out scans/` on a Mac. The app registers as a mobile device
for one job. You do not need a profile or a button press. The panel returns to the previous
user when the job ends. We tested this [direct scan](docs/DEVELOPER-GUIDE.md#foreground-scan-action-over-wi-fi)
on a Mac with firmware AB00. You can still use [standby](docs/DEVELOPER-GUIDE.md#scanning-from-the-panel)
to wait for a button press.

**iX1500 USB.** For [one batch from an existing computer tile](docs/BUTTONS.md#one-existing-computer-tile-over-ix1500-usb),
leave `Configuration.panelUser` unset. The tile triggers a scan with the app's settings
and sends the images to the app. The scanner keeps its selected user and profiles.
Setting up a dedicated user and tiles is a separate operation.

**Scanner settings.** The iX500 supports Wi-Fi setup, pairing, network addresses, names and
automatic power-off. The iX100 can rejoin its network and change its name. On the iX1500 you
can read the setup and manage touch panel users. See [scanner settings](docs/DEVELOPER-GUIDE.md#the-scanners-stored-settings).

**Page size.** The iX500 and iX1500 can crop images to the paper. Some settings limit cropping
at 600 dpi. Use 300 dpi for long pages. The iX500 can jam on a long page at 600 dpi over Wi-Fi,
so the package refuses that request. See [cropping limits](docs/DEVELOPER-GUIDE.md#cropping-to-the-paper).

The [roadmap](docs/ROADMAP.md#where-each-path-stands) lists the hardware tests and dates.

## Other models

These models are **experimental and not yet checked on hardware**. We used information from
ScanSnap Home, scanner firmware and related models. A scan can fail or jam. Start with one
spare sheet. Show the user the `untestedWarning` before a scan.

| Scanner | USB on a Mac or M-series iPad | Wi-Fi | Limits |
|---|---|---|---|
| iX2500 | Both sides, 300 or 600 dpi | [HTTPS](docs/PROTOCOL-iX2500-WiFi.md), both sides at 300 dpi | Start from the app. No panel control. Wi-Fi needs a key approved on the panel, which the package cannot request, and possibly a profile. |
| iX2400 | Both sides, 300 or 600 dpi | None | USB only. |
| iX110 | One side, as on the iX100 | Only if it answers with the iX100 protocol (`VENS`) | The USB ID also identifies the Ricoh iX100 family. |
| iX1600 | Both sides | Uses the iX1500 commands | Direct scans and panel use need a hardware test. |
| iX1400 | Both sides | None | USB only. |
| iX1300 | Both sides | Unavailable | Use the feeder. The return slot is unavailable. |
| iX500 EE | Uses the iX500 commands | No separate support | Use USB. |
| S1500, S510, S500 and their M versions | Both sides | None | Raw colour or grey images. |

The package also recognises Ricoh USB IDs for the iX1300, iX1400 and iX1600.
See [how we identified these models](docs/ROADMAP.md#scansnap-home-and-firmware-findings).
The older S models use commands from [holgerkrupp/Scan](https://github.com/holgerkrupp/Scan).
Its author tested the S1500 and S510M. The S1300i, S1300, S1100 and S300 need firmware
that this package cannot supply.

If you test a scanner, please report the model, firmware version, connection and result in a
GitHub issue. Keep serial numbers, addresses, passwords, logs and scans private.

## Packages

| Product | Use it to |
|---|---|
| `ScanSnipScanner` | Find scanners on the network and scan over Wi-Fi. |
| `ScanSnipUSB` | Scan over USB, and change the settings of the scanner. |
| `ScanSnipProtocol` | Make and read the messages of the scanner. It has no network or USB code. |
| `ScanSnipMetadata` | Write scan information into JPEG, PNG, TIFF and PDF files. Optional. |
| `ScanSnipHomeImages` | Get pictures of each model from ScanSnap Home on the Mac. Optional, macOS only. |
| `ScanSnipTesting` | Test your app without a scanner. Simulated Wi-Fi scanners for your test target. |
| `ScanSnipCapture` | Read USB captures. This is a tool for development. Apps do not need it. |

## Requirements

- iOS 16, iPadOS 16 or macOS 13, or a later version.
- Swift 6.
- USB on an iPad requires an M-series chip. Include the [driver extension](Drivers/ScanSnipUSBDriver/README.md)
  in your app. For multiple scanners on a hub, use `DriverKitChannel.attachedScanners(driverBundleID:)`
  and `DriverKitChannel.open(attachment:)`. List the scanners again after reconnecting one.
  On an iPhone, use Wi-Fi.
- A sandboxed Mac app needs the `com.apple.security.device.usb` entitlement for USB.
- No third-party dependencies.

## Install

To use version 0.5.15 and later versions in the 0.5 series, add the package to `Package.swift`.

```swift
dependencies: [
    .package(url: "https://github.com/ryanhunt/scansnipswift.git", .upToNextMinor(from: "0.5.15")),
],
targets: [
    .target(name: "MyApp", dependencies: [.product(name: "ScanSnipScanner", package: "scansnipswift")]),
]
```

Use `.upToNextMinor`. It gets 0.5 versions only: fixes and small additions. An addition can be a new
`ScannerError` case, so put a `default` in a `switch` over the errors. A plain `from:` also gets 0.6,
which can change the API.

## Quick start

### Scan over Wi-Fi with an iX100 or iX500

First, list the scanners. Let the user choose one, and save it.

```swift
import ScanSnipScanner

let found = try await BroadcastBrowser().browse()
let usable = found.filter { $0.isUsable(with: [.vens]) }   // the iX100 and iX500
savedScanner = askTheUser(toChooseFrom: usable).remembered
```

After that, `locateSelected` finds the saved scanner. It never takes a different one. Save a random
client MAC address once with `WiFiScanner.Configuration.randomClientMAC()`, and use it for `savedClientMAC`.

```swift
let scanner = try await ScannerDiscovery.locateSelected(savedScanner)
savedScanner = scanner.remembered   // its address can change
let client = WiFiScanner(transport: NetworkTransport(host: scanner.host), scanner: scanner,
                         configuration: .init(clientMAC: savedClientMAC))
let pages = scanner.model == .iX500
    ? await client.scan(.init(resolution: 300), includeBacks: true)
    : await client.scan()
for try await page in pages {
    save(page)
}
await client.waitUntilIdle()
```

Two errors need the user:

- `selectedScannerNotFound`: the saved scanner did not answer. Ask the user to turn it on or to choose again.
- `selectionUnverified`: the saved record has no MAC address. Version 0.5.13 and earlier did not save one.
  Ask the user to choose again.

On iOS, add `NSLocalNetworkUsageDescription` to `Info.plist`. The iX1500 and iX2500 use
different Wi-Fi clients. See the [setup guide](docs/SETUP.md).

### Scan over USB on a Mac

```swift
import ScanSnipUSB

let channel = try USBChannel.open()
let scanner = USBScanner(channel: channel, configuration: .init(resolution: 300))
for try await page in await scanner.scan() {
    save(page)
}
await channel.close()
```

`USBChannel.open()` works in sandboxed and unsandboxed apps. A sandboxed app needs the
`com.apple.security.device.usb` entitlement. Quit ScanSnap Home before you use USB. It holds the USB connection
while it runs.

For the iX1500, USB on an iPad, the Scan button and the scanner settings, read the
[developer guide](docs/DEVELOPER-GUIDE.md).

## Before you publish your app

1. Ask Apple for the multicast networking entitlement. A broadcast search for scanners needs it. Without it, the
   packages use the remembered address, or they probe each address on the subnet.
2. For USB on an iPad, ask Apple for the DriverKit USB Transport entitlement for vendor IDs `0x04C5` and `0x05CA`. Apple staff
   say that a driver for the vendor ID of another company does not usually need that company's permission. Nobody
   has made this request for these packages yet. If you may need a USB driver on the Mac later, ask for macOS in
   the same request. Read the [research](docs/research/mac-app-sandbox-usb-and-app-review.md) and the
   [plan for a Mac driver](docs/plans/macos-driver-extension.md).
3. Include the text of the [LICENSE](LICENSE) file in your app.

## Documentation

| Document | Contents |
|---|---|
| [Setup guide](docs/SETUP.md) | Choose a connection, build the tool and check a test scan. |
| [iX2500 Wi-Fi](docs/PROTOCOL-iX2500-WiFi.md) | Experimental HTTPS requests, image transfer and limits. |
| [Developer guide](docs/DEVELOPER-GUIDE.md) | How to use the API, change settings and test your app. |
| [Roadmap](docs/ROADMAP.md) | What is tested on hardware, and what is next. |
| [iX500](docs/PROTOCOL-iX500-WiFi.md), [iX100](docs/PROTOCOL-iX100-WiFi.md), [iX1500](docs/PROTOCOL-iX1500-WiFi.md) | The Wi-Fi messages we checked on hardware. |
| [iPad driver](Drivers/ScanSnipUSBDriver/README.md) | How to build, sign and turn on the USB driver extension. |
| [USB captures](docs/CAPTURING-USB.md) | How to record ScanSnap Home on USB, for new findings. |
| [USB in a sandboxed Mac app](docs/research/mac-app-sandbox-usb-and-app-review.md) | What needs approval from Apple, and what App Review is likely to accept. |
| [Plan for a Mac driver](docs/plans/macos-driver-extension.md) | A DriverKit driver on macOS as a third USB path, if Apple restricts IOUSBLib. Not built. |

## Development

```bash
swift build && swift test
```

The tests do not need a scanner. To test with a real scanner, use the `scansnip` tool in `Tools/scansnip`. The demo
app is in `Examples/ScanSnipDemo`. The [developer guide](docs/DEVELOPER-GUIDE.md#development) tells you how to use
them.

## Credits and licence

The licence is MIT. Read [LICENSE](LICENSE). The packages contain no GPL or LGPL code, so closed-source apps can use
them.

The following projects use the MIT licence. We used their work in these packages.

- [holgerkrupp/Scan](https://github.com/holgerkrupp/Scan) by Holger Krupp. The Wi-Fi code in `ScanSnipProtocol`
  comes from its `VENSProtocol.swift`.
- [elte0/scansnack](https://github.com/elte0/scansnack) by elte0. It found the iX500 and iX1500 network
  protocols. [docs/PROTOCOL-iX500-WiFi.md](docs/PROTOCOL-iX500-WiFi.md) is a copy of its notes.
- [thomergil/open-scansnap](https://github.com/thomergil/open-scansnap) by Thomer Gil. Its notes on host IDs,
  sessions, pairing and Wi-Fi setup over USB are in the protocol notes.
- [phastphotoswift](https://github.com/ryanhunt/phastphotoswift) by the maintainer. The iPad USB driver comes from
  it.

This project has no connection with PFU, Fujitsu or Ricoh. ScanSnap is a trademark of PFU Limited.
