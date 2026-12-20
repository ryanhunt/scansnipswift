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

| Model | Transport | directScan | physicalButton | temporaryMobileScreen | savedPanelUser |
|---|---|---|---|---|---|
| iX100, iX500 | .vens | verified | verified | unsupported | unsupported |
| iX110 | .vens | experimental | experimental | unsupported | unsupported |
| iX1500 | .ssnr | verified | unsupported | verified | verified |
| iX1600 | .ssnr | experimental | unsupported | experimental | experimental |
| iX2500 | .ix2500HTTPS | experimental | unsupported | unsupported | unsupported |
| iX100 | .usb | verified | experimental | unsupported | unsupported |
| iX500 | .usb | verified | verified | unsupported | unsupported |
| iX1500 | .usb | verified | unsupported | unsupported | verified |
| iX1600 | .usb | experimental | unsupported | unsupported | experimental |
| iX2500 | .usb | experimental | unsupported | unsupported | unsupported |
| iX110, iX1300 feeder, iX1400, iX2400, iX500 EE, S1500, S510, S500 and their M variants | .usb | experimental | experimental | unsupported | unsupported |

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
  `standby(scanOnButton:oneBatch:)` with scanning enabled. A saved tile requires an
  existing user in `Configuration.panelUser`. Adding it with `addPanelUser()` is a separate
  setup action requiring consent. Saved-user standby can change the panel and write tiles.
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

## Evidence and open hardware checks

[Prior runs](ROADMAP.md) include direct scans on Mac and iPad for all three checked models,
VENS presses on iX100 and iX500, iX500 USB press and hold on Mac, iX1500 mobile standby on
iPhone and Mac, saved Wi-Fi tiles on Mac and saved USB tiles on Mac and M1 iPad Pro.
The new ownership and one-batch behaviour was tested with doubles only.

On iX1500 AB00, ordinary USB polling did not deliver a tap without a panel user.
[USB captures](PROTOCOL-iX1500-WiFi.md#over-usb-scansnap-home-for-windows) show
`SETUP PROF INFO` with `0x0700` and an announcement for a saved host. They establish no
USB equivalent of the Wi-Fi mode-1 reservation. A cable can even prevent Wi-Fi mobile
mode. This does not prove a firmware requirement. Do not substitute a saved user or send
guessed writes. A future M-series iPad trial needs an identified temporary USB request,
the chosen attachment only, and a comparison of users, selection and tiles before and after.
Check a second attached scanner stays idle, one tap delivers a duplex batch, another tap
cannot feed after release, and Stop, cancellation and unplug allow clean reacquisition.

For a remembered scanner, the iX100, iX500 and iX1500 returned distinct Wi-Fi MACs on the
iPad hub. Match `DriverKitChannel.Attachment.readWiFiMACAddress()` privately against
`VENS.Announcement.hasMACAddress(_:)`. No persistent identifier has been verified here
for a ScanSnap without a Wi-Fi MAC. Require a new selection in that case. Product IDs
identify models and registry IDs expire on disconnect. Never reopen the first available
scanner after unplug.
