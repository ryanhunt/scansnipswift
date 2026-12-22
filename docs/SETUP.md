# Set up a ScanSnap and make a test scan

Use this guide to test one scanner from a Mac. You need Swift 6 and macOS 13 or later.
For an iPhone or iPad, see [Use the demo app](#use-the-demo-app).

## 1. Choose a connection

The maintainers have tested the iX100, iX500 and iX1500 on hardware.
All other models in this table are experimental and **not yet checked on hardware**.

| Scanner | Wi-Fi command | USB on a Mac or M-series iPad |
|---|---|---|
| iX100, iX500 | `scan` | Yes |
| iX1500 | `ix1500 scan` | Yes |
| iX110 | `scan` if the scanner answers with the iX100 protocol | Experimental |
| iX1600 | `ix1500 scan` | Experimental |
| iX2500 | `ix2500 scan` | Experimental |
| iX2400, iX1400, iX500 EE | None | Experimental |
| iX1300 | None | Experimental, feeder only |
| S1500, S510, S500 and their M versions | None | Experimental |

Start with one spare sheet. Make a different mark on each side. This helps you check the
order of the images. Some scanners skip blank pages. An untested scanner can jam or feed
the paper incorrectly.

## 2. Build the test tool

Open Terminal in the root of this repository. Run these commands in the same window.

```sh
swift build --package-path Tools/scansnip
scanner=Tools/scansnip/.build/debug/scansnip
"$scanner" --help
```

Choose **one** of the next two sections. The examples save images in the local `scans/` folder.
Git ignores this folder.

## 3a. Scan over Wi-Fi

1. Connect the scanner and the Mac to the same local network. Wake the scanner.
2. Quit ScanSnap Home. Close any other app that is using the scanner.
3. Run `"$scanner" discover`. Allow local network access if the Mac asks.
4. Check the model and address. Replace `192.0.2.20` below with the address of your scanner.
5. Load the test sheet. Run only the command for your model.

| Scanner | Command |
|---|---|
| iX100, iX500 or experimental iX110 | `"$scanner" scan 192.0.2.20 --out scans/` |
| iX1500 or experimental iX1600 | `"$scanner" ix1500 scan 192.0.2.20 --out scans/` |
| Experimental iX2500 | `"$scanner" ix2500 scan 192.0.2.20 --out scans/` |

Each scan makes a new folder in `scans/`, such as `scan-20261222-221500`. The tool prints the path of each page.

**iX1500.** Leave the touch panel idle. The app registers as a mobile device for one job.
It starts the scan immediately. You do not need a profile or a button press. The panel
returns to its previous user after the job. To wait for a button press instead, see
[Scanning from the panel](DEVELOPER-GUIDE.md#scanning-from-the-panel).

**iX2500.** The tool requests both sides in colour at 300 dpi over HTTPS. If the scanner
requires a device code, type it at the private prompt. If you have an existing profile,
you can add `--profile <uuid>`. We do not yet know if the scanner accepts a job without one.
The tool checks the certificate using the system trust settings. If you have independently
verified the scanner's own certificate, you can supply that exact file with
`--certificate <scanner.der>`. See [iX2500 setup and limits](DEVELOPER-GUIDE.md#experimental-ix2500-wi-fi).

## 3b. Scan over USB on a Mac

1. Quit ScanSnap Home. Its helper can keep the USB connection open.
2. Connect the scanner directly to the Mac with a USB data cable. Wake the scanner.
3. Run `"$scanner" usb`. Check that the listed model matches your scanner.
4. Load the test sheet. Replace `ix2400` below with the model you want to use.

```sh
"$scanner" usb scan --model ix2400 --resolution 300 --out scans/
```

If two scanners have the same model number, add `--location` and the location the tool lists.
The iX2400 and iX2500 use 300 or 600 dpi. Requests for 150 or 200 dpi use 300 dpi.
Start an iX2500 USB scan from the app. The package cannot control its panel.

## 4. Check the result

Open `scans/` in Finder. Check the marks, page order and edges. The iX100 and iX110 scan one
side only. For a two-sided scan, the back has `-back` in its file name. Wait for the tool to
finish before you start another scan. To stop a scan, press Control-C and wait for cleanup.

If discovery fails, try `"$scanner" discover 192.0.2.20` with the scanner's address.
If the scanner is busy, close the other client and wait for the panel to return to idle.
If the test fails, report the model, firmware version, connection, command name and error.
Keep addresses, serial numbers, credentials, raw logs, captures and scanned pages private.

## Use the demo app

Follow the [demo build instructions](DEVELOPER-GUIDE.md#development). For an iX1500 on
Wi-Fi, load paper and tap **Scan** in the app. To wait for a press on the scanner, tap
**Scan with the scanner's button**. Keep USB disconnected for the temporary mobile screen.
The iX2500 Wi-Fi test requires the Mac tool or the Swift API.

For USB, use the `ScanSnipDemoUSB` target on an M-series iPad. Follow the
[iPad driver guide](../Drivers/ScanSnipUSBDriver/README.md) to sign the driver and turn it on.
Connect one scanner at a time. Use Wi-Fi on an iPhone.

## Test a button in your app

Check [the exact model and transport](BUTTONS.md) first. For a short press on an
iX500 USB scanner, call `USBScanner.standby(scanOnButton: true, oneBatch: true)`.
On iX1500 USB, choose an existing local computer tile from `readPanel()` and call
`standbyOnExistingTile(_:)`. Only the dedicated saved-user workflow needs panel setup.

Wait for `.standingBy`, load three marked sheets and press Scan once. At 300 dpi colour
duplex with blank removal off, expect six images, front then back for each sheet.
Check the batch error and consume the stream through completion. Await `waitUntilIdle()`
before closing the USB channel or reusing the scanner.
