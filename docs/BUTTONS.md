# Choosing a scan action

Use `ScanSnipProtocol` and `ScanSnipScanner` for Wi-Fi. Only the USB path needs
`ScanSnipUSB` and, on an M-series iPad, the embedded DriverKit extension.
The existing package deployment targets are unchanged.

```swift
import ScanSnipProtocol

let actions = ScanSnapModel.iX1500.buttonCapabilities(over: .ssnr)
switch actions.temporaryMobileScreen {
case .verified: print("Available")
case .experimental: print("Offer a hardware trial")
case .unsupported: print("Unavailable on this connection")
}
```

`ScanSnapModel.buttonCapabilities(over:)` takes a `ScanSnapModel.ScanTransport` and
returns `ScanSnapModel.ButtonCapabilities`. Each field is a `ScanSnapModel.ScanSupport`.
A verified action has previous hardware evidence on that model and transport on at
least one platform. Experimental actions have an implementation awaiting a hardware check.
Unsupported means the package has no such action. Every unlisted combination is unsupported.
Check the exact model before using a family client. Show `untestedWarning` before an experimental model feeds.

| Model | Transport | directScan | physicalButton | temporaryMobileScreen | savedPanelUser | existingPanelTile |
|---|---|---|---|---|---|---|
| iX100, iX500 | .vens | verified | verified | unsupported | unsupported | unsupported |
| iX110 | .vens | experimental | experimental | unsupported | unsupported | unsupported |
| iX1500 | .ssnr | verified | unsupported | verified | verified | unsupported |
| iX1600 | .ssnr | experimental | unsupported | experimental | experimental | unsupported |
| iX2500 | .ix2500HTTPS | experimental | unsupported | unsupported | unsupported | unsupported |
| iX100 | .usb | verified | experimental | unsupported | unsupported | unsupported |
| iX500 | .usb | verified | verified | unsupported | unsupported | unsupported |
| iX1500 | .usb | verified | unsupported | unsupported | verified | verified |
| iX1600 | .usb | experimental | unsupported | unsupported | experimental | unsupported |
| iX2500 | .usb | experimental | unsupported | unsupported | unsupported | unsupported |
| iX110, iX1300 feeder, iX1400, iX2400, iX500 EE, S1500, S510, S500 and their M variants | .usb | experimental | experimental | unsupported | unsupported | unsupported |

**iX1600 over Wi-Fi.** Another project saw no UDP notice when Scan was pressed on its panel. On this model
`IX1500Scanner.standby` also takes a press from the hardware status it polls. A press made before standby starts feeds
nothing. Not yet checked on hardware. See
[the public notes](ROADMAP.md#public-wi-fi-notes-for-other-models).

## Running one batch

- VENS uses `WiFiScanner.standby(scanOnButton:onHold:noticePort:oneBatch:)`.
  Supply an `.iX100` job for iX100 or provisional iX110, or an `.iX500` job for iX500.
  Use `noticePort: 0` for an available port. A fresh targeted discovery must match the
  selected address, model and MAC. A reported USB, paired or mobile holder prevents registration.
- For ssNR, set `IX1500Scanner.Configuration.mode = .scanButton` with an identity and empty
  profiles. `scan(onPage:)` starts immediately. `standby(onHold:oneBatch:)` waits for a tap on
  **Scan to the mobile device**. Both require an idle panel and confirm mobile mode.
  No saved user or JSON profile calls are needed. For saved tiles, explicitly provision a
  user with `addUser()` and use `.panelUser` with the retained identity. Use distinct host
  ports for simultaneous listeners. Custom transports must supply the peer's `remoteIPv4`.
- On USB open only `DriverKitChannel.open(attachment:)` for the chosen attachment and pass
  that channel to `USBScanner(channel:configuration:)`. Use `scan()` directly or
  `standby(scanOnButton:oneBatch:)` for a physical button. On iX1500, use
  [one existing tile](#one-existing-computer-tile-over-ix1500-usb) or configure
  `Configuration.panelUser` for dedicated saved-user standby. Adding a user with
  `addPanelUser()` is a separate setup action requiring consent. Saved-user standby can change the panel and write tiles.
- For [iX2500 HTTPS](PROTOCOL-iX2500-WiFi.md) use `IX2500Scanner.scan(connector:deviceCode:profile:onPage:)`
  for 300 dpi colour duplex. A discovery packet tagged ssNR does not establish ssNR panel support.
  The connector UUID identifies the app installation. The iX2400 has no Wi-Fi client.

Set `oneBatch: true` to stop inside the producer after the first accepted scan attempt,
including a failed attempt. The default continues listening. A foreign tile does not use the
batch. Consume the stream through completion, handle `.scanStarted`, `.page` and
`.scanEnded(error)`, and catch stream errors. Use `stopAfterCurrentSheet()` for graceful Stop.
After cancellation or early exit await `waitUntilIdle()` before reuse. Close the caller-owned
USB channel after cleanup. One batch can contain multiple sheets. An early USB stop may eject
remaining sheets. Release is best effort after a disconnect. Discovery and registration are
separate operations, so another host can race the check. UDP source filtering is by address.

## One existing computer tile over iX1500 USB

Available in 0.5.11. It leaves the normal computer screen visible. The selected
computer must already have a tile. The iPad needs no saved identity. Offer this as a separate
choice and tell the user which app will receive the images. The tile acts as a trigger only.
The app uses its own settings and does not run the desktop workflow. Use a local computer tile
only. Cloud destinations have no hardware evidence.

Open the chosen attachment, leave `Configuration.panelUser` nil and let the user choose a
specific tile from `try await scanner.readPanel().profiles.profiles`. Pass that `SSNR.Profile`
to the same scanner. For example, with `chosenTile` from that selection and an app event handler:

```swift
for try await event in await scanner.standbyOnExistingTile(chosenTile) {
    try await handle(event)
}
```

Wait for `.standingBy`, load paper and tap Scan once. The client checks the selected computer,
the tile and its owner, panel state and paper before feeding. A hold, mismatched tile or changed
selection ends the wait with an error. A short tap starts at most one batch. Consume through
stream completion for release, then close the channel. After early exit await `waitUntilIdle()`
first. No user announcement, profile write or selection change is part of this path. Neither
`standby()` nor Wi-Fi automatically switches to it.

## Evidence and open hardware checks

An iX500 Wi-Fi test with the 0.5.10 development build reported success with only two
images from three sheets. The [0.5.11 fix and hardware retry](ROADMAP.md#one-batch-ix500-wi-fi-standby-on-iphone)
returned six images. Check the expected side count before discarding originals.

On [iX500 USB with an M1 iPad Pro](ROADMAP.md#one-batch-ix500-usb-standby-on-ipad),
one short physical press produced three duplex sheets and six JPEGs at 300 dpi.
The app released the scanner and immediately reacquired the same DriverKit
attachment for a listen-only status check, then closed it again.

[Prior runs](ROADMAP.md) include direct scans on Mac and iPad for all three checked models,
VENS presses on iX100 and iX500, iX500 USB press and hold on Mac, iX1500 mobile standby on
iPhone and Mac, saved Wi-Fi tiles on Mac and saved USB tiles on Mac and M1 iPad Pro.
On 2026-12-21 an iPhone 15 Pro Max completed [one-batch iX1500 Wi-Fi standby](ROADMAP.md#one-batch-ix1500-wi-fi-standby-on-iphone)
with three duplex sheets and unchanged panel selection and users. The busy scanner did
not answer discovery, so the standby registration guard remains tested with doubles.

On iX1500 AB00, ordinary USB polling missed the tap. The [USB ready sequence](PROTOCOL-iX1500-WiFi.md#existing-computer-tile-over-usb-2026-12-21)
enabled Scan on an existing tile. [On an M1 iPad Pro](ROADMAP.md#ix1500-usb-without-a-saved-panel-identity-on-ipad)
`standbyOnExistingTile(_:)` received three duplex sheets. The USB display counted 1, 2, 3
and restarted at 1 on the next direct scan. The package now restarts the displayed count
automatically for iX1500 USB batches. Tests with doubles cover busy, duplicate input,
Stop, unplug, cancellation and reuse. Hardware checks remain for these
cases, two simultaneous attachments and a panel with no existing computer. No USB equivalent
of the Wi-Fi mobile reservation has been identified. A cable can even prevent Wi-Fi mobile
mode. The package reports `temporaryMobileScreen` as unsupported on USB. This leaves the
firmware question open.

For a remembered scanner, the iX100, iX500 and iX1500 returned distinct Wi-Fi MACs on the
iPad hub. Match `DriverKitChannel.Attachment.readWiFiMACAddress()` privately against
`VENS.Announcement.hasMACAddress(_:)`. No persistent identifier has been verified here
for a ScanSnap without a Wi-Fi MAC. Require a new selection in that case. Product IDs
identify models and registry IDs expire on disconnect. Never reopen the first available
scanner after unplug.
