# scansnipswift

Swift packages for Fujitsu/Ricoh **ScanSnap** document scanners. Use them in iOS, iPadOS and macOS apps.

The packages have no user interface. Your app supplies the interface.

## What the packages do

- Find a scanner on the local network.
- Scan pages over Wi-Fi or over USB.
- Read the firmware version and the page count of the scanner.
- Start a scan when a person pushes the Scan button on the scanner.
- Read and change the settings of the scanner: Wi-Fi network, IP address, name, pairing and automatic power-off.
- Write scan information into the page files (optional).

## Status

This is version 0.5. Until version 1.0, a minor version (for example 0.6) can change the API.

The maintainer tests with three scanners: the **iX500**, the **iX100** and the **iX1500**. The packages also
include experimental paths for other models based on public information, ScanSnap Home and firmware.
These paths are not yet checked on hardware. See
[Other models](#other-models).

## Supported models

| Model | Wi-Fi | USB on a Mac | USB on an iPad | Scan button | Scanner settings |
|---|---|---|---|---|---|
| iX500 | Mac, iPhone, iPad | Yes | Yes | Wi-Fi and USB | Wi-Fi network, IP address, name, pairing, power-off |
| iX100 | Mac, iPhone, iPad | Yes | Yes | Wi-Fi | Read; join the network again; name |
| iX1500 | Mac, iPhone | Yes | Yes | Wi-Fi and USB, from the touch panel | Read only; touch-panel users |

On the iX1500 an app can [start a Wi-Fi scan directly](docs/DEVELOPER-GUIDE.md#foreground-scan-action-over-wi-fi)
without a profile or button press. Load paper and tap **Scan** in the demo, or run
`scansnip ix1500 scan <address> --out scans/`. The client temporarily takes the idle panel as a mobile
device and releases it after the job. The separate standby action waits for a press on the scanner,
either on a user's tile or on a single mobile Scan button.

The iX500 and the iX1500 crop each side to the paper on the scanner, so pages arrive without the grey backing.
`cropsToPaper` is on by default. The iX500 crops over Wi-Fi and over USB. Over Wi-Fi it crops at the automatic page
size at every resolution, and a long page below 600 dpi. A long page at 600 dpi jams the iX500, so the packages
refuse it. A Scan-button hold at 600 dpi scans a long page at 300 dpi.

The [roadmap](docs/ROADMAP.md#where-each-path-stands) shows each path that is tested on hardware, and the date of
the test.

## Other models

These models are **not yet checked on hardware**. A scan can fail, jam or feed incorrectly.
Start with a single disposable sheet.

| Model | Operated as | Wi-Fi | USB on a Mac and an iPad |
|---|---|---|---|
| iX2500 | Extended duplex JPEG | [Experimental HTTPS scanning](docs/PROTOCOL-iX2500-WiFi.md) | Yes, start from the app |
| iX2400 | Extended duplex JPEG | No | Yes |
| iX110 (provisional identification) | iX100 | Experimental, with a VENS reply | Yes |
| iX1600 | iX1500 | Yes | Yes |
| iX1400 | iX1500 | No | Yes |
| iX1300 | iX500 | No (protocol unknown) | Yes, feeder only |
| iX500 EE | iX500 | No | Yes |
| S1500, S510, S500 | S1500 (from Scan, see below) | No | Yes |

The S1500, S510 and S500 use the S1500 commands of [holgerkrupp/Scan](https://github.com/holgerkrupp/Scan). Its
author tested them on an S1500 and an S510M. They give raw colour or grey, not JPEG.

For these models:

- The packages give a warning before the first scan (`untestedWarning`, `USBScanner.Progress.untestedModel`).
  Show it to the user.
- The packages do not change the settings of the scanner.

The iX2500 and iX2400 use extended USB windows at 300 or 600 dpi. For iX2500 Wi-Fi, use
[`IX2500Scanner`](docs/DEVELOPER-GUIDE.md#experimental-ix2500-wi-fi) or
`scansnip ix2500 scan <address> --out <dir>`. This requests 300 dpi colour duplex JPEG from the app.
The iX2500 panel is unavailable.
The iX110 entry covers Ricoh's iX100 family (`05CA:03C8`). The USB ID alone cannot confirm the marketing name.
The iX1300, iX1400 and iX1600 also match their Ricoh USB IDs.
See [what ScanSnap Home and the iX2500 firmware tell us](docs/ROADMAP.md#scansnap-home-and-firmware-findings).
The S1300i, S1300, S1100 and S300 need firmware from PFU, which the packages cannot supply.

If you own one of these models, please report what works in a GitHub issue. Do not include the serial number of the
scanner.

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
- For USB on an iPad: an iPad with an M-series chip. Your app must include the driver extension in
  [Drivers/ScanSnipUSBDriver](Drivers/ScanSnipUSBDriver/README.md). Connect one scanner at a time: with two
  scanners on a hub, the app opens the first one that the driver lists. USB on an iPhone is not possible.
- For USB in a sandboxed Mac app: the `com.apple.security.device.usb` entitlement. Apple does not have to approve
  it.
- No third-party dependencies.

## Install

Add the package to `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/ryanhunt/scansnipswift.git", .upToNextMinor(from: "0.5.1")),
],
targets: [
    .target(name: "MyApp", dependencies: [.product(name: "ScanSnipScanner", package: "scansnipswift")]),
]
```

Use `.upToNextMinor`. It gets 0.5 fixes only. A plain `from:` also gets 0.6, which can change the API.

## Quick start

### Scan over Wi-Fi (iX500 or iX100)

```swift
import ScanSnipScanner

let scanner = try await ScannerDiscovery.locate(remembered: savedScanner)
savedScanner = scanner.remembered
let client = WiFiScanner(transport: NetworkTransport(host: scanner.host), scanner: scanner,
                         configuration: .init(clientMAC: savedClientMAC))
for try await page in await client.scan(.init(colorMode: .automatic)) {
    save(page)
}
await client.waitUntilIdle()
```

On iOS, add `NSLocalNetworkUsageDescription` to `Info.plist`.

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
| [Developer guide](docs/DEVELOPER-GUIDE.md) | The full API, the behaviour of each model, the client settings, the stored settings of the scanner, and the tests. Written for developers and AI coding agents. |
| [Roadmap](docs/ROADMAP.md) | What is tested on hardware, and what is next. |
| Protocol notes: [iX500](docs/PROTOCOL-iX500-WiFi.md), [iX100](docs/PROTOCOL-iX100-WiFi.md), [iX1500](docs/PROTOCOL-iX1500-WiFi.md) | The messages of each scanner, as found on hardware. |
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

The packages use work from these MIT-licensed projects:

- [holgerkrupp/Scan](https://github.com/holgerkrupp/Scan) by Holger Krupp. The Wi-Fi code in `ScanSnipProtocol`
  comes from its `VENSProtocol.swift`.
- [elte0/scansnack](https://github.com/elte0/scansnack) by elte0. It found the iX500 and iX1500 network
  protocols. [docs/PROTOCOL-iX500-WiFi.md](docs/PROTOCOL-iX500-WiFi.md) is a copy of its notes.
- [thomergil/open-scansnap](https://github.com/thomergil/open-scansnap) by Thomer Gil. Its notes on host IDs,
  sessions, pairing and Wi-Fi setup over USB are in the protocol notes.
- [phastphotoswift](https://github.com/ryanhunt/phastphotoswift) by the maintainer. The iPad USB driver comes from
  it.

This project has no connection with PFU, Fujitsu or Ricoh. ScanSnap is a trademark of PFU Limited.
