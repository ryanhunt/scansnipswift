# iX1500: plan for testing what is left

This plan began on 2026-12-06, when the iX1500 (firmware AB00) worked over Wi-Fi from a Mac only. As of 2026-12-08
these are checked:

- over Wi-Fi from a Mac: discovery; `readInfo` and `readStatus` without registering; adding, renaming and removing
  our own panel user and choosing its colour; writing its tiles and scanning both sides at 300 dpi from a tile;
- over Wi-Fi from an iPhone: one-button mode, in the background too (5.2 to 5.4);
- over USB: scans on a Mac and an iPad, the setup reads, and the panel: on a Mac our user read, added, updated and
  removed, its tiles written (again after another user was chosen and back), and taps and a hold on them scanned; on
  an iPad our user added and removed and taps scanned (6.9); on a Mac 600 dpi, grey, black and white, a stop after
  the first sheet, and a hold's long page (6.4). A host cannot choose the panel's user (6.9, 2026-12-08).

Still refused: power-off (both paths), Wi-Fi setup over Wi-Fi, and the setup writes over USB. This plan covers every
remaining gap, in order of risk: reads first, then scans with the code we already have, then work that needs a
capture or new code. Each step gives what to run, what counts as a pass, and what to record. Record results in
the last sections of `docs/PROTOCOL-iX1500-WiFi.md`, the "Where each path stands" table in `docs/ROADMAP.md`, and
CLAUDE.md's facts when a result cost time to learn.

## Ground rules for every run

- **Sheets:** use blank sheets with a pen mark, never a document. For stacks, label each side 1F/1B, 2F/2B, 3F/3B.
  Keep scans and `--dump` output in a git-ignored folder (`scans/`).
- **Writes:** anything that changes the scanner needs the maintainer's yes first: panel users, profiles, power-off,
  Wi-Fi, name, the host table.
- **Trace:** run with `--trace`. Before blaming the protocol, check what else might hold the scanner: ScanSnap Home on the Mac (it
  holds the scanner while running), the Windows PC, or the ScanSnap app on the iPhone.
- **Recovery:** if the scanner hangs (orange light, −4 to everyone), power-cycle it and write down what preceded
  it. The iX500 rules apply until shown otherwise: always end a job, and never leave paper in the feeder with a job open.
- **Repo:** nothing personal goes in: no serial, address, MAC, host IDs, user names from the panel, or page counts.

## Phase 1: reads, no paper, no writes (Mac)

| # | Step | Run | Pass / record |
|---|---|---|---|
| 1.1 | Panel states in `C2` byte 16 | `scansnip owner` while the panel shows home, settings, a user switch and a scan in progress; `ix1500 listen --trace` prints `statusChanged` | A table of byte 16 (and 20) values against panel screens; extend `SSNR.PanelState` if new values appear |
| 1.2 | Discovery bytes 124-143 | `discover` with nobody registered, with our listener holding it, and with Home holding it | Whether any of them is a holder or host ID; document it, or say it stays unknown |
| 1.3 | `D9` counters | `info` before and after phase 2's scans | Which repeat counts what (all three moved together so far) |
| 1.4 | UDP 53220 notice | listen on 53220 during 1.1 | Its layout and when it fires; add a parser only if it carries something useful |
| 1.5 | Reservation lifetime | `ix1500 listen`, then stop heartbeats (debug flag) | When the scanner drops us; check the iX500's 10 s / 40 s rule |

Code: none, except new `PanelState` cases, plus a test for each.

## Phase 2: scan settings and paper handling (Mac, existing `IX1500Scanner`)

Every scan comes from our own tile with `scansnip ix1500 listen <address> --identity <file> --out scans/ --trace`.
`VENS.ScanParameters` and `SSNR.parameterBlock` are the knobs. Only 300 dpi has ScanSnap Home's quality byte.

| # | Step | Pass / record |
|---|---|---|
| 2.1 | 150, 200 and 600 dpi | Pages arrive with the right pixel size. If they don't, capture Home at that resolution (phase 4) for byte 40's value, and add it to `parameterBlock` with a test |
| 2.2 | Colour, grey, black and white | Does the iX1500 honour the mode, or, like the iX500, always send colour JPEG? Note the format (JPEG, or G4 TIFF as on the iX100) |
| 2.3 | Front only (`--front-only`) | One page per sheet; no stray reads |
| 2.4 | Blank-page removal (`D4` byte 8 `E0`) | Try at 300 dpi before 600: on the iX500 it hung the scanner at 600. If it hangs here too, have `invalidReason` refuse it |
| 2.5 | Three-sheet labelled stack | Six pages in order, 1F to 3B. The last sheet must be fed fully (the iX500's "empty sensor is not the end" rule) |
| 2.6 | Long page / receipt over 373 mm | See "Long pages" below |
| 2.7 | Two slips side by side | One whole-width image (iX500), or two images in one feed (iX100) |
| 2.8 | Feeder empty when Scan is tapped | A clear `scanEnded` error, with the feeder bit checked first; the scanner is not left busy |
| 2.9 | Jam and double feed | Force them gently: a folded corner, two stuck sheets. The sense is decoded (`SCSISense`); the job ends; the scanner recovers without a power-cycle, or record that it needs one |
| 2.10 | Stop mid-stack | `IX1500Scanner.stopAfterCurrentSheet()`. **Checked 2026-12-06 from an iPhone (5.4):** the sheet in hand came back whole on both sides, no further sheet was fed, the job ended and the next scan was normal. Not yet checked: whether a sheet already being picked is left ready (none was seen half-fed) |
| 2.11 | Job size limit | A test like `VENS.maximumSheetsPerJob`; check the one-byte image index with a stack of about 20 sheets, not 128 |
| 2.12 | Provenance | `ScanProvenance` on an iX1500 page names the model and firmware (unit test plus one real page) |

### Long pages (2.6)

How the iX1500 does pages longer than its automatic size is not known. On the iX500 a 3-second hold of the Scan
button asks for a long page (hardware status byte 4 `21` after the notice), and the client must then send
`PageSize.longPage` (863 mm) or the page is cut at 373 mm. The iX1500's manual offers long pages, but its Scan button
is on the touch panel, so the gesture and what reaches the host may differ. What is already known: in the iOS app's
scan `D4` asked for a height of `0x45A4` (377 mm, not the iX500's automatic `0x44DC`), and a plain press read `C2`
byte 4 `01`, as on the iX500.

| # | Step | Pass / record |
|---|---|---|
| 2.6a | Hold the panel's Scan button 3 s and more, in `.scanButton` mode and from a tile, with `--trace` | Whether the panel shows anything; the notice (kind, bytes 16-47) and `C2` byte 4 against a press (`01`). If it matches the iX500 (`21`), `standby()` reads it the same way |
|  | **Result (2026-12-06):** in `.scanButton` mode a hold looks exactly like a press (the same notice, `C2` byte 4 `01` or `00` on a second try with a 5-second hold, the button never yellow). From our tile, a hold turned the button yellow and the first `C2` after the notice read byte 4 `21`, then `20`; a press read `01`. The `20` stayed until the next press, which read `01`. The tile reply (`0x0200`) was the same for both |
| 2.6b | A strip of paper about 600 mm long, pen marks at each end, scanned with today's settings | Cut at 373-377 mm (as the iX500), or whole |
|  | **Result (2026-12-06):** neither: a 752 mm receipt stopped with a jam (3/80/01) after about 37 cm of the front, twice, and no page was kept. `scansnip ix1500 listen --automatic-size` repeats it |
| 2.6c | The same with `PageSize.longPage` (now `IX1500Scanner`'s default) | Whole, upright, with both ends marked; and how the scanner reports a page over 863 mm (sense?) |
|  | **Result (2026-12-06):** the receipt came whole, both sides, in a JPEG of the window's 10192 lines (grey below); the image information gave 8880, and cutting the JPEG to it left the receipt alone. A normal sheet came at its own 1928 lines. A sheet over 863 mm not yet tried. **From an iPhone (demo app, one-button mode, a normal press):** the same receipt came whole on both sides at 2608×8888, cut with no grey below, in about 12 s; a short slip next came at its own 1392 lines |
| 2.6d | Capture the iOS app and ScanSnap Home scanning a long page | Their `D4` height and any other difference, if 2.6a-c leave doubt |

**Library (done, 2026-12-06):** `IX1500Scanner.Configuration.parameters` defaults to `PageSize.longPage`, since the
automatic size jams and one-button mode cannot see a hold; a hold on a tile is reported
(`Event.scanStarted(_, longPage: true)`) and always scans a long page; each side is cut to the image information's
lines (`IX1500Scanner.cutting`). Tests: `aLongPageIsCutToTheSheetsLength`, `aJPEGIsNeverLengthened`,
`scansAskForALongPageByDefault`, `aHeldScanAsksForALongPage`. Still open: a sheet over 863 mm (2.6c) and the iOS app's or Home's own long-page
bytes (2.6d).

## Phase 3: the panel and other clients

| # | Step | Pass / record |
|---|---|---|
| 3.1 | Profile limit | Write 30 tiles, then a 31st; record the answer, and have the library refuse above the limit (answers open question 2) |
| 3.2 | Icon IDs | Write tiles across `icon_id`; record which pictures exist beyond the letters A-Z (66-91) |
| 3.3 | `0x0810` | Whether it changes the shown tile at once (open question 1) |
| 3.4 | Panel timeout | Tap Scan with our listener stopped; time it until "The device is not responding" (open question 6) |
| 3.5 | ScanSnap Home alongside | Home on the Mac or Windows holds its own user, and we switch users on the panel. Each side gets only its own tiles; record `0x11`-style "taken" notices if any. `owner` must report the holder correctly |
| 3.6 | The ScanSnap iOS app alongside | It scans while our user is chosen, and our listener recovers afterwards |
| 3.7 | Removing a user | Capture Home removing a computer (phase 4), add `IX1500Scanner.removeUser()` with tests, and check that the panel loses only that user |

## Phase 4: captures of ScanSnap Home (needed before new code)

Use the Windows PC with Wireshark, or `tcpdump` on the Mac (the maintainer runs `sudo`). Captures hold the
serial and password: keep them in `captures/`, and only decode them with `scansnip decode-usb` or by hand.

1. **Power-off:** Home's automatic power-off setting for the iX1500 over Wi-Fi. The iX500's `E6` closed the
   connection, so look for a JSON call on `0x41` or another CDB. Then add a read-only call first, and a write
   behind a yes.
2. **Wi-Fi setup over Wi-Fi:** whether control command `0x40` (the iX100's `WiFiTool`) answers. Try a read only:
   it may return the network key, so print shapes only.
3. **Scan settings:** the quality byte for 150, 200 and 600 dpi, and grey and black-and-white, if 2.1 or 2.2 needs it.
4. **Removing a user** (for 3.7).

## Phase 4a: the ScanSnap iOS app's one-button mode

When the ScanSnap Home app on an iPhone connects, the panel shows no tiles for it, only one large Scan button. A
phone app has no use for tiles (they name settings and destinations a computer applies), so this is the mode an
iOS client of this library wants. **Captured 2026-12-06:** it is a mode-1 registration with the phone's name and
no host ID, no JSON calls, and the iX500's scan sequence; see "The ScanSnap iOS app" in
`docs/PROTOCOL-iX1500-WiFi.md`. **Built and checked from a Mac the same day** (`Configuration.Mode.scanButton`,
`scansnip ix1500 listen --scan-button`): one marked slip, both sides, at 300 dpi, with ScanSnap Home's user chosen.
Left to check: from our own iOS app (phase 5), and other resolutions in this mode (phase 2).

**Capture** (iPhone on USB, as for the iX100 iOS-app capture in CLAUDE.md): `rvictl -s <UDID>`, then the
maintainer runs `sudo tcpdump -i rvi0 -s 0 -w captures/ix1500-ios-<step>.pcap`. One capture per step:

1. The app adding the iX1500 for the first time (the scanner's user list before and after: `scansnip owner`).
2. The app connecting again later, with another user chosen on the panel, and the panel switching to it.
3. The big Scan button pressed, one blank sheet with a pen mark scanned.
4. The app sent to the background and brought back; then quit, and the panel switched back to ScanSnip.

**Questions the captures answer** (hypotheses to check, not facts):

- Whether the phone's `conn_user` entry differs from a computer's: `select.kind` (1 for a computer so far), `app_ver`,
  `prof_stat`, `icon_id`, `host_id` (zero, as for the iX500's mobile registrations?).
- Whether registration differs: `0x11`'s flag and body (the iX500's mobile registration is reserve mode 1 with a
  zero host ID), the `0x0210` announce's `function_level`, and whether it writes any profiles at all (the earlier
  profile group with an empty `user_name` may be a phone's).
- What the Scan press sends: the same kind 1 notice, and whether the app asks `0x0200` (there is no tile to name).
- Where the scan settings come from (the app's own `E9`/`D4`, as Home's window scan sends them), and how the app
  ends: `0x12` only, or `0x0410`.

**Library:** `IX1500Scanner.Configuration.mode` (`.panelUser`, today's computer user, or `.scanButton`, the
phone's); in `.scanButton` mode `standby()` registers in mode 1, writes nothing and scans with
`Configuration.parameters` on each press. Tests replay the captured byte layouts (built by hand, no capture in the
repo). Check from a Mac first, then the iPhone (phase 5). If the one-button mode works from a Mac too, document it
as the simple choice for any app that sets its own scan settings.

## Phase 5: iPhone and iPad (Wi-Fi)

**Code gap:** the demo app (`Examples/ScanSnipDemo`) only drives `WiFiScanner`. Add an iX1500 path:

- `locate(wiFiProtocols: [.vens, .ssnr])`;
- if it finds an `.ssnr` scanner: `IX1500Scanner` with an identity in the keychain, `addUser` on first run (as a
  `.scanButton` user once phase 4a lands), then `standby` and pages.

| # | Step | Pass / record |
|---|---|---|
| 5.1 | Discovery on iOS | The iX1500 is found by broadcast, and by subnet sweep when broadcast is refused. **2026-12-06:** found at its remembered address (iPhone, iOS 27); search not yet run |
| 5.2 | Add a user from the iPhone | Its own identity; the panel shows a second ScanSnip user, distinct from the Mac's. In one-button mode no user is added: the panel showed the one-button screen with the device's name ("iPhone", as iOS reports it) |
| 5.3 | Scan from its tile, app in front | Phase 2.5's stack arrives in order. A long receipt came whole (2.6c). **2026-12-06, one-button mode:** a three-sheet stack came as six pages (both sides of each, 300 dpi colour JPEG, 2608 wide) in about 6 s, in the order fed; the app stood by again, and quitting it gave the panel back to the computer chosen before. Twenty sheets in about 20 s, in order |
| 5.4 | Background | **Passed 2026-12-06:** a 30-plus-sheet stack, the app sent to the background at the first sheet with 29 s left. It kept scanning (about 2 s a sheet, against 1 s in front); at 15 s left it asked to stop, finished the ninth sheet, ended the job 2 s later and released the scanner, and the panel went back to the computer chosen before |
| 5.5 | iPad | Not planned (2026-12-06): Wi-Fi on the iPad runs the iPhone's code. Over USB see 6.8 |

## Phase 6: USB (once the scanner is plugged into the Mac)

Ask before plugging it in. Then go step by step:

| # | Step | Pass / record |
|---|---|---|
| 6.1 | Enumeration | `system_profiler SPUSBDataType`: product ID `159F` (still unchecked), interfaces and endpoints. **2026-12-06:** `04C5:159F` "ScanSnap iX1500", USB 3, one vendor-class interface (`FF/FF/FF`) with two endpoints and no driver attached, as on the iX500; plugged straight into a Mac |
| 6.2 | Identify | A one-off read-only run with `supportsUSB` forced on: INQUIRY, the limits page, hardware status. **2026-12-06 (firmware AB00):** all answered as on the iX500: `FUJITSU ScanSnap iX1500`, 50 to 600 dpi, 8.71 × 118.63 in, colour, grey and line art, duplex. Hardware status byte 3 bit 7 is the feeder sensor (set while empty, cleared with a sheet in); byte 16 read `80`, as over Wi-Fi with no client |
| 6.3 | Capture Home for Windows over USB | Its find, scan and Wi-Fi setup sequences, as `docs/CAPTURING-USB.md` describes for the iX500. **2026-12-07 (Home 4.2 for Windows, `docs/CAPTURING-iX1500-USB.md`):** connecting, a tile scan, a hold, quitting, a user switch, a profile added and deleted, window scans at 600 dpi and in grey, the Wi-Fi tool's reads. The panel commands are the Wi-Fi JSON calls inside `SETUP PROF INFO`, with MODE SELECT page `2C` around each step; a tap or hold shows in `C2` byte 4; the scan is the iX500's sequence with pages `2C 3A 2F 2B` first; a long page uses a longer window than `USBScanner`'s. Details in `docs/PROTOCOL-iX1500-WiFi.md`, "Over USB". Home has no black and white and no power-off setting for the iX1500 |
| 6.4 | Scan | If the iX500's USB path (`FujitsuUSBiX500`) matches the capture: turn on `supportsUSB`, and check both sides, sizes and page order. If not, write the model's own sequence. **2026-12-06, without a capture:** the iX500's sequence unchanged (`USBScanner` with the model allowed and given the iX500's duplex JPEG path, a local change not committed) scanned a marked slip on both sides at 150 dpi (1304 wide, 696 lines from the 16-byte page size), then three sheets labelled 1F/1B to 3F/3B at 300 dpi (2608 wide): six pages in the order fed, upright, each cut to its sheet. The job ended with 3/80/03, as on the iX500. **2026-12-08 (Mac):** 600 dpi (5224 wide), grey and black and white made on the device (150 dpi), three marked slips each: six pages in order, each cut to its sheet, without the pages `3A 2F 2B` Home sends first. `--sheets 1` with a stack: the first sheet both sides, then halt and cancel; the status then read a sheet held at the feed (byte 2 bit 7) and the rest still in the feeder. A 752 mm receipt from `scan` came cut at 2224 lines (376 mm, the image information's length too), with no jam; from a hold on our tile (`usb listen --identity --scan`) it came whole, 4440 lines of the 863 mm window. Not yet: whether the sheet left at the feed scans normally next, a sheet over 863 mm. **Library (2026-12-06):** `supportsUSB` is on and `USBScanner` gives the iX1500 the iX500's sequence; `standby()`, the setup writes and `setPowerOff` throw `unsupportedModel` on it |
| 6.5 | Pairing / host table | Whether `CLR`/`REG HOSTID` apply, or the iX1500 pairs only through its panel users. **2026-12-06:** the read (`scansnip usb hosts`) answered in the iX500's layout: 24 bytes, one host. No write tried |
| 6.6 | Wi-Fi setup over USB | `SETUP NET CMD` reads (secrets as shapes only); then the MAC at 304 against discovery's at 28 (`readWiFiMACAddress`). **2026-12-06:** the reads answered with setup version `03.03` (the iX500's is `02.02`) and the iX500's sections, with more in `[system]`: `AutoLogin*`, `AdminPassword`, `MaintePassword`, `ProfileID`, `UserID`, `GuiInformation`. `[conn] ReadyNotificationPort` is 53220, the notice port seen over Wi-Fi. The MAC at 304 matched discovery's, so `scansnip usb mac` found the same scanner on Wi-Fi. The decoded `PwdCode` (4 characters) is not the serial's last four; Wi-Fi registration sends no password on this model anyway. Whether the iX500's key decodes this model's secrets is not checked |
| 6.7 | Rename, power-off, Scan button over USB | Read-only first; each write behind a yes. **2026-12-06:** `GET POWOFF TIME ` read 4 h (`10 00`), which matches the panel's own setting ("After 4 hours"). **Scan button: not reached by polling.** `scansnip usb listen` saw a sheet go in (byte 3) but no press: with no host holding a panel user, the panel showed ScanSnap Home's user (Home closed) with its tiles, Scan greyed out and "The device is not responding". So over USB, as over Wi-Fi, a host must take a panel user before Scan works. ScanSnap Home does it over USB: its helper `SshResident` calls the iX1500 "Iris" (`SSDevCtlIris`), has `saveScannerProfilesViaUSB`, `DoGetProfileInfo` and `DoProfileConfiguration` for USB as well as Wi-Fi, and the diagnostic names `SETUP PROF INFO`, `CONF DATA READ`/`SEND`/`SAVE` and `EXEC APP FUNC`. Their framing needs a capture (6.3). The panel's settings also have "Display of profiles": selected user (the default), all users, or connected user |
| 6.9 | The panel over USB with our code | `USBScanner`'s panel calls (2026-12-07, from the captures; tested only against a simulator). Quit ScanSnap Home first. In order, each write behind a yes: **a.** `scansnip usb panel --identity <file> --trace` (read only: is `0x0100` answered without `0x0700` and the announce first?). **b.** `usb panel --add-user` with a new identity, or the one `ix1500 add-user` made over Wi-Fi (then it reports already added). **c.** Choose that user on the panel, `usb listen --identity <file> --scan --trace`: are the tiles written, does Scan turn active, does a tap read `01` in byte 4 and `0x0200` name the tile, and does a marked sheet scan? **d.** A hold (long page); a second tap (does byte 4 go back to `00`, or stay `01` and hide the next tap?); another user chosen and back; Ctrl-C (`0x0410`, `2C 07`: does the panel show the user greyed, as after Home quits?). Unknown: whether `0x0210` switches the panel to our user, as it seemed to for Home. **2026-12-08 (Mac, firmware AB00):** a, c and d done with the user `ix1500 add-user` had made over Wi-Fi (so b, the USB add, is still not run): the read answered alone; the announce did not switch the panel; choosing the user wrote its tile (Scan active); two taps and a hold scanned marked slips at 150 dpi, both sides; byte 4 went back to `00` after each scan (it had read `20`, left from an earlier hold, before the run); Ctrl-C let go. **b, 2026-12-08:** `usb panel --add-user` with a new identity: `0x0700`, the announce, a read, the `0x0110` write (1.5 s) and a read all answered, and the read after it listed the new user; the chosen user and its tile stayed as they were. **h, 2026-12-08 (iPad):** on an iPad Pro (M1) through the driver (the demo's `ScanSnipDemoUSB`, 2026-12-08): its own user added (2.4 s), its tile written 3 s after the user was chosen, a tap scanned a marked slip at 150 dpi, both sides, and again after another user was chosen and back; going to the background let go of the panel at once (Scan greyed), and the user was removed (2.1 s). While another user (ours from the Mac) was chosen, Scan was already active on the panel once the iPad stood by; a tap there was not tried. **i, 2026-12-08:** choosing a user from the host: an unchosen user of ours wrote the list read back with only `conn_user.select` changed to it; the scanner refused the write (0.2 s) and the chosen user stayed, so only the panel chooses. **g, 2026-12-08:** during `usb listen --identity --scan`, another user chosen on the panel and then ours: both switches seen, our tiles written again 3 s after (the write 1.5 s), and a tap then scanned a marked slip, both sides. After Ctrl-C our user showed greyed, "The device is not responding", as after Home quits. **e, 2026-12-08:** `usb panel --remove-user` on the user b added, another user chosen: the same calls as b with the list written back without it; the read after it no longer listed the user, and the chosen user and its tile stayed (the whole run 2.2 s). **f, 2026-12-08:** `usb panel --update-user` on a new user, another user chosen: the name and colour written (the same calls as b, no read after), the read showed both; a second run wrote nothing. The chosen user's tile write is `standby`'s, checked in c |
| 6.8 | iPad over USB | A driver personality for `159F` in `Drivers/ScanSnipUSBDriver/Info.plist`; raise `SCANSNIP_DRIVER_VERSION`. **2026-12-06 (iPad Pro 12.9-inch M1, iPadOS 27, driver 32):** personality `ScanSnapIX1500` added; the driver matched the iX1500, info answered in 872 ms, and three marked sheets at 300 dpi came back as six pages in order, upright (23 MB in 15.8 s, the last 10 s the wait for another sheet). **The first try lost sheet 3:** the iX1500 picks the next sheet while reading one, so after sheet 2 the feeder read empty (status `00 00 80 80`: byte 2 bit 7 a sheet already picked) and the feed that ended the job pushed sheet 3 out unscanned. The panel then stayed on its scanning screen (a spinner and the sheet count) until the next scan ended cleanly. `USBScanner` now takes byte 2 bit 7 as paper on the iX1500, and when the wait for another sheet runs out feeds once more (3/80/03 ends the job); with that, all three came. The panel's sheet count ran on from scan to scan (9, then 10-12), as over Wi-Fi before `SSNR.startJob`; no USB equivalent is known |

## What each step adds to the library

A step is done when its result is in the library, not only in these notes: an API, a refusal with a reason, or a
documented "stays unsupported". Each line below lands with a Swift Testing check and a `scansnip` command or flag.

| Step | Library change |
|---|---|
| 1.1, 1.4 | `SSNR.PanelState` cases for every byte-16 value seen, and a parser for the 53220 notice if it carries anything; `IX1500Scanner.Event` reports the panel state |
| 1.3 | `readInfo()` names the `D9` counters it understands |
| 1.5 | `Configuration.heartbeatInterval` and the reconnect logic set from the measured lifetime |
| 2.1, 2.2, 2.4, 2.6 | `SSNR.parameterBlock` covers every resolution and colour mode the scanner honours; an iX1500 `invalidReason` refuses what it does not (and blank-page removal where it hangs); long pages as on the iX500 |
| 2.3, 2.5, 2.7 | `standby()` scans front-only, stacks and side-by-side slips as the hardware does, kept in an iX1500 sibling of `SimulatedScanner` |
| 2.8, 2.9 | Feeder empty, jam and double feed reach the caller as `ScannerError`s with the job ended |
| 2.10, 5.4 | `IX1500Scanner.stopAfterCurrentSheet()`: done 2026-12-06, checked from an iPhone in the background |
| 2.11 | The iX1500's sheets-per-job limit, enforced |
| 2.12 | `ScanProvenance` for iX1500 pages |
| 3.1, 3.2 | `SSNR.PanelProfile` refuses more profiles than the limit; icon IDs as named constants |
| 3.3 | `IX1500Scanner.showProfile(_:)` (`0x0810`) if it takes effect |
| 3.4, 3.5, 3.6 | `standby()` events for another client taking the scanner, and for the panel giving up |
| 3.7 | `IX1500Scanner.removeUser()`, `scansnip ix1500 remove-user`: done 2026-12-06 (with `updateUser()`) |
| 4.1 | iX1500 power-off read, then write (`scansnip power-off` stops refusing it) |
| 4.2 | `readNetworkSetup` for the iX1500, if `0x40` answers |
| 4a | `Configuration.Mode.scanButton` (above): done 2026-12-06 |
| 5 | The demo app's iX1500 path |
| 6.9 | `USBScanner.Configuration.panelUser`, `readPanel()`, `addPanelUser()` and `standby()` on the iX1500: written 2026-12-07 from the captures; all three checked 2026-12-08. `updatePanelUser()` and `removePanelUser()` (the Wi-Fi update's and removal's lists sent with the USB write): checked 2026-12-08 |
| 6 | `supportsUSB` for the iX1500: done 2026-12-06 (scans; the setup writes refused; `standby()` needs a panel user, 6.9). The driver personality: added and checked on an iPad, 2026-12-06 |

## When it is done

- The developer guide's supported-models row and stored-settings table say what each path does.
- ROADMAP's iX1500 column has no "not yet checked" left, or says why it stays unchecked.
- `docs/PROTOCOL-iX1500-WiFi.md` has its open questions answered or moved into this plan's findings.
- Every new byte layout has a Swift Testing check, broken once to watch it fail.
- `SimulatedScanner`, or a sibling for the iX1500, keeps any new rule learned on hardware.
