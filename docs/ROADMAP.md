# Roadmap

Scope: the ScanSnap **iX500**, **iX100** and **iX1500**, the models the maintainer can test. Apps own the UI, storage,
OCR and PDF assembly; this package supplies what talks to the scanner and what turns its output into pages.

**[HW]** marks work that needs a real scanner. Dates are when something was checked on hardware.

## Where each path stands

| | iX500 | iX100 | iX1500 |
|---|---|---|---|
| Wi-Fi, Mac | both sides at 150 and 300 dpi (2026-11-30, 12-01) | automatic, colour, grey, black and white; pages larger than one read (2026-11-27) | [app-initiated mobile scan](PROTOCOL-iX1500-WiFi.md#app-initiated-mobile-scan-without-a-profile) with no profile or press, both sides at 300 dpi (2026-12-16), and from its own panel tile (2026-12-06); discovery, firmware, page counts and the chosen panel user, unregistered (2026-12-06); black and white made and cropped on the scanner, both sides at 300, 400 and 600 dpi, one-button mode (2026-12-12) |
| [Wi-Fi, iPhone and iPad](#direct-wi-fi-scans-on-iphone-and-ipad) | iPad Pro: both sides at 300 dpi from the app (2026-12-20). iPhone XR: both sides at 150, 300 and 600 dpi, three sheets in one job, in the background, the Scan button with a long page (2026-12-04) | scans, including in the background (2026-11-27 to 29) | iPhone, one-button mode: stacks of up to twenty sheets, a 752 mm receipt, in the background with a stop after the current sheet (2026-12-06); direct 300 dpi scans on iPhone XR and iPad Pro (2026-12-20). Wi-Fi panel-user mode remains untested on both |
| USB, Mac | both sides, 150 to 600 dpi, grey and black and white made on the device, nine sheets in one job (2026-11-30); cropped to the paper on the scanner at 150, 300 and 600 dpi, a stack of three and a Scan-button hold (2026-12-13) | colour, grey and black and white at 150 dpi, and a scan after a halt and cancel with a sheet loaded (2026-11-30, rechecked on main) | the iX500's sequence: both sides at 150 and 300 dpi, three sheets in order (2026-12-06); 600 dpi, and grey and black and white made on the device at 150 dpi, three sheets each; a stop after the first sheet (halt and cancel; with more sheets behind, each sheet ejected dragged in the next, so the end now loads and discharges them until the feeder is empty, 2026-12-09); a 752 mm receipt cut at 376 mm by `scan`, without a jam (2026-12-08) |
| USB, iPad (driver) | both sides at 150 and 300 dpi (2026-11-30); 0.4.9 through a USB hub with the iX1500 also on it: info with the page count, both sides at 300 dpi (2026-12-13) | colour, grey, black and white at 150 dpi, colour at 300 and 600 dpi, three sheets in one job (2026-11-29) | three sheets at 300 dpi, both sides in order, through the driver's `159F` personality (iPad Pro M1, 2026-12-06); the panel from the demo app: its own user added and removed, taps on its tile scanned (2026-12-08); 0.4.9: info with the page count, and a sheet cropped to the paper at 300 dpi, both sides (2026-12-13) |
| Scan button, Wi-Fi standby | button scans, long pages (500 mm), standing by again (2026-11-30 to 12-01) | button scans, in Cloud mode and on battery (2026-11-30 to 12-01); long receipts jam | Scan on its own tile, its tiles rewritten when its user is chosen (2026-12-06) |
| Scan button, USB standby | Mac: a press and a hold (long-page window) scanned at 150 dpi, standing by again (2026-12-05). [M1 iPad Pro](#one-batch-ix500-usb-standby-on-ipad) at 300 dpi, one press, three duplex sheets and immediate reacquisition (2026-12-21) | not yet checked on hardware | taps and a hold on our own tile scanned at 150 dpi, standing by as a panel user (`Configuration.panelUser`, the Wi-Fi JSON calls through `SETUP PROF INFO` as ScanSnap Home sends them; 2026-12-08); a hold took a 752 mm receipt whole (the 863 mm window, cut to the image information's 4440 lines; 2026-12-08). From an iPad through the driver the same (2026-12-08). An existing computer tile also worked without saving an iPad user (2026-12-21) |
| Setup over USB | read; rejoin; join another network; DHCP or fixed address; pairing; power-off (2026-11-30 to 12-03) | read and rejoin (2026-11-30) | reads, as on the iX500 (Wi-Fi setup version 03.03, host table, MAC, power-off; 2026-12-06); panel users read, added, renamed and removed (2026-12-08); the other writes refused, none tried |
| Setup over Wi-Fi | power-off (2026-12-03) | read with control command 0x40 (2026-11-30) | panel user added, renamed and removed, tile and user colours (2026-12-06); power-off refused (the `E6` read closed the connection) |

## iX1500 USB without a saved panel identity on iPad

**[HW] 2026-12-21.** A test app built with 0.5.10 on an M1 iPad Pro 12.9-inch
(5th generation), iPadOS 27.3, found one matching DriverKit attachment
(`04C5:159F`). Opening that attachment and reading INQUIRY confirmed iX1500 AB00.
With an empty feeder and an idle panel, `USBScanner.standby(scanOnButton: false)`
without `Configuration.panelUser` returned `unsupportedModel` in the client.
The app compared the selected host, users and tiles with the original panel read
after the refusal and after closing and immediately reopening the same attachment.
All matched. No panel user or tile was written. This tests the client guard only.
It does not establish whether firmware can display a temporary mobile screen over USB.

With the same attachment, tapping Scan on the iPad started `USBScanner.scan()`
at 300 dpi colour duplex. Three sheets fed. The app opened and saved six JPEGs
on the iPad, front then back for each sheet. The last side was saved 9.3 s after
the tap. The batch ended at 11.4 s with a two-second next-sheet wait. The panel
was idle with the original selection, users and tiles both after the scan and
after immediately closing and reopening the same attachment. The app then
closed the channel again. This was a direct scan from the app.

**[HW] 2026-12-21, touchscreen.** A separate local prototype on the same iPad and
attachment enabled the [existing computer tile](PROTOCOL-iX1500-WiFi.md#existing-computer-tile-over-usb-2026-12-21)
with USB connect and ready. One short tap on the scanner delivered three sheets, six
JPEGs at 300 dpi colour duplex. The scanner accepted job end and release 5.9 s after
the tap. Reopening the same attachment showed idle with the original selection, five
users and eight tiles unchanged. No iPad identity was announced or saved. The operator
recalls a panel count near nine. The Wi-Fi mobile screen did not appear.

**[HW] 2026-12-21, USB sheet display.** On the same iPad and iX1500 a one-sheet
control counted 0 → 10. With [MODE SELECT page 2F](PROTOCOL-iX1500-WiFi.md#restarting-the-usb-sheet-display-2026-12-21)
it counted 0 → 1. The subsequent package build used `USBScanner.standbyOnExistingTile(_:)`
with an explicit tile choice on the iPad. A short tap on that tile counted 1, 2, 3
and delivered six JPEGs. An app-initiated `scan()` then counted 0 → 1 and delivered
two JPEGs. All four jobs used 300 dpi colour duplex. The lifetime and both roller
counts each rose by the sheets fed. After each job, the app reopened the same
attachment and confirmed idle and unchanged selection, users and tiles. The
normal computer screen stayed active during standby. USB connect and ready each
reported `80` in both single-sheet touchscreen trials.

## One-batch iX500 USB standby on iPad

**[HW] 2026-12-21.** iX500 firmware 0U00, M1 iPad Pro on iPadOS 27.3, local
development build after 0.5.10. The app found one matching DriverKit attachment
(`04C5:132B`), opened it with `DriverKitChannel.open(attachment:)` and confirmed
the model by INQUIRY. It armed `USBScanner.standby(scanOnButton: true, oneBatch: true)`
with an empty feeder and the button released. Settings were 300 dpi colour duplex
with cropping enabled.

One short physical press produced one scan start, six JPEGs in front/back order
and one clean scan end. All three sheets came out and the total sheet count
increased by three. The stream finished about 5.4 s after the press. The app
awaited `waitUntilIdle()`, closed the channel and immediately reopened the same
attachment. INQUIRY matched. A listen-only `standby(scanOnButton: false)` read
an empty feeder and released button. The app left that stream, waited for idle
and closed again about 0.3 s after the first close. It opened and saved all six
JPEGs locally on the iPad. No second press or second feed was attempted.

## One-batch iX500 Wi-Fi standby on iPhone

**[HW] 2026-12-21.** iPhone 15 Pro Max, iOS 27.3, VENS mobile registration,
`WiFiScanner.standby(scanOnButton:noticePort:oneBatch:)` with an iX500 job, port 0,
one batch, 300 dpi colour duplex, blank removal off and a two-second next-sheet wait.
On 0.5.10 all three sheets came out but the phone received only one front/back pair.
The job reported success. A simulated change of the feeder sensor between two status
reads reproduced the missing pairs.

A local build that feeds after the first status read returned all six JPEGs in order
from one short press. Both runs ended with discovery state 1 and no Wi-Fi holder.
The retry already showed an empty hopper after the first sheet, so the hardware run
does not isolate the cause. See the [status readings](PROTOCOL-iX500-WiFi.md#one-batch-standby-on-iphone-2026-12-21).

## One-batch iX1500 Wi-Fi standby on iPhone

**[HW] 2026-12-21.** An iPhone 15 Pro Max on iOS 27.3 ran a test build of ScanSnipDemo
with the 0.5.10 packages. While ScanSnap Home held the panel, a Mac read `.connected`
and the phone received no discovery reply. That attempt never reached registration.

After Home quit, the phone found the iX1500 by address and confirmed an idle panel and
empty feeder. With `IX1500Scanner.Configuration.mode = .scanButton`, empty profiles,
300 dpi duplex and `standby(oneBatch: true)`, one tap on the temporary mobile screen
produced one scan start and six decodable JPEGs, front then back for each of three
sheets. Standby ended 0.6 s after the scan ended. The phone then read an idle panel,
the same selected host ID and the same ordered user list. No second press was tested.

## Direct Wi-Fi scans on iPhone and iPad

2026-12-20, ScanSnipDemo on an iPhone XR (iOS 18.7.12) and iPad Pro 12.9-inch, fifth generation
(iPadOS 27.3). The Mac looked up addresses separately. On each device, `-addressOnly YES` replaces
the browser with one that returns no results. Neither broadcast nor subnet probing can rescue a
failed lookup. Use `-addressOnly YES -scannerHost 192.0.2.20 -autoScan YES` with the actual address, then relaunch
with `-addressOnly YES -autoScan YES` and no host to check the saved address and name.
No scanner button press, panel user change or USB scan is part of this check.

| Scanner and settings | iPhone XR | iPad Pro |
|---|---|---|
| iX100, automatic, blank removal off | Supplied address, one JPEG (1181 × 869). A separate remembered run fed a sheet with blank removal on and omitted it as blank. | Supplied address, one JPEG (1200 × 820). Reported busy while the XR held the scanner. |
| iX500, 300 dpi colour, both sides, blank removal off | Supplied address, two sheets in one job, four JPEGs. Reported busy while the iPad held the scanner. A remembered owner lookup identified the holder. | Supplied address, one sheet, two JPEGs (1181 × 1712 and 1184 × 1712). A remembered run also returned both JPEGs (1204 × 1712 and 1209 × 1709). Earlier supplied and remembered runs each returned one JPEG and skipped a blank back. |
| iX1500, `IX1500Scanner.scan(onPage:)`, mobile mode with no profiles | Supplied address, one sheet, two 300 dpi colour JPEGs (1211 × 1806 and 1205 × 1806). | Supplied address, one sheet, two 300 dpi colour JPEGs (1211 × 1826 and 1212 × 1826). Remembered owner lookup succeeded. |

The Mac saw both VENS scanners return to state 1 with no holder after the successful jobs.
A second client's `registrationRefused(.busy)` left the first reservation intact. The XR initially
got `wrongPassword` on the iX100. The demo has one password field across scanners. Use an empty
field for the factory password. The demo now parses `-removeBlankPages NO` as a Boolean even when
the launch argument arrives as text. Stop is visible only during an operation. The demo waits
15 seconds for another sheet after a feed.

**iX1500 panel and release.** While a computer was connected, the Mac's broadcast and direct
discovery went unanswered and the XR got `noAnswer`. A temporary demo build using the known
address directly with `IX1500Scanner` reported `unexpectedReply("iX1500: panel busy")` on both
devices. Neither fed paper. After the computer released the panel, both devices discovered it by
address and ran `scan(onPage:)` in `.scanButton` mode without a profile. The Mac read status before
and after each run. Both returned to idle with the original selected host ID and the same five
user IDs in order. On the XR, both callbacks arrived before the panel returned to idle. Wait for
the scan call to return before checking release.

**Interrupted delivery on the XR.** With the saved iX1500 address and name, a temporary demo
hook called the same `stop()` as the Stop button from the front callback. The app kept one
1210 × 1751 JPEG, received no back and got `CancellationError`. The panel returned to idle with
the same selected user and all five IDs unchanged. The client reads both sides before calling
the handler, so this tests cancellation between callbacks, not a network loss during a read.

**Hardware gaps.** No remembered iX100 lookup on iPad. The iX500 on XR and iX1500 on iPad
used the remembered address for status only. A free VENS reservation does not prove a previously
paired computer regained control. The iX1500 check confirms selection and list membership, not
reconnection by the previous app or a subsequent scan from its tile. No manual Stop tap was
observed. The iPad iX500 finished on its normal timeout. Interrupted delivery on iPad, interrupted
VENS jobs on either device, a throwing page store, loss of Wi-Fi mid-read and graceful
`stopAfterCurrentSheet()` during these direct runs remain unverified on hardware.

**Local tests.** Synthetic checks cover all three address lookups, a changed name with no search
results, busy refusal, graceful stop and interrupted reads or delivery. On the simulated iX1500,
`stopAfterCurrentSheet()` after the front completes both sides. Cancelling in a returning callback suppresses the back.
A throwing callback ends the job and releases before retry. The fake retains the chosen host ID
and user without profile writes.

## Done

- **[HW] 2026-12-20, four scanners on one USB hub, M1 iPad Pro, iPadOS 27.3.** One app
  embedded the ScanSnip and PhastPhoto drivers with separate bundle IDs. ScanSnip listed only
  the iX100, iX500 and iX1500. PhastPhoto listed only the Epson FF-680W. Swapping the bundle
  IDs returned no matches. All four models matched their USB replies. The three ScanSnaps
  returned distinct Wi-Fi MAC addresses.

  The iX500 answered an inquiry after a pre-cancelled identity lookup. Cancelling before
  and during an Epson `INFO` query left the FF-680W available for a fresh query, which returned
  the same serial number. We unplugged and reconnected the FF-680W, then the iX500. Each time,
  the other scanner still answered. Both old selections failed while disconnected and again
  after reconnection. Each scanner answered through a new attachment ID. The final list showed
  all four scanners. No paper was fed.

- **[HW] 2026-12-20, USB hub, iPad Pro M1, iPadOS 27.3.** With iX100, iX500 and iX1500
  connected together, bundle-scoped enumeration matched all three inquiry results. Another bundle
  returned no devices and unqualified open rejected the ambiguous list. Each selected scanner
  returned a distinct Wi-Fi MAC. A pre-cancelled lookup was followed by a successful iX500 inquiry.
  With the iX500 unplugged, its old selection failed and the iX100 still answered. After replug,
  the old selection still failed and a new iX500 entry answered. No paper fed. Cancellation during
  a claim was tested with a simulated channel.

- **Wi-Fi protocol** (`ScanSnipProtocol`): frames, discovery and heartbeat probes, the discovery reply, notices,
  password encoding, registration body and status, the host ID, the release command, the SCSI tunnel, scan
  commands, window and parameter blocks with page sizes, image chunk headers, the hopper bit. Adapted from
  holgerkrupp/Scan (`VENSProtocol.swift`, 413a7e5), checked against ScanSnack's `docs/protocol-ix500.md`
  (cf3464f), with command names and session facts from open-scansnap's `AGENTS.md` (ac26f6f).
- **SCSI sense** parsing and paper problems; the **model table** with USB IDs for the iX500, iX500 EE and iX100
  (the iX500's `132B` and the iX100's `13F4` checked on hardware).
- **iX100 over Wi-Fi [HW]** (`ScanSnipScanner`): it answers `VENS` discovery and accepts mobile registrations
  (`Registrant.mobile`, password only); a capture of the ScanSnap iOS app gave its sequence and its scan settings
  (`VENS.iX100ParameterBlock`: automatic, colour, grey and black and white, 150/200/300 dpi and A4, matched byte for
  byte). `WiFiScanner` handles heartbeats, one job per loaded sheet, multi-read pages, sheets that come back
  empty, and always ends the job and releases the scanner; a simulated iX100 backs the tests. Checked from a Mac
  (2026-11-27), an iPhone 15 Pro Max and an iPad Pro (iOS and iPadOS 27.2.1) through `Examples/ScanSnipDemo`, with
  no pairing, no real MAC and no entitlement for a known address. See `docs/PROTOCOL-iX100-WiFi.md`.
- **Background scanning and scanner info [HW]:** on iOS a scan keeps going in the ~30 s of background time the
  app asks for, a page in progress completes, and `stopAfterCurrentSheet()` ends it cleanly before suspension;
  `readInfo()` reads battery, firmware and page counts; `Configuration.onProgress` reports each step
  (2026-11-28 and 29).
- **Discovery without an address [HW]:** `BroadcastBrowser` (BSD-socket broadcast, probing each address where a
  broadcast is refused) and `ScannerDiscovery.locate` with `RememberedScanner` (last address first, then a
  search, matched by name). Checked from the Mac and the iPhone, 2026-11-28.
- **The chosen scanner and no other [HW]:** `ScannerDiscovery.locateSelected` matches the saved model and Wi-Fi MAC
  address, and throws rather than take another scanner. Checked with an iX500 and an iX1500 on one network
  (2026-12-22 and 23). Demo app on an iPhone: with the saved iX500 off and a sheet in the iX1500, a scan ended with
  `selectedScannerNotFound` after 16 s and the iX1500 fed nothing. `scansnip info` on a Mac: with a wrong address and
  name put in the saved record, it found the iX500 by its MAC address in 6 s; a record from an earlier version was
  refused. Not checked: a scanner really renamed or given another address.
  Changed after those runs, by a review (2026-12-23), and tested without a scanner only: the demo app's Search no longer
  replaces the saved scanner with the only other one that answers, `scansnip` saves only a scanner given by its address
  and stops when an address comes after the options, and Ctrl-C during `usb scan` ends the job.
  Open: `BroadcastBrowser` probes each address only when no scanner at all answers its broadcasts. A chosen scanner that
  hears no broadcast, on a network where another one does, would be reported as not found; not seen so far.
- **A new folder for each scan [HW]:** in the demo app, a scan, a relaunch and another scan each kept their pages, and
  pages saved by earlier versions stayed as they were (iX500, 2026-12-22). The `scansnip` tool over
  Wi-Fi, 2026-12-23: three sheets in one `scan` on the iX500, two presses of its Scan button with `listen --scan` (a
  folder each), and two sheets with `ix1500 scan`, every side present and in order. For its USB scans and `ix1500 listen`
  only the folders and the PNG files are tested, without a scanner; those commands have not run since the change.
- **iX500 over Wi-Fi [HW]:** `WiFiScanner.scan(_:includeBacks:)` runs its sequence (two sides, `E9`, image
  information, `D6` on a new connection), checked at 150 dpi with three sheets (2026-11-30). Pages came upright,
  not rotated as ScanSnack's notes say; the JPEG has the sheet's height. A mobile registration with the scanner's
  stored password (`PwdCode`) is accepted.
- **The iX500 over Wi-Fi from an iPhone [HW]** (iPhone XR, `Examples/ScanSnipDemo`, firmware 0U00, 2026-12-04):
  discovery by broadcast and by probing each address, both sides at 150, 300 and 600 dpi (600 also from the Mac:
  5224 × 8808 JPEGs up to 2.9 MB, one read a side), three sheets in one job, the phone locked mid-stack (the pages
  kept coming in the background, then the job ended and the scanner was released), and the Scan button (a press, and
  a 3-second hold as a long page). A killed app's hold lapsed 20-30 s later. Two bugs found and fixed: blank-page
  removal at 600 dpi stops the scanner's Wi-Fi (now refused), and a sheet the scanner had already picked was left
  half fed (now fed). A renamed scanner (`ix500-scansnip`) gave a wrong factory password; only a factory-shaped name gives
  one now, and a renamed scanner asks for the password (`passwordRequired`).
- **USB on macOS [HW]** (`ScanSnipUSB`, IOUSBHost, no libusb, no driver): the 31-byte command wrapper, 13-byte
  status and REQUEST SENSE, written fresh from facts in Scan's `FujitsuSCSIOverUSB/` and SANE's documentation.
  - **iX500** (firmware 0U00, 2026-11-30): `USBScanner` runs ScanSnap Home's sequence from USB captures (two
    windows, the scanner's JPEG per side, the real page height from READ page size).
  - **iX100** (2026-11-29): colour, grey and black and white at 150 dpi, colour at 200, 300 and 600 dpi, three
    sheets in one job, the scanner's own grey (a third of colour's data; black and white is made from it on the
    device), the limits page (`readInfo().limits`), and ending ScanSnap Cloud's wait before a scan and restarting
    it after (from USB captures of ScanSnap Home starting and quitting). A stop with a sheet loaded halts and
    cancels, leaving the sheet in place (2026-11-30). Rechecked on main (2026-11-30, `scansnip usb … --trace`, which
    prints every USB command): colour, grey and black and white at 150 dpi, and a scan after that stop. Earlier the
    same day the iX100 got stuck mid-scan twice (`0xe00002ed` and dropping off USB, then `0xe00002e8`, then every
    write timing out); a full restart with the cable unplugged cleared it, and the cause is unknown
    (docs/PROTOCOL-iX100-WiFi.md, "Two failed reads on main").
  - `scansnip usb --model`/`--location` pick a scanner when several are plugged in (the scanners give no USB
    serial number).
- **Blank-page removal** (2026-11-30, from captures): the iX100 does it on the scanner, `D4` byte 8 `E0` on and
  `80` off (`IX100ScanParameters.removesBlankPages`, default on; `scansnip scan --keep-blank`, which returned a blank
  sheet as a page from the Mac). ScanSnap Home does not use it for the iX500 over USB (same commands either
  way; it drops blank sides on the computer), but the iX500 over Wi-Fi honours the same byte: `E0` dropped both
  sides of a blank slip, and of a slip marked on the front only kept the front and dropped the back
  (`ScanParameters.removesBlankPages`, off by default; `scansnip scan --remove-blank`).
- **USB on iPadOS [HW]** (`Drivers/ScanSnipUSBDriver`, `DriverKitChannel`; M-series iPads only, iPad Pro M1,
  iPadOS 27.2.1): the driver matches both models, frames commands as on the Mac, and recovers from an app killed
  mid-page by draining the leftovers (2026-11-29 and 30).
- **Wi-Fi setup, reading and the first write [HW]:** over USB on the iX500, the host table and a `SETUP NET`
  session reading opcodes 0x0A, 1, 2, 7 and 6 (`USBScanner.readNetworkSetup`, `scansnip usb wifi`); the
  settings file holds the scanner's password and Wi-Fi keys, which decode, so it is never logged. Over Wi-Fi on
  the iX100, the same reads through control command 0x40 (`WiFiScanner.readNetworkSetup`, `scansnip
  wifi-setup`). Re-applying the current network over USB (`USBScanner.reapplyNetwork()`, `scansnip usb wifi
  --reapply`), back on Wi-Fi at the same address (2026-11-30). Captures of ScanSnap Home for Windows gave the
  layouts, the join (`0x1006`), WPS and the pairing commands (docs/PROTOCOL-iX500-WiFi.md).
- **Scan information in files, optional** (`ScanSnipMetadata`, `scansnip ... --metadata`): `ScanProvenance` stamps
  JPEG, PNG and TIFF pages (Group 4 included) without re-encoding, and merges document info into a `PDFDocument` the
  app made; the serial number only on request. **[HW]** for the iX500 over USB (colour JPEG, both sides, 150 dpi,
  firmware 0U00, 2026-11-30): every tag read back, the firmware from INQUIRY before the scan, and a second copy of the
  real pages kept their compressed data byte for byte. Over Wi-Fi from the Mac (2026-12-01, `scansnip scan
  --metadata`): an iX100 colour JPEG on automatic (firmware 0V00; 300 dpi read from the file) and both sides of an
  iX500 colour JPEG at 300 dpi (0U00, firmware from `readInfo()` before the scan) carried every tag, no serial. Those
  pages, which arrive with no tags, showed ImageIO writing XMP `photoshop:DateCreated` in EXIF's format; it is now
  restated in ISO 8601, and a rescan on both scanners read it back so. Not yet checked on hardware: grey and
  black-and-white USB pages (PNG, stamped as encoded), and the iX100's Group 4 TIFFs over Wi-Fi.
- **Automatic power-off [HW]** (iX500 over Wi-Fi, firmware 0U00, 2026-12-03): `E6` read and write, from a capture of
  ScanSnap Home for macOS (byte 0 in 15-minute steps, bit 7 for Never); `WiFiScanner.readPowerOff()` and
  `setPowerOff(_:)`, `scansnip power-off`. Read, set to 2 h and back to 4 h on hardware. Not yet: the iX100's values.
  Over USB (`USBScanner.readPowerOff()`, `setPowerOff(_:)`, `scansnip usb power-off`): `SET POWOFF TIME ` with two
  bytes, from a capture of ScanSnap Home for Windows (`80` for Never, byte 1 always `1e` as Home writes it). Set to 1 h
  and back to 4 h on hardware (2026-12-03).
- **The scanner's address [HW]** (iX500 over USB, 2026-12-03): `SETUP NET CMD 0x1003`, DHCP or a fixed address,
  from a capture of ScanSnap Home for Windows; `USBScanner.setAddressing(_:allowingOtherSubnet:)`, `scansnip usb wifi
  --dhcp` / `--fixed`. It refuses a fixed address outside the scanner's current subnet (Home's capture showed the
  scanner taking one and dropping out of reach). Run on an iX500 (2026-12-03): fixed, moved to another fixed
  address, DHCP again, and an address outside the subnet refused; not on the iX100.
- **Renaming the scanner [HW]** (over USB; checked on an iX500 (firmware 0U00, 2026-12-05): renamed, discovery announced the new name at once, a Wi-Fi registration with the unchanged password worked, then renamed back, `--factory` included; and on the iX100 (firmware 0V00, 2026-12-05): renamed from its factory name, discovery announced the new name, registration needed the password and took it, then `--factory` put the factory name back and the factory password worked again): `SETUP NET CMD 0x1002` with the new name and the
  settings file's `PwdCode`, then `0x100A` with its port, as ScanSnap Home for Windows sent them (2026-12-03);
  `USBScanner.rename(to:)`, `restoreFactoryName()`, `scansnip usb rename <name>` / `--factory`. Refused unless
  `PwdMode` and `PwdDisp` are 1, the only values seen. Not over Wi-Fi: ScanSnap Home for macOS offered no rename over Wi-Fi, and its capture held no `0x40` (2026-12-05).
- **The Scan button over Wi-Fi [HW]:** `WiFiScanner.standby(scanOnButton:onHold:noticePort:)` registers as a mobile client
  with a notification port, keeps heartbeats going and scans on event `0x01`; on the iX500 it reads the hardware
  status after the notice and scans a held button as a long page (500 mm checked), or as the caller's `onHold`
  job (simulated only; `.scanStarted` reports `held`). Checked on the iX500 and the iX100
  (2026-11-30; the iX100 in Cloud mode, on battery, and twice in one session), rechecked after #45 (2026-12-01): a
  button scan, standing by again, and the release on Ctrl-C. The demo app's "Scan with the scanner's button" does it
  (iPhone 15 Pro with the iX100, 2026-11-30); `scansnip listen --scan`.
- **Standby without the startup-notice port [HW]** (0.5.12; iX500 over Wi-Fi from a Mac, 2026-12-21):
  `standby(listensForStartupNotice: false)` binds only the button notification port, so ScanSnap Home keeps UDP
  53220. Home started with no port warning while the standby held the scanner, and the Scan button scanned. After the
  lid was closed and opened the standby heard nothing and a new `standby` registered and scanned; the same after 70 s
  with no heartbeats. Not yet checked: the iX100, a real sleep and wake, and Home holding the same scanner. The
  results are in the [developer guide](DEVELOPER-GUIDE.md#ports).
- **The same scanner on USB and Wi-Fi [HW]** (iX500 on a Mac, 2026-12-05): `USBScanner.readWiFiMACAddress()` reads
  the network state (`0x07`) in a setup session of its own and returns the MAC address at 304, which equals the one in
  the scanner's discovery reply (offset 28); `VENS.Announcement.hasMACAddress(_:)` matches them, renamed or not.
  `scansnip usb mac` reads it and finds the scanner on Wi-Fi. Not yet checked: the iX100, and a scanner that has never
  joined a network.
- **The Scan button over USB [HW]** (iX500 on a Mac, 2026-12-05): USB has no notices, so `USBScanner.standby(scanOnButton:)`
  reads the hardware status every 40 ms, as ScanSnap Home reads it over and over. Byte 4 on the iX500: `01` for about
  0.1 s as a press is let go; `20` once a held button flashes (still down), `21` for about 0.1 s as it is let go, then
  `00`. A hold scans once let go, with an 863 mm window (`DuplexJPEGWindow(longPage:)`; the pre-read setup is
  unchanged, and Home's own long-page bytes are not captured). A button scan takes only what is in the feeder: with the
  usual 10 s next-sheet wait, a sheet put in for the next press was pulled in. A failed status read (a timeout,
  `0xE00002D6`, seen once after a button scan) is retried after a flush and a wake. `scansnip usb listen [--scan]`.
  Not yet checked: the iX100 (its hold scans as a press), the iPad, and a sheet longer than 14.86 in.
- **Who holds the scanner [HW]** (2026-12-01 to 03): `WiFiScanner.owner()` (registers and releases at once, and never
  over a paired holder) and `VENS.Announcement.holder` from discovery: free, a mobile registration, ScanSnap Home on
  USB (`.computerOnUSB`), a paired host (state 4, this package's pairing and ScanSnap Home for Windows over Wi-Fi). A
  Wi-Fi standby takes the button from a computer on USB, and a mobile registration takes the scanner from a paired
  host; Home takes a free scanner back 0.5 s to over 30 s later. `ScanSnapHome.runningOnThisMac()`; `scansnip owner`.
  Notice `0x11` is the scanner being taken (byte 17: `00` USB, `01` a mobile registration); `standby` ends with
  `ScannerError.taken(by:)` and sends no release (2026-12-03).
- **Wi-Fi network and pairing over USB [HW]** (iX500, 2026-11-30 to 12-01): `USBScanner.joinNetwork(ssid:passphrase:)`
  and `scansnip usb wifi --join` joined the scanner's own network, another one and an iPhone's hotspot; a wrong
  passphrase answered `0x1000` and was followed by a rejoin of the network it had before
  (`ScannerError.networkJoinFailed(result:restored:)`). Pairing a device without ScanSnap Home:
  `readHostTable()`, `replaceHosts(with:)`, `pair(hostID:)`, `unpairAll()`; the iX500 holds one paired computer, and a
  device paired so registers over Wi-Fi as that host (`Configuration.pairedHostID`). `USBScanner.recover()` and
  `scansnip usb recover`, run on a healthy iX500.
- **iX1500 over Wi-Fi [HW]** (firmware AB00, 2026-12-06): answers only the `ssNR` discovery probe, so discovery sends
  both; `IX1500Scanner` reads firmware, page counts and the chosen panel user without registering, adds its own panel
  user (renames and removes it too), rewrites its tiles whenever that user is chosen and scans both sides from them,
  long pages included (always `PageSize.longPage`, cut to the sheet); or holds the panel with one Scan button as the
  ScanSnap iOS app does (`Configuration.Mode.scanButton`), which ran from an iPhone in the background, twenty-sheet
  stacks and a 752 mm receipt included. `standby(onHold:)` names the settings for a held tile (simulated only). See
  `docs/PROTOCOL-iX1500-WiFi.md`.
- **iX1500 over USB [HW]** (`04C5:159F`, firmware AB00): `USBScanner` scans it with the iX500's sequence, both sides
  and three sheets in order, on a Mac (150 and 300 dpi) and through the driver on an iPad (300 dpi; 2026-12-06; it
  picks the next sheet early, so the last feed is sent once more), and reads its setup. For saved-user standby, from
  captures of ScanSnap Home for Windows (2026-12-07), `Configuration.panelUser`, `readPanel()`, `addPanelUser()`,
  `updatePanelUser()` and `removePanelUser()` send the Wi-Fi JSON calls in five `SETUP PROF INFO` steps
  (`SSNR.USBPanel`), with MODE SELECT page `2C` around them; `standby()` writes the user's tiles when it is chosen and
  scans on a tap or a hold (2026-12-08, Mac). Also on a Mac (2026-12-08): 600 dpi, grey and black and white, three
  sheets each in order, with none of the extra MODE SELECT pages Home sends first; a stop after the first sheet; and a
  hold's long page (a 752 mm receipt whole), while `scan` cuts the same receipt at 376 mm without a jam. During a
  standby another user chosen and back gets its tiles written again and Scan works; after it lets go our user shows
  greyed ("The device is not responding"), as Home's does. From an iPad Pro (M1) through the driver (the demo's
  `ScanSnipDemoUSB`, 2026-12-08): its own user added, taps on its tile scanned, also after another user was chosen and
  back, going to the background let go, and the user was removed.
- **Tools and CI:** the `scansnip` tool for hardware checks, `scansnip decode-usb` for USB captures; CI runs
  `swift test` on macOS and an iOS Simulator build.

## Next

In rough order of what an app needs most.

1. **The iX100 getting stuck on USB [HW]** (see Done): catch it with `--trace` if it happens again; recheck the
   iX100 on the iPad on main.
1. **What is left on the iX1500 [HW]:** `IX1500Scanner`'s panel-user mode from an iPhone (the one-button
   mode passed there, background included, 2026-12-06; the direct mobile checks are listed above);
   its power-off and Wi-Fi setup over Wi-Fi, which need a capture of ScanSnap Home (the iX500's `E6` read closed the
   connection). Over USB: why Scan turns active for another user while our standby holds the panel (seen on the
   iPad), and what a tap there does; whether the sheet a stop leaves at the feed scans normally
   next; and a sheet over 863 mm (Home's long-page window is about 3 m). Over Wi-Fi, black and white made on the
   scanner (checked on one sheet from a Mac at 300, 400 and 600 dpi, 2026-12-12): a stack, a sheet over 373 mm, and
   an iPhone.
2. **Shipping on iOS:**
   - whether a TestFlight or App Store build can broadcast without the multicast entitlement. Apple documents
     that it cannot (Apple DTS: "sending or receiving multicast or broadcast traffic requires the multicast
     entitlement", enforced for BSD sockets since iOS 16), yet a development build on iOS 27.2.1 could. Request
     the entitlement before shipping broadcast discovery; the remembered address and the one-by-one probe work
     without it;
   - Apple's DriverKit USB Transport grant for vendor IDs `0x04C5` and `0x05CA`, which TestFlight and the App Store need for the
     iPad driver (Apple staff say a third-party vendor ID normally needs no authorisation from its maker; not yet
     requested). Ask for macOS in the same request (docs/plans/macos-driver-extension.md);
   - CI building the demo app.
3. **The scanner's remaining settings [HW]**, each from a capture already taken (docs/PROTOCOL-iX500-WiFi.md, "ScanSnap
   Home's Wi-Fi tool over USB"), never by trying opcodes:
   - renaming over Wi-Fi: only if a capture shows some client doing it (Home for macOS offers none for the iX500;
     the iOS app and the iX100 not looked at); never a blind `0x40` write;
   - the scanner's password (the same `0x1002`, a new `PwdCode`), so an app can set one and register with it;
   - the startup-notice port on its own (`0x100A`, the settings file's `ReadyNotificationPort`);
   - the iX100: joining a network, a fixed address, and its power-off values (`EB` battery save is a guess);
   - still to capture: the ScanSnap iOS app's setup, the Mac Wi-Fi tool, changing the mode (`WifiMode`, the scanner's
     own access point); `0x40` on the iX500; an iPhone setting up an iX100 through its own network, iOS having no USB;
   - consumable counters: over USB, `READ COUNT` is the total then the roller set twice (iX1500, 2026-12-07; layout in
     docs/PROTOCOL-iX1500-WiFi.md, "What the panel shows, read over USB"); whether `D9` over Wi-Fi has the same three
     (not checked). `USBScanner.readInfo().pageCount` reads it on the iX500 and iX1500 (checked from a Mac, 2026-12-12); the iX100 over USB
     is not asked, no capture having shown Home sending it there.
4. **The Scan button, what is left [HW]:** the iX100 with long paper (a 37 cm+ receipt jammed with 3/80/01 for this
   package and the iOS app alike; a long sheet of ordinary paper not yet tried); over USB: the iX100, the iPad, a
   sheet over 14.86 in with a hold, and two status changes seen with no press (byte 2 bit 7, then byte 4 bit 7,
   staying set until the session ended; once, 2026-12-05); notice `0x11`'s reasons `02` and `03`, and whether a mobile holder
   gets it when USB takes the scanner; the iX100's pairing; a lapsed reservation; a stop mid-status-read and a scanner
   on a new address (simulator-tested only).
5. **Checks still to run on existing code [HW]:**
   - the iX500 over Wi-Fi at 200 dpi (and whether blank-page removal is safe there), a side larger than one read
     (3 MB), and from an iPad;
   - the iX500 on the iPad at 200 and 600 dpi, and several sheets in one job;
   - `recover()` on a scanner left stuck mid-read;
   - a fixed address with a gateway that does not exist;
   - a stop asked for while waiting winning over a sheet loaded in the same poll (#32);
   - the iX500's Wi-Fi sessions: compare a discovery reply and a registration with the parsers (redact serial,
     MAC, host ID and IP), whether `VENS.hostID(mac:)` from en1 and a made-up client MAC are accepted, and how long
     a reservation lasts without heartbeats. Record results in docs/PROTOCOL-iX500-WiFi.md ("Notes from
     scansnipswift").
6. **Smaller items:**
   - what ScanSnap Home sends to stop partway through an iX500 or iX1500 stack (we halt and cancel, which ejects the
     sheet the scanner had started to pick; the iX1500 then drags the next in, so we eject the rest);
   - the scanners' own modes: the iX500's grey (its limits page claims it; Home never uses it) and the iX100's
     line art;
   - why the iX100 drops off the iPad's USB by itself (a powered hub? a USB log with `log collect --device`), and
     resuming a scan across a drop-off;
   - blank-page removal over Wi-Fi: how faint a mark survives, on both scanners [HW];
   - a `status` command in `scansnip`.

## Later

- **Page finishing** in a separate target: rotate pages loaded upside down (ScanSnack's notes say iX500
  Wi-Fi pages arrive rotated by 180°; ours came upright, so it follows the loading), drop backs for
  single-sided output, blank-page detection, grey and black-and-white conversion, deskew and crop. These are
  host-side on the iX500 over USB: ScanSnap Home sends the same USB commands with blank-page removal on or off
  (2026-11-30). Over Wi-Fi both scanners can drop blank pages themselves (`removesBlankPages`).
- **A DriverKit driver on macOS**, a third USB path beside IOUSBHost and IOUSBLib, only if Apple restricts IOUSBLib
  in the sandbox or App Review rejects it: docs/plans/macos-driver-extension.md (reviewed plan, not built; its first
  step is a hardware spike, a sandboxed app opening the driver).
- **eSCL/AirScan bridge**, as ScanSnack does (ADR 0001 there), so other apps can scan through this package.

## Other models

**Not yet checked on hardware.** The package warns before using an experimental model
(`ScanSnapModel.hardwareCheck`, `untestedWarning`). USB IDs are under `04C5` unless noted.
Sources include SANE's model list, holgerkrupp/Scan, ScanSnap Manager 7.2.70 and ScanSnap Home 4.2.0.

| Model | USB ID | USB commands | Wi-Fi | In the code, and what checking it would take |
|---|---|---|---|---|
| iX500 EE | `13F3` | Fujitsu SCSI, as the iX500 | none known | Driven with the iX500's USB path; a scan on one |
| iX1600 | `1632`, `05CA:03CB` | Fujitsu SCSI | `ssNR`, as the iX1500, seen on hardware by others, with a different Scan-button signal ([public notes](#public-wi-fi-notes-for-other-models)) | Driven as the iX1500 over USB and Wi-Fi; checking both on one: the closest model, and the best next one to test |
| iX1400 | `1630`, `05CA:03CA` | Fujitsu SCSI | none (no Wi-Fi, no panel) | Driven with the iX500's USB path; its Scan button over USB (no panel) may poll as the iX500's, not yet allowed |
| iX1300 | `162C`, `05CA:03C9` | Fujitsu SCSI | `VENS`, seen on hardware by others ([public notes](#public-wi-fi-notes-for-other-models)) | Driven with the iX500's USB path (feeder only); not over Wi-Fi. A Wi-Fi client needs its own scan settings, the rules for its two paper paths (U-turn feeder, Return slot) and an owner to run it |
| S1500, S510, S500 | `11A2`, `1155`/`116F`, `10FE`/`1135` | Fujitsu SCSI, SANE's sequence | none | Driven since 2026-12-09 with holgerkrupp/Scan's S1500 sequence (`USBSequence.s1500`; its author ran it on an S1500 and an S510M): uncompressed colour or grey, both sides in turns. A scan on one |
| fi-5110EOX | `1096`, `10E6`, `10F2` | Fujitsu SCSI | none | Not driven: SANE centres its window itself (`CROP_ABSOLUTE`), not checked anywhere known |
| S300, S1300, S1300i, S1100 | `1156`, `11ED`, `128D` | a different protocol that needs PFU's firmware uploaded by the computer | none | A separate driver and firmware we cannot ship: out of scope |
| SV600 | `128E` | a camera with its own commands | none | Out of scope |
| iX110 (provisional) | `05CA:03C8` | iX100 family | Experimental VENS | Simplex USB and iX100 Wi-Fi jobs on a VENS reply. Check the product name, sheet sensor and image format |
| iX2400, iX2500 | `05CA:03E3`, `05CA:031A` respectively | Home uses its iX1500 controller for both | USB only on the iX2400. The iX2500 answers `ssNR` discovery and scans over HTTPS, seen on hardware by others ([public notes](#public-wi-fi-notes-for-other-models)) | Experimental duplex USB and iX2500 HTTPS scanning. See [ScanSnap Home and firmware findings](#scansnap-home-and-firmware-findings) |

ScanSnap Manager's Wi-Fi framework names the iX1300, iX1500 and iX1600 next to the iX500 and iX100, and
its interface version 0x0100 matches the iX1500 registration ScanSnack captured, so one family of protocols
covers them; the dialects differ (`VENS` for the iX500, iX100 and iX1300, `ssNR` for the iX1500 and iX1600), and so do
the scan settings within each.

From public sources (as of 2026-12-06): the iX1600 is the iX1500 with a faster feed (40 ppm, 40 sheets) and
user switching on the panel, which matches the iX1500's "only the chosen user's profiles" seen here
([PFU FAQ](https://scansnap-faq.pfu.ricoh.com/hc/en-us/articles/21619450199321-What-are-the-differences-among-ScanSnap-iX1600-iX1400-and-iX1500)).
Ricoh's manuals pair the models in their Wi-Fi pages, iX1600 with iX1500 and iX1300 with iX100
([iX1600 / iX1500](https://www.pfu.fujitsu.com/imaging/downloads/manual/basic/mac/en/topics/connect_wireless_pc_mb_lcd.html),
[iX1300 / iX100](https://www.pfu.fujitsu.com/imaging/downloads/manual/basic/mac/en/topics/connect_wireless_pc_mb_100.html)):
a guess at the families then; the public notes below confirm both pairs' tags. The iX2500 adds Bluetooth and Wi-Fi 6
([Ricoh](https://www.pfu.ricoh.com/global/scanners/scansnap/ix2500/)). SANE's `fujitsu` backend (GPL: facts only) and VueScan cover the iX
models over USB only.

### Public Wi-Fi notes for other models

Read on 2026-12-24. Other people ran these on their own scanners. **Not yet checked on hardware by this package.**
Facts only: no code was taken.

| Model | Source | Discovery tag | Scanning over Wi-Fi |
|---|---|---|---|
| iX1300 (firmware 0J00) | [zer0pwned/ix1300-wifi](https://github.com/zer0pwned/ix1300-wifi) `PROTOCOL.md`, commit 22b4592 | `VENS` | `VENS` on TCP 53218 and 53219 |
| iX1600 | [Ariazonaa/lectoscan](https://github.com/Ariazonaa/lectoscan) `docs/protocol/ix1600-notes.md`, commit a91ca32 | `ssNR` | `ssNR` on TCP 53218 and 53219 |
| iX2500 (firmware 0W00) | [thecodinglab/snapctl](https://github.com/thecodinglab/snapctl) `docs/protocol.md`, commit 5153f31 | `ssNR`; `VENS` gets no reply | HTTPS on TCP 443; 53218 and 53219 are announced but refuse connections |

**Licences.** snapctl is MIT and Lectoscan is MIT or Apache-2.0. ix1300-wifi is MIT **except its `sane-backend/`
folder, which is GPL**: do not copy from that folder.

**iX1300.**
- It keeps one host ID, as the iX500 does. A reservation in mode 0 with another ID gets −6. The source did not try a
  mobile registration (mode 1), which would need no USB pairing on the iX500 and iX100.
- The job runs `D8`, `E9`, `D4`, `C2`, `D5`, then `E0` and the reads for each sheet, then `D6`. Only 300 dpi with automatic
  colour was run.
- The Return slot changes three values: `E9` bytes 8-11 are `00 00 44 10` (not `00 00 43 50`), `D4` byte 1 is `06` (not
  `03`) and byte 4 is `00` (not `88`).
- It picks sheets early. End the job only when `E0` answers 3/80/03, or the sheets already picked come out unscanned.
- The Scan button sends the 48-byte notice, event `0x01`. Byte 14 bit 5 marks a long press.
- A jam can look like a normal end of page. `C2` byte 3 bit 0 then stays set with no paper in the scanner.

**iX1600.**
- Discovery, registration, the JSON calls and the scan sequence match the iX1500's. Scans started from the computer
  and from the panel both worked there.
- **The Scan button sent no UDP notice** to Lectoscan. The press showed as a short pulse in `C2` byte 4 bit 0, and as
  byte 14 bit 5, which stays set until the host runs a scan. A press left unanswered blocks the next ones.
- `IX1500Scanner.standby` reads both marks (`SSNR.ScanRequest`) when INQUIRY says iX1600, as well as taking a notice.
  It ignores marks already set when it starts, so that an old press feeds nothing. The panel may then stay blocked until a
  scan is started from the app. To check on one: a press, a hold, and both `.scanButton` mode and a panel user.
- [A panelbeater user](https://github.com/appositeit/panelbeater/issues/23) also found that panel scans failed on an iX1600
  with a client written for the iX1500, while scans started from the computer worked.
- After a session it ignored discovery for more than 90 s, while the control port still answered.

**iX2500.**
- It refuses a session without a key that the user approves on the panel. snapctl's `docs/protocol.md`, section 6.2, gives the
  approval calls. The scanner also scans only for the host chosen on its panel.
- See [what this means for our client](PROTOCOL-iX2500-WiFi.md#findings-from-a-real-scanner).

**Outside the ScanSnap range.** No scanner is confirmed to use `VENS` or `ssNR`. Ricoh's
[fi-7300NX](http://origin.pfultd.com/downloads/IMAGE/manual/fi-7300nx/OG/en/C_OG/C_OG/topic/trouble_net_06.html) and
[fi-8040](https://www.manualslib.com/manual/3099994/Ricoh-Fi-8040.html?page=204) manuals list port 52217 for finding
scanners and 53218 for button events. The shared numbers are only a hint: the pages name no protocol.

### ScanSnap Home and firmware findings

Static inspection on 2026-12-16, **not yet checked on hardware**. The Mac installation of ScanSnap Home 4.2.0
included iX2500 firmware 0V00. There was no iX2400 image in its bundled firmware directory.

**USB on both models.** In Home's `Helpers/SshResident.app` (arm64), `SSScanController.getProductIDWithHardwareType:`
maps types `33` and `34` (hex) to products `031A` and `03E3`. [VueScan's iX2500 listing](https://www.hamrick.com/vuescan/ricoh_scansnap_ix2500.html)
independently gives `05CA:031A`. The important evidence for reusing code is the product dispatch:

- Both products and the iX1500 (`159F`) converge at `0x10009a414` and construct `SSDevCtliX1500` at
  `0x10009a670`. Home passes the product ID to the controller, so it can still vary individual commands.
- In `SSDevCtlS2500::DoSetWindowInfo` they share the branch to the S500 window routine at `0x100157804`.
  In `DoGetImageData` they share the branch to `0x10015f278`. These are addresses in this build only.
  Further checks of the window builder and batch calls found 96-byte descriptors, different mode
  pages and a 24-byte batch page. The package uses those on both products. Endpoint addresses,
  early pickup and the complete feed sequence still need a hardware check.

**iX2500 Wi-Fi.** In `/Library/Application Support/PFU/ScanSnap/Home/BundledFrim/iX2500_0V00.bin`,
the SquashFS at offset `0x1905C00` contains `work_tmp/scanner/transport_layer/{common,search_if,notification_if}_initializer.json`.
The configured keycode is 1936936530 (`0x73734E52`, ASCII `ssNR` in network order). Search uses 52217,
notifications 53220, RTOS 53218 and Linux 53219. The configured supported function versions span
`0x1000…0x1FFF`. The firmware's `usr/local/scanner/new_arch/scanner_search_if` compares the incoming
keycode against the configuration and passes **164 bytes** to `create_search_res` (call at `0xd714`).
The iX1500 replies with 144. The files give defaults. A running scanner could override them.

**What the package implements.** Home's `SsSvcPCWIFITelSearchScanner` and the firmware reply builder
agree on the name at 40, model at 104 and 20-byte extension at 144. The package sends
[Home's three probes](PROTOCOL-iX1500-WiFi.md), accepts `ssNR` or `V2ss` for the iX2500, and uses
the UDP sender if the embedded IPv4 is zero. It decodes reserve mode (big-endian at 144), profile flags
(146) and the single/cloud mode bits (37). It skips the separate serial and selected host ID fields.
A running scanner answered `ssNR` and not `VENS` ([public notes](#public-wi-fi-notes-for-other-models)).

For Wi-Fi, Home constructs `SSDevCtlIris` for product `031A` at `0x10009c54c`. Its `SSNetworkComFrwk`
and the firmware's `libweb_api` identify a separate HTTPS API. The firmware's TLS configuration uses port
443. The client implements sessionless info and status requests and an opt-in HTTPS session for a
300 dpi colour duplex job. See the [wire format and evidence](PROTOCOL-iX2500-WiFi.md) and
[developer guide](DEVELOPER-GUIDE.md#experimental-ix2500-wi-fi). The scanner's certificate, device-code
requirements, use without a profile and actual image replies need checking on hardware.

**Other models.** Home's `SSScanController.getDeviceType:` at `0x1000ad628` maps `03C8…03CB`
to the same hardware types as `13F4`, `162C`, `1630`, `1632`, respectively. The Ricoh vendor
assignment is inferred from Home's USB matching and needs confirmation. Home distinguishes iX110 and
iX100 by serial prefix. [Ricoh describes the iX110 as an iX100 successor](https://www.pfu-us.ricoh.com/about-us/press-releases/2026/11/pfu-america-inc-introduces-scansnap-ix110-mobile-scanner).
Ricoh confirms that USB-C replaces Micro-B. The package groups `05CA:03C8` under the untested
iX110 entry, even when INQUIRY says iX100. An iX110 announcement must use VENS before the client
will try the iX100 Wi-Fi job and button sequence. Identical internals have not been established.
The iX1300 0M00 JP and iX100-1 BF00 firmware both contain `VENS`, `SAV2` and `ssNR` constants
in `appssad`. Home has a separate `ReserveDevice_iX1300` routine. Those shared constants alone
cannot establish a compatible registration or scan; the public notes above show the iX1300 using `VENS`. The SV600 and fi-5110EOX use separate controllers.

**Hardware checks still needed.** Confirm the vendor/product pair, interface and bulk endpoints first.
Try a single blank sheet, then check both sides, edge cropping, end of job and cancellation. For Wi-Fi
report the reply tag, length and HTTP status only. Keep addresses, serials, host IDs, scans and full
responses private.

## Out of scope

- Claiming hardware support for models nobody has tested with the package.
- OCR, PDF building, naming and cloud upload: app concerns.
