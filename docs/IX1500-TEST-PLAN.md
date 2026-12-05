# iX1500: plan for testing what is left

As of 2026-12-06 the iX1500 (firmware AB00) works over Wi-Fi from a Mac. These are checked:

- discovery;
- `readInfo` and `readStatus` without registering;
- adding our own panel user and choosing its colour;
- writing its tiles and scanning both sides at 300 dpi from a tile.

USB, power-off and Wi-Fi setup are refused, and nothing has run from an iPhone or iPad yet. This plan covers every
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
| 2.6 | Long page / receipt over 373 mm | Not cut short; find out whether it needs `PageSize.longPage` as on the iX500 |
| 2.7 | Two slips side by side | One whole-width image (iX500), or two images in one feed (iX100) |
| 2.8 | Feeder empty when Scan is tapped | A clear `scanEnded` error, with the feeder bit checked first; the scanner is not left busy |
| 2.9 | Jam and double feed | Force them gently: a folded corner, two stuck sheets. The sense is decoded (`SCSISense`); the job ends; the scanner recovers without a power-cycle, or record that it needs one |
| 2.10 | Stop mid-stack | `IX1500Scanner` has no `stopAfterCurrentSheet()` yet. **Code gap:** add it as `WiFiScanner` has it, then check that the sheet being read is ejected and the job ends |
| 2.11 | Job size limit | A test like `VENS.maximumSheetsPerJob`; check the one-byte image index with a stack of about 20 sheets, not 128 |
| 2.12 | Provenance | `ScanProvenance` on an iX1500 page names the model and firmware (unit test plus one real page) |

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

## Phase 5: iPhone and iPad (Wi-Fi)

**Code gap:** the demo app (`Examples/ScanSnipDemo`) only drives `WiFiScanner`. Add an iX1500 path:

- `locate(wiFiProtocols: [.vens, .ssnr])`;
- if it finds an `.ssnr` scanner: `IX1500Scanner` with an identity in the keychain, `addUser` on first run, then
  `standby` and pages.

| # | Step | Pass / record |
|---|---|---|
| 5.1 | Discovery on iOS | The iX1500 is found by broadcast, and by subnet sweep when broadcast is refused |
| 5.2 | Add a user from the iPhone | Its own identity; the panel shows a second ScanSnip user, distinct from the Mac's |
| 5.3 | Scan from its tile, app in front | Phase 2.5's stack arrives in order |
| 5.4 | Background | A scan started and then backgrounded finishes within the ~30 s budget, or stops cleanly; needs 2.10 |
| 5.5 | iPad | 5.1 to 5.3 on the iPad Pro |

## Phase 6: USB (once the scanner is plugged into the Mac)

Ask before plugging it in. Then go step by step:

| # | Step | Pass / record |
|---|---|---|
| 6.1 | Enumeration | `system_profiler SPUSBDataType`: product ID `159F` (still unchecked), interfaces and endpoints |
| 6.2 | Identify | A one-off read-only run with `supportsUSB` forced on: INQUIRY, the limits page, hardware status |
| 6.3 | Capture Home for Windows over USB | Its find, scan and Wi-Fi setup sequences, as `docs/CAPTURING-USB.md` describes for the iX500 |
| 6.4 | Scan | If the iX500's USB path (`FujitsuUSBiX500`) matches the capture: turn on `supportsUSB`, and check both sides, sizes and page order. If not, write the model's own sequence |
| 6.5 | Pairing / host table | Whether `CLR`/`REG HOSTID` apply, or the iX1500 pairs only through its panel users |
| 6.6 | Wi-Fi setup over USB | `SETUP NET CMD` reads (secrets as shapes only); then the MAC at 304 against discovery's at 28 (`readWiFiMACAddress`) |
| 6.7 | Rename, power-off, Scan button over USB | Read-only first; each write behind a yes |
| 6.8 | iPad over USB | A driver personality for `159F` in `Drivers/ScanSnipUSBDriver/Info.plist`; raise `SCANSNIP_DRIVER_VERSION` |

## When it is done

- README's supported-models row and the stored-settings table say what each path does.
- ROADMAP's iX1500 column has no "not yet checked" left, or says why it stays unchecked.
- `docs/PROTOCOL-iX1500-WiFi.md` has its open questions answered or moved into this plan's findings.
- Every new byte layout has a Swift Testing check, broken once to watch it fail.
- `SimulatedScanner`, or a sibling for the iX1500, keeps any new rule learned on hardware.
