# ScanSnip USB driver (iPadOS)

A DriverKit driver extension that lets an iPad app use a ScanSnap over USB. iPadOS has no USB API for apps:
the app ships this driver, the user turns it on in Settings, and `DriverKitChannel` (in `ScanSnipUSB`) talks to
it. `USBScanner` runs on that channel unchanged.

> **Status: works on one iPad.** On an iPad Pro 12.9-inch (5th generation, M1) with iPadOS 27.2.1, with the
> iX100 on the iPad's USB-C port through a USB-C to micro-B cable (2026-11-29):
> - the driver loaded and matched the iX100;
> - the demo app connected, and INQUIRY, the limits page and the hardware status took 74 ms;
> - a colour page at 150 dpi (1274 × 638, 2.4 MB in 256 KiB reads) scanned, with ScanSnap Cloud's wait ended
>   before and restarted after;
> - so did a grey page (the scanner's own grey: 1274 × 635, 809 KB, a third of colour) and a black-and-white page
>   (made from grey on the device: 1 bit per pixel, 102 KB). A thin ballpoint line came through broken in places at
>   the default threshold (128), as the same conversion does on a Mac.
>
> - colour at 300 dpi (2550 × 1271, 9.7 MB) and 600 dpi (5100 × 2529, 38.7 MB in 7.8 s, about 5 MB/s), and three
>   sheets in one job at 150 dpi (2026-11-29, after the FastFoto driver had been on the iPad; ours replaced it with a
>   higher `CFBundleVersion`).
>
> **Seen on the iPad, not explained:** that afternoon the iX100 often dropped off USB by itself and came back seconds
> later (a new driver instance, a new registry entry ID; the old driver process sometimes stayed), while polling for a
> sheet, just after ScanSnap Cloud's wait ended, or as a read began. Its battery read 99%; reseating the cable did not
> stop it. The transfer in flight fails with `0xE00002ED` (not responding) or `0xE00002D8` (not ready), or a call on a
> connection opened just before with `0x10000003` (`MACH_SEND_INVALID_DEST`); `DriverKitChannel` reports all three as
> "dropped off USB", and the next scan works. Earlier the same day four scans in a row had no drop-off.
>
> **An app killed mid-scan** (SIGKILL while reading a 600 dpi page) left the scanner holding the rest of the page: the
> next session's first read overran (`0xE00002E8`) and every write after it timed out, until the scanner dropped off
> USB and came back. `DriverKitChannel` now reads and drops anything pending, in 1 MiB reads, before its first command
> (`bytesDroppedAtStart`; it costs one 0.3 s read on a scanner with nothing pending). Confirmed later the same day:
> after a kill as the read began, the next session dropped 13 bytes (a status packet); after a kill 3 s into a 600 dpi
> page, it dropped 260,113 bytes. Both times info answered at once, and a scan after each worked (after the second,
> once the scanner had dropped off USB and come back, which it also does unprovoked).
>
> **The iX500** (2026-11-30, same iPad, driver version 31): the driver matched it, info answered
> (INQUIRY, limits and hardware status in 852 ms), and a slip scanned both sides at 150 dpi (two 1304 × 712 JPEGs,
> 1.3 MB, in 2.6 s), upright, with the job ended cleanly once the feeder was empty. At 300 dpi a slip came as two
> 2608 × 1432 JPEGs (7.4 MB, read in 2 s), exactly twice the 150 dpi size.
>
> **Not yet checked on hardware:** deliberately unplugging mid-scan, a device reset, the iX500 at 200 or 600 dpi or
> with several sheets, and macOS (it builds there,
> but `IOUSBHostChannel` needs no driver).

## Where it works

- **iPads with an M-series chip** (iPad Pro M1 and later, iPad Air M1 and later), iPadOS 16 or later.
- **Not iPhone**, USB-C or not: Apple does not support DriverKit there. Checked on iOS 27.2.1 (2026-11-30): the demo built for iPhone signs and installs, but iOS offers no Settings > General > Drivers entry. Use Wi-Fi (`WiFiScanner`).
- **Not iPads with an A-series chip.**

## What it does

The driver matches USB interface 0. Each vendor and product ID pair has an entry in
`Info.plist`. The table shows the IDs in hexadecimal. We tested USB scans on an M-series
iPad with the iX100, iX500 and iX1500. We also tested the iX1500 touch panel.

| Vendor ID | Scanner and product ID | Test status |
|---|---|---|
| Fujitsu `04C5` | iX100 `13F4`, iX500 `132B`, iX1500 `159F` | Tested on iPad |
| Fujitsu `04C5` | iX500 EE `13F3`, iX1300 `162C`, iX1400 `1630`, iX1600 `1632` | Experimental |
| Fujitsu `04C5` | S1500/S1500M `11A2`, S500 `10FE`, S500M `1135`, S510 `1155`, S510M `116F` | Experimental |
| Ricoh `05CA` | iX110 (iX100 family) `03C8`, iX1300 `03C9`, iX1400 `03CA`, iX1600 `03CB` | Experimental |
| Ricoh `05CA` | iX2400 `03E3`, iX2500 `031A` | Experimental |

The experimental models are **not yet checked on hardware**. The IDs come from SANE's list
and ScanSnap Home 4.2.0. We assume interface 0 in configuration 1 for these models.
See the [setup guide](../../docs/SETUP.md) for the limits of each scanner.

The driver opens the interface and takes the first bulk OUT and IN pipes it finds
(`0x02` and `0x81` on the iX100). It clears any halt on these pipes. The app connects
through `ScanSnipUSBUserClient`. The following calls are defined in
`Sources/CScanSnipDriverKit/include/ScanSnipUSBDriverProtocol.h`.

| Selector | In | Out |
|---|---|---|
| write | timeout (ms); the bytes | |
| read | max length, timeout (ms) | byte count; the bytes |
| reset | | (the driver is torn down and started again) |

Transfers are at most 1 MiB. One app connection at a time: a second gets "in use". When an app closes its
connection, or quits, mid-transfer, the driver aborts that transfer, and accepts a new connection only once it
has finished. All SCSI logic stays in Swift: the driver only moves bytes, and `DriverKitChannel` wraps each
command in the same 31-byte block and reads the same 13-byte status as `IOUSBHostChannel` (`BulkCommand`).

Two things the iPad needs, learned on the driver this one is adapted from (both crashed the driver with SIGBUS,
and the app saw `0xFFFFFECC`, `MIG_SERVER_DIED`):
- the buffer the driver copies a write into is `kIOMemoryDirectionInOut`: an `Out` buffer is mapped read-only;
- reads over 4096 bytes are handed to the USB controller as the app's own memory descriptor: the driver's mapping
  of it is read-only.

The driver is adapted from [phastphotoswift](https://github.com/ryanhunt/phastphotoswift)'s
`Drivers/PhastPhotoUSBDriver` (MIT, f3f95d9).

## Adding it to an app

1. **Add a DriverKit target** with `ScanSnipUSBDriver/*.iig`, `*.cpp`, `Info.plist` and
   `ScanSnipUSBDriver.entitlements` from this folder. Set:
   - **Header Search Paths:** the package's `Sources/CScanSnipDriverKit/include`;
   - **Other Linker Flags:** `-framework USBDriverKit` (otherwise `CopyPipe` and friends are undefined);
   - **DriverKit Deployment Target:** 22.0, which is iPadOS 16;
   - **`SCANSNIP_DRIVER_VERSION`:** the driver's `CFBundleVersion`, a plain whole number. Raise it to replace a
     driver already running on the iPad. A build number like `3433099.287482533` stops a driver loading, so keep
     Xcode's App Store export from rewriting it (`manageAppVersionAndBuildNumber` false).

   `Examples/ScanSnipDemo/project.yml` (XcodeGen) has these settings; the driver alone builds unsigned with

   ```bash
   xcodebuild -project Examples/ScanSnipDemo/ScanSnipDemo.xcodeproj -target ScanSnipUSBDriver -sdk driverkit build CODE_SIGNING_ALLOWED=NO
   ```
2. **Embed it in the app.** Make the app depend on the driver target and embed it (it lands in
   `YourApp.app/SystemExtensions/`).
3. **Bundle identifier.** `<app bundle ID>.Driver` is where `DriverKitChannel.open()` looks by default; pass
   `driverBundleID:` for another.
4. **Entitlements.**
   - **Driver:** `com.apple.developer.driverkit`, and `com.apple.developer.driverkit.transport.usb` with `idVendor`
     1221 and 1482 in `ScanSnipUSBDriver.entitlements`.
   - **App:** `com.apple.developer.driverkit.communicates-with-drivers`. The app and the driver must be signed by
     the same team.
5. **Settings bundle.** Add one to the app (`Settings.bundle` here). iPadOS shows the app's Drivers switch under
   Settings > *App name* only when the app has one.
6. **Tell the user** to turn the driver on (Settings > General > Drivers). Until then the driver does not run and
   `DriverKitChannel.isScannerConnected()` is false, exactly as with no scanner plugged in; the error message
   (`DriverKitChannel.notConnectedMessage`) names both causes.

**Signing.** A paid team is needed: a Personal Team cannot sign DriverKit, and "Sign to Run Locally" does not work
for drivers. Development profiles allow any USB vendor ID. The first build must be in Xcode's GUI, which creates the
DriverKit profiles; after that `xcodebuild -allowProvisioningUpdates` works. TestFlight and the App Store need
Apple's DriverKit USB Transport grant for vendor IDs `0x04C5` (Fujitsu/PFU) and `0x05CA` (Ricoh). Apple staff wrote in Aug 2026 that a
driver for another company's vendor ID does not normally need that company's authorisation; no request has been made
for this driver yet (docs/research/mac-app-sandbox-usb-and-app-review.md). Ask for macOS in the same request if the
driver may ship on the Mac (docs/plans/macos-driver-extension.md).

## Trying it with the demo app

1. In `Examples/ScanSnipDemo/Config/Local.xcconfig` (git-ignored), set `DEVELOPMENT_TEAM` (paid) and
   `SCANSNIP_DEMO_USB_BUNDLE_ID`.
2. `cd Examples/ScanSnipDemo && xcodegen generate`, open the project, choose the `ScanSnipDemoUSB` scheme and the
   iPad, and build once in Xcode.
3. Install and run:

   ```bash
   xcrun devicectl device install app --device <udid> <DerivedData>/Build/Products/Debug-iphoneos/ScanSnipDemoUSB.app
   ```

   ```bash
   xcrun devicectl device process launch --device <udid> --terminate-existing <bundle id> -- -autoUSB info
   ```

   `-autoUSB scan` starts a scan instead; add `-usbColor gray` or `-usbColor bw`, and `-usbResolution 300`. The log is `Documents/scansnip-log.txt` (`devicectl device copy from
   --domain-type appDataContainer`), and pages are saved there as PNG.
4. Turn the driver on, plug the scanner into the iPad and wake it. (A hub with power passthrough keeps the iPad
   charged; the iPad's battery ran flat during long USB sessions with the FastFoto driver.) `xcrun devicectl device info processes` lists
   `ScanSnipUSBDriver` while it runs; the process exists only while a scanner is attached.
