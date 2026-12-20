<!--
Copied from ScanSnack (https://github.com/elte0/scansnack), docs/protocol-ix500.md at commit cf3464f,
MIT licence, Copyright (c) 2026 elte0. Only the links were changed to point back to ScanSnack. Module
paths such as `src/scansnap/...` refer to ScanSnack's Python code; this package's port is
Sources/ScanSnipProtocol/VENS*.swift. The "Findings from open-scansnap" section near the end was added by
scansnipswift and corrects parts of the copy; corrections found on hardware go in the "Notes from
scansnipswift" section at the end, so the copy stays comparable with upstream.
-->

# ScanSnap iX500 Wi-Fi Protocol

> **Summary.** The iX500 speaks an older dialect of the [iX1500 protocol](https://github.com/elte0/scansnack/blob/cf3464f/docs/protocol-ix1500.md):
> the same ports and TCP framing with the magic `VENS` instead of `ssNR`, a short registration that
> carries an encoded password, no users or profiles, and UDP notifications for the Scan button, power
> off and power on. Pages arrive as color JPEGs; gray and other conversions happen on the host.

This is the single source of truth for the iX500 protocol; the [overview](https://github.com/elte0/scansnack/blob/cf3464f/docs/protocol.md) lists the other
models and what they share. Code: `src/scansnap/adapters/ix500/`, on top of the shared
`src/scansnap/adapters/scansnap_wifi/`. Guesses are marked `UNVERIFIED` here and `# UNVERIFIED:` in the code.

## Sources

| Source | Content | Public |
|---|---|---|
| Captures | ScanSnap Home 4.1.0 with an iX500 (firmware 0U00): start-up, registration, scans, Scan button, power cycles | no (they contain scanned documents) |
| Live tests | this client against the same iX500 on macOS | no |
| Live tests, second device | this client against another iX500 (firmware 0M00) that a second computer with ScanSnap Home also uses, over USB and Wi-Fi | no |
| Static analysis | ScanSnap Home's iX500 Wi-Fi code: parameter blocks, page sizes, password encoding | – (only facts and constants, no code) |
| Third-party write-up | [bramheerink/scansnap](https://github.com/bramheerink/scansnap), commit `5706688` (GPL-2.0) | yes |

Values below use example addresses and serials. The static analysis was done for interoperability only
(see the [disclaimer](https://github.com/elte0/scansnack/blob/cf3464f/docs/disclaimer.md#how-the-information-was-obtained)).

The third-party write-up agrees on the ports, the `VENS` framing, the discovery reply and the scan sequence.
Where it differs, this write-up follows the captures: its registration table puts date, host ID and time
zone at body offsets 48, 56 and 64, but the packet in its own code has them at 68, 76 and 84, as below;
and its 12-byte "pairing key" is the encoded factory password (four digits, three characters each).
No code was taken from it.

This is an independent interoperability project, not affiliated with PFU or Fujitsu. See the
[disclaimer](https://github.com/elte0/scansnack/blob/cf3464f/docs/disclaimer.md).

## Overview

| Channel | Transport | Purpose | Module |
|---|---|---|---|
| Discovery / heartbeat | UDP 52217 (scanner) | discovery, keep-alive | `discovery.py` |
| Control | TCP 53219, one connection per command | registration, name, status | `control.py` |
| Scan | TCP 53218 | SCSI tunnel | `scsi.py`, `scanner.py`, `info.py` |
| Button, power off | UDP 55265 (registered host) | notifications | `notify.py` |
| Power on | UDP 53220 (broadcast and registered host) | notification | `notify.py` |

No TLS. Integers are big-endian unless noted.

## TCP framing

As on the iX1500 with `VENS`: client header 32 B (`u32 length | VENS | u32 command | u32 0 | 6 B host MAC
| u16 0 | u32 0 | u32 0`), server header 16 B (`u32 length | VENS | u32 0 | u32 status`), a 16 B greeting on
connect. The extra field that carries the host IP on the iX1500 scan channel is 0 on the iX500.

**One client at a time:** a second connection to 53218 is accepted but gets no greeting until the first
one closes (observed live with the client's C2 poller connected). The client pauses its poller before a
scan or registration.

**The header MAC is the session identity.** The scan channel only answers frames whose MAC is the one that
sent the last registration; other MACs get the connection closed. The client therefore sends the real MAC
of the interface that reaches the scanner, as ScanSnap Home does.

## Discovery and heartbeat (UDP 52217)

The probe is the iX1500 layout with tag `VENS`, seq 0, flag 0x0010. `ssNR` and `V2ss` probes are not
answered. Reply, 132 B:

| Offset | Content |
|---|---|
| 0 | `VENS` |
| 8 | u16 interface version (6 on firmware 0U00, 4 on 0M00), u16 device type (0x30) |
| 12 | `ffffffff` |
| 16 | scanner IP |
| 20, 24 | u32 scan port 53218, u32 control port 53219 |
| 28 | scanner MAC |
| 36 | u32, 4 while a host is registered, 1 right after power on or after the USB cable was unplugged, 2 while connected over USB (UNVERIFIED: state) |
| 40 | name, 64 B, e.g. `iX500-A0XX012345` (model and serial) |
| 104 | model, 16 B, `ScanSnap iX500  ` |
| 120 | IP of the registered host |
| 124 | 8 B host ID of the registered host |

The client ignores replies whose embedded IP differs from the sender.

Heartbeat: `VENS`, seq 1, flag 0x1000 from UDP 55264, three probes about 0.5 s apart every ~30 s.
The scanner answers each with 12 B `VENS 8001 0000 0000`.

## Registration (control 0x11)

ScanSnap Home sends it at start-up and after every power-on notice. Frame 0x80 B, body 96 B:

| Offset | Content |
|---|---|
| 0 | u16 interface version (from discovery), u8 0x1e (scanner timeout), u8 0 |
| 4 | u32 reserve mode, 0 |
| 8 | u32 1 if a password follows |
| 12 | host IP |
| 16 | u32 notification port 55265 |
| 20 | 48 B encoded password, ASCII digits |
| 68 | u16 year, u8 month, day, hour, minute, second, 0 (local time) |
| 76 | 8 B host ID |
| 84 | i32 time zone bias in seconds (−UTC offset), only for interface version > 3 |

Reply 20 B: `u32 length | VENS | i32 status | u32 | u32 0`. On firmware 0M00 the u32 at 12 is
`0x00040000` in every reply, accepted or not (UNVERIFIED: the interface version). Statuses seen live:

| Status | When |
|---|---|
| 0 | accepted |
| −2 | registration without the password |
| −3 | wrong password |
| −4 | the scanner is in use by another host, over USB or Wi-Fi |
| −7 | host ID that is not in the scanner's host table |

−4 was seen in two situations. While the scanner was connected over USB to another computer, discovery
showed state 2 and no registered host (0.0.0.0); after unplugging the cable it showed state 1 and the next
registration was accepted. After a power cycle, ScanSnap Home on that computer registered over Wi-Fi
first; discovery showed state 4 with that computer's IP, and every registration was answered −4 for over
a minute. A `D6` release on the scan channel, with this client's MAC or the other host's, did not help:
the scanner sends the greeting and closes the connection without a reply. The third-party write-up names
−3 "unknown pairing key" and −4 "session busy / stale session", which matches.

UNVERIFIED: −1, −5 and −6 (ScanSnap Home knows −1 to −7); whether −4 needs ScanSnap Home running on the
USB host, and when a host registered over Wi-Fi stops blocking others.
The scanner also accepts the iX1500's 352 B body (header `01 00 1e 00`) once the password field is set;
the client sends the 96 B body ScanSnap Home sends.

Password encoding: for each character `c` at position `i`, `"%03d" % (ord(K[i]) + ord(c) + 11)` with
`K = "pFusCANsNapFiPfu"` (at most 16 characters). The factory password is the last four digits of the
serial number, which the scanner announces in its discovery name. The client derives it from that name
and asks the user for the password when the scanner answers −2 or −3. UNVERIFIED: whether a scanner
renamed in ScanSnap Home still announces `iX500-<serial>`; if not, the factory password cannot be derived
from discovery.

The registration does not write the scanner's host table; on the iX500 that table is only written over
USB by ScanSnap Home's Wi-Fi setup, and a host ID missing from it is rejected (−7). The client therefore
reuses the host ID the scanner reports as registered (discovery offset 124) on its first run.

Other control commands: 0x13 returns the name (64 B), 0x30 a u32 status (3 observed on AC power).

## Notifications (UDP, 48 B)

`u32 0x30 | VENS | u32 event | u32 0 | u8 counter at 16`, each sent three times about 0.5 s apart.

| Event | Port | Trigger | Extra |
|---|---|---|---|
| 0x01 | 55265, registered host | Scan button | |
| 0x10 | 55265, registered host | lid closed | |
| 0x21 | 53220, broadcast and registered host | lid opened (~10 s later) | scanner IP at 20, MAC at 24 |

The counter restarts at 1 after power on. ScanSnap Home answers a power-on notice with discovery and a
new registration within a second. Port 53220 is configurable on the scanner ("Port number for startup
notice" in ScanSnap Home).

## Scan sequence (TCP 53218)

SCSI framing as on the iX1500, without the host IP in the extra field:

```
C2                  hardware status (0x20 B)
D5 00 00 00 08 08   open session (8 B out, 8 B in)
D8                  start
E9                  window (32 B)
D4                  scan parameters (80 B)
C2, 03
per sheet:
  E0                feed; CHECK CONDITION with sense 3/80/03 = feeder empty, 3/80/01 = jam
  28 00 00 02 00 00 30 00 00 00 <n>   00   front JPEG, CHECK CONDITION + EOM
  03
  28 00 00 02 00 80 30 00 00 00 <n+1> 00   back JPEG
  03
  28 00 80 00 00 80 00 00 20 00 <n+1> 00   image info (width, max height, width, height, dpi x, dpi y)
  C2
D6                  release, on a new connection
```

`n` counts images (0, 2, 4 …). Each read returns the image index and a chunk number, then a whole JPEG
(one read per side at 300 dpi color). The iX500 always reads both sides; simplex drops the back. Pages
arrive rotated by 180° and cover the whole scan area.

## Scan parameters

`D4` data = 32 B parameters + 48 B window descriptor. The color/300/auto block is byte-identical to the
captures; the rest follows ScanSnap Home's iX500 code.

| D4 byte | Value |
|---|---|
| 1 | 3 |
| 2, 3 | 1 for automatic page size (and long page), else 0 |
| 4 | multifeed detection: 0 off, 0xd0 ultrasonic |
| 6 | 0xc1 |
| 7, 9, 11, 12 | 0x80 |
| 8 | 0x80; 0xe0 makes the scanner drop blank sides (scansnipswift, 2026-11-30) |
| 10 | 0x90 at 300 dpi, else 0x80 |
| 13 | 0x80 at 600 dpi, else 0 |
| 31 | 0x30 |
| 32 | `00 10` |
| 34, 36 | u16 dpi x, y: 150, 200, 300 or 600 |
| 38, 39 | 5, 0x81 |
| 40 | JPEG quality: 5 at 150/200, 0 at 300, 0x0a at 600 |
| 42, 46 | u32 width, u32 height in 1/1200 inch |
| 50 | 4 |

`E9` data: `u16 dpi x | u16 dpi y | u32 width | u32 height | 05`, padded to 32 B.

| Page | Width | Height |
|---|---|---|
| auto | 0x28d0 | 0x44dc |
| A4 | 0x26c1 | 0x36d0 |
| Letter | 0x27d8 | 0x3390 |
| Legal | 0x27d8 | 0x41a0 |
| B5 | 0x2196 | 0x2f6e |
| A5 | 0x1b50 | 0x26c1 |
| B6 | 0x179f | 0x2196 |

Color mode is not a scanner parameter: the iX500 returns color JPEGs and ScanSnap Home converts to gray
or black and white on the host, as it also crops, deskews and drops blank pages. (scansnipswift confirmed the
blank pages over USB on 2026-11-30, and found that over Wi-Fi the scanner can drop them itself: see "Blank
pages: on the computer over USB, on the scanner over Wi-Fi".)

## Device info (read-only)

| Query | CDB | Reply |
|---|---|---|
| Counters | `d9 00 00 00 20 00` | u32 total pages, then two u32 (UNVERIFIED: pick and brake roller) |
| Firmware modules | `e7 00 00 00 00 00 00 50 00 00` | firmware (`0U00`), module versions |
| Serial | `e7 00 01 00 00 00 00 0c 00 00` | u32 number, then the letters around zero padding |
| Auto power-off | `e6 00 01 00 00 00 00 04` | 4 B; byte 0 the time in 15-minute steps, bit 7 for Never (below) |
| Battery save | `eb 00 01 00 00 00 00 04` | 0 (no battery) |

Not supported on the iX500 (sense 5/20/00): `dd` (read time) and the `dc` host-ID commands of newer models.

Firmware 0M00 also answers both `e7` queries and `eb` with sense 5/20/00; `d9` and `e6` work there
(three equal counters, `10 1e 00 00`). Its firmware is still in INQUIRY: revision `0M00` after the
product `ScanSnap iX500  `. The serial number is then only in the discovery name.

## Open questions

1. Negative 0x11 statuses −1, −5 and −6, the exact conditions of −4, and the control 0x30 status.
2. Images larger than one read (0x300000 B): the client repeats the read, never observed.
3. Labels of the second and third counters.
4. Sense texts other than 3/80/01 and 3/80/03.
5. The E6 power-off block: byte 0 is answered (see "ScanSnap Home's Scanner settings over Wi-Fi"); byte 1 (`0x1e`) is not.
6. The one-byte image index after 128 sheets in one job (the client wraps it at 256).
7. Discovery state 2: seen only while connected over USB; other meanings unknown.
8. Whether renaming the scanner changes its discovery name (offset 40) and so hides the serial number.

## Findings from open-scansnap

Facts from [thomergil/open-scansnap](https://github.com/thomergil/open-scansnap) (MIT), summarised from its
[`AGENTS.md`](https://github.com/thomergil/open-scansnap/blob/ac26f6f/AGENTS.md) and
[`openscansnap/discovery.py`](https://github.com/thomergil/open-scansnap/blob/ac26f6f/openscansnap/discovery.py)
at commit ac26f6f (2026-11-24). Its author tested them on an iX500 in November 2026; scansnipswift has not
yet repeated them. Where they differ from the sections above, they are the newer observation.

**Client MAC.** The scanner accepts any MAC in the frame header. A registration starts a reservation keyed
to that MAC, and a registration from another MAC gets −4 while it lasts. The real MAC is therefore not
needed: open-scansnap sends a locally administered MAC derived from the host's UUID, so two Macs never share
a reservation. (macOS reports `02:00:00:00:00:00` through `getifaddrs`; SystemConfiguration's
`SCNetworkInterfaceGetHardwareAddressString` gives the real address.)

**Reservation lifetime.** The scanner ends a reservation about 40 s after it began, whatever commands it
gets, unless heartbeats arrive (the discovery probe with 1 at offset 4, to UDP 52217). open-scansnap sends
one at least every 10 s; scan-channel traffic alone does not keep the reservation.

**Release.** Control command `0x12` on 53219, a bare 32-byte client frame with the MAC at 16, ends the
reservation; only the holder's release counts (ScanSnap Home's `SsSvcPCWIFITelReleaseScanner`). `D6` on
the scan channel ends the job, not the reservation.

**Host ID.** ScanSnap Home computes a Mac's host ID as its hardware address shifted left 16 bits, taken from
`en1` (else the first other `en1…` interface, else `en0`), and caches it in its preferences. The discovery
reply's host IP and host ID (offsets 120 and 124) named the connected Mac while one was connected; what they
show when none is connected has not been seen.

**Phones.** The ScanSnap iOS app uses the scanner's password, not the host table. How it registers is not
documented.

**Discovery.** ScanSnap Home sends three 32-byte probes: `VENS` (flag 0x0010), `ssNR` (0x0100) and `V2ss`
(0x1000, 1 at offset 4). The scanner ignores a probe without the client's IPv4 address at offset 8 but
answers one with no MAC at offset 12. Nothing authenticates a reply.

**Command names.** ScanSnap Home's `SsSvcPCWIFITel*` classes name the scan-channel commands: `D5` StartJob,
`D8` CancelRead, `E9` SetPreReadMode, `D4` SetParams, `E0` StartPaper, `D6` EndJob, `E6` PowerOffTime,
`E7` GetScannerInfo. scansnipswift's `VENS.Command` uses these names.

**Rejected commands.** Over Wi-Fi the firmware answers sense 5/20/00 to TEST UNIT READY, SET/GET WINDOW,
SCAN, OBJECT POSITION, SEND, MODE SELECT/SENSE, SEND/RECEIVE DIAGNOSTIC, SCANNER CONTROL and ENDORSER. It
accepts INQUIRY (and VPD page 0xF0), REQUEST SENSE, GET HARDWARE STATUS, READ and the vendor commands above.

**Wi-Fi setup and pairing over USB.** These work over USB only; ScanSnap Home's network calls for them do
nothing. Each is a SEND DIAGNOSTIC (`1D 00 00 LL LL 00`) carrying a 16-byte ASCII command, then RECEIVE
DIAGNOSTIC RESULTS (`1C`).

- Pairing: `CLR HOSTID ADATA`, then `REG HOSTID DATA ` followed by the 8-byte host ID and 8 zero bytes.
  Success when reply byte 0 & 0x7F is 0. Both ScanSnap Home and its Wi-Fi tool clear the table first, so
  pairing removes every other computer. open-scansnap's 2026-11-22 notes had read the table on hardware
  (`GET HOSTID LEN`, `GET HOSTID DATA`) but not yet written it. `REG` without `CLR` is refused, and so is a second `REG` after
  one: the table holds one computer (see "Notes from scansnipswift", 2026-11-30).
- Wi-Fi network: a `SETUP NET START ` … `SETUP NET END   ` session of `SETUP NET CMD   ` commands (opcode
  6: networks the scanner sees (its notes also name 3 for this); 7: the network it is set up for; 0x0A: setup version; 0x1006: SSID and
  security; 0x1003: IP; 0x1002: name and password). The scanner's Wi-Fi switch must be on (else 0x81). The
  passphrase is encoded like the registration password, with the iX500 key
  `aQweSrTywuIoppAsFdfGuhjkslZxCcvBAnmqNweRstyuNiopaAsdPfghajKlPzxc`. Opcodes 6, 7 and 0x0A were read on
  hardware; joining (0x1006) had not been sent as of those notes. Learn the byte layouts from our own
  captures and read-only probes, not from open-scansnap's GPL SANE fork.

## Notes from scansnipswift

What the iX500 does on real hardware, with the firmware version and date.

### Over USB: identifying it

Checked on 2026-11-30, firmware 0U00, from a Mac (macOS 27.2.1, `scansnip usb`) and in USB captures of ScanSnap
Home for Windows (2026-11-29):

- **Device:** vendor `04C5`, product `132B`, as the model table had it. On the Mac it linked at USB 3
  (5 Gb/s, `bcdUSB` 3.00); on the Windows laptop's port at USB 2 (`bcdUSB` 2.10). One vendor-specific interface (`FF/FF/FF`)
  with a bulk OUT and a bulk IN endpoint and no macOS driver attached, so `IOUSBHostChannel` opens it from a plain
  process, as with the iX100. ScanSnap Home must be quit first: its helper holds the interface.
- **INQUIRY** answers `FUJITSU`, `ScanSnap iX500`, `0U00`.
- **The limits page** (INQUIRY `F0`, `FujitsuUSB.VitalProductData`): 600 dpi basic and maximum, 50 dpi minimum,
  60 to 600 dpi as standard resolutions, 8.71 × 34.52 in at most (5224 × 20712 at 600 dpi), colour, grey and
  line art, a feeder and duplex. ScanSnap Home asks for it twice, with lengths `79` and `8B`; asking `90`
  (as `readInfo()` does) also works.
- **Hardware status (`C2`)** with the feeder empty: `00 00 00 80 00 01 00 00`, byte 16 `80`; with a sheet in the
  feeder byte 3 is `00`. So byte 3 bit 7 is set while the feeder is empty, as over Wi-Fi
  (`VENS.hopperHasPaper`). Byte 2 bit 7, the iX100's "sheet loaded" bit, stays clear: the iX500 has no
  loading step. Byte 16 bit 2 (ScanSnap Cloud's wait on the iX100) was clear.
- **What ScanSnap Home sends on finding it:** TEST UNIT READY, INQUIRY, the limits page, a short INQUIRY,
  SEND DIAGNOSTIC `FIRST READ DATE ` with the current date and time (a write this package does not send),
  the limits page again, SEND DIAGNOSTIC `DEBUG,E2T,RED   ` then RECEIVE DIAGNOSTIC of 255 bytes (meaning
  unknown), hardware status, MODE SELECT page `2C` with `00`, `01` and `06` (as on the iX100, where these end
  ScanSnap Cloud's wait), `GET POWOFF TIME ` (answered `10 1E`), then hardware status about once a second.

What ScanSnap Manager 7.2.70's files say about both models (consumables, capabilities, power settings,
Wi-Fi setup) is in docs/PROTOCOL-iX100-WiFi.md, "What ScanSnap Manager's files say"; it was not checked on
an iX500.

### Over USB: scanning

From USB captures of ScanSnap Home for Windows scanning a sheet (duplex colour, and grey front only), 2026-11-29,
then run by `USBScanner` from a Mac (macOS 27.2.1, firmware 0U00) on 2026-11-30. Home scans in **colour, both
sides, compressed by the scanner as JPEG** whatever the profile asks for, and makes grey and single sides on the
computer. The bytes are in `FujitsuUSB.DuplexJPEGWindow`.

1. MODE SELECT page `2C` with `04` and page `3A` with `80 11` when Home's scan starts (not sent by this package;
   not needed), `GET POWOFF TIME `, hardware status.
2. SEND DIAGNOSTIC `SET PRE READMODE` with the resolution twice and a fixed 8.85 × 14.34 in (`29 7C`, `43 32`
   in 1/1200 in), colour; TEST UNIT READY.
3. MODE SELECT pages `3C 00 80 00 C0`, `3A C0 00 00 00 80`, `38 D0`, `39 88`, `34` (zeros), `35 01 81`. Their
   meanings are not known; they differ from what this package sends the iX100.
4. SET WINDOW with two 64-byte descriptors, front (`00`) and back (`80`): width 5224 pixels at 600 dpi (the
   limits page's widest; 1304 at 150), about 14.86 in long, colour, 8 bits, **compression `81` (JPEG)** with an
   argument (`05` at 600 dpi, `07` at 150), then `C1 80 01 05`. Only the front has the custom paper size.
5. SEND gamma (data type `83`; Home's is a curve, this package sends a straight line) and SEND the JPEG
   quantisation tables (data type `88`, two 64-byte tables, which the scanner copies into each JPEG).
6. OBJECT POSITION feed, then SCAN with `00 80`. No feeder select (`F1 00`) or lamp on (`F1 05`), which the iX100
   path sends.
7. Reads of both sides, taking turns: READ with the side in CDB byte 5, 64 KiB at a time. Home first asks `F1 10`
   with the side and length (CHECK CONDITION 3/80/13 until that much is ready); READ itself answers 3/80/13
   the same way, so this package skips `F1 10`. A side's last read is CHECK CONDITION with sense key 0, end of
   medium and incorrect length, the information field giving how many of the bytes asked for are not image;
   reads after that give the same with all of them. The front and back end at different times.
8. READ data type `80`, 16 bytes: the window's width and length, then the sheet's (5224 × 8912, then
   5224 × 2848 for a 4.75 in sheet at 600 dpi). **Each JPEG's frame header gives the window's length**, so
   `USBScanner` writes the sheet's into it (`FujitsuUSB.settingJPEGHeight`); otherwise a decoder pads the page
   with grey. Home then reads data type `81` (8 bytes) and sends `F1 09`, neither understood nor needed.
9. For the next sheet: SET WINDOW again, feed, SCAN. With the feeder empty the feed answers 3/80/03, which
   ends the job; Home then sends page `2C` with `05`.

Checked from the Mac: colour at 150, 200 (2026-11-30, 1736 pixels across), 300 and 600 dpi, grey and black and
white (made from the JPEG), nine sheets in one job; the `fine` tables, which Home sent at 150, worked at 200 and
300. Not yet checked: the iX100 since `USBScanner` began each scan with INQUIRY to tell the models apart. **Pages come upright over USB**, the front window giving the side that faced the feeder
chute (over Wi-Fi too: see "Over Wi-Fi"). The hopper bit is the only sheet sensor
(`VENS.hopperHasPaper`).

**Stopping partway through a stack.** The scanner starts picking the next sheet while it reads one. A scan that
stopped with paper left and did not end the job was followed by a jam on the next scan, most likely of that
half-picked sheet: the Scan button flashed
orange, USB stopped answering, and the sheet had to be taken out and the scanner turned off and on. Halt
(`31 04`) then cancel (`F1 04`), as Scan's iX500 cancel does, ended it cleanly but ejected the half-picked sheet
unscanned. What Home sends to stop is not captured yet.

### Over USB: Wi-Fi setup and pairing, from ScanSnap Home

Decoded from four USB captures of ScanSnap Home for Windows and an iX500 (firmware 0U00): Home's Wi-Fi
settings opened and cancelled, and opened and applied with a different network, which also paired the Windows
computer (2026-11-29); then the same network applied again, and WPS started and cancelled (2026-11-30).
Nothing here has been sent by this package yet. Where a field's meaning is a guess, it says
so. Multi-byte numbers in the `SETUP NET CMD` header and replies are little-endian unless noted.

**The captures hold the network's name and key, the scanner's serial number (in `0x05`'s file and in the
`DEBUG,E2T,RED` reply) and the computer's host ID.** None of them is quoted here; placeholders such as
`<SSID>` stand in.

**Before and after.** Home first sends MODE SELECT page `2C` with `07` and page `3A` with `c0 11`, the pair it
sends when it quits (on the iX100 the first restarts ScanSnap Cloud's wait), then TEST UNIT READY. After
`SETUP NET END` it runs its usual find sequence again (see "Over USB: identifying it"), ending with page `2C`
`00`, `01`, `06`.

**Session.** SEND DIAGNOSTIC `SETUP NET START ` (16 bytes), then RECEIVE DIAGNOSTIC of 1 byte, answered `00`.
`SETUP NET END   ` is answered the same way. Pairing commands (`GET HOSTID …`, `CLR`, `REG`) were sent inside
the session, between `SETUP NET CMD` commands. Home ends the session after applying: in the re-apply capture
`SETUP NET END` came about 7 s after its last reads. The first applied capture and the WPS capture stopped
during the hardware-status polling before it.

**`SETUP NET CMD   `.** SEND DIAGNOSTIC with the 16-byte name, a 20-byte header and an optional payload:

| Offset (after the name) | Size | Meaning |
|---|---|---|
| 0 | 2 | **Big-endian**: 16 + the payload's length (`00 10` with none, `00 20` with 16 bytes, `01 08` with 248) |
| 2 | 2 | 0 |
| 4 | 4 | Opcode |
| 8 | 8 | 0 |
| 16 | 4 | Data length: the payload's length if there is one, else the length of the reply data wanted (0 for `0x01`) |
| 20 | n | Payload |

Then RECEIVE DIAGNOSTIC with room for a 20-byte reply header and the data (Home asks the same length every
time: 36 for `0x0A`, 24 for `0x01`, 4100 for `0x02` and `0x05`, 580 for `0x07`, 1948 for `0x06`, 3476 for
`0x09`, 20 for `0x1006`, `0x1004` and `0x1007`).

**Reply and polling.** While the scanner is working, the reply is byte 0 = `01` and every other byte zero; Home
sends the same RECEIVE DIAGNOSTIC again until byte 0 is `00`, about every half second. One busy reply came
before most answers, four before `0x06` (the scanner looks for networks), seven or eight before `0x1006` (it
joins, about 3.5 s) and twelve before `0x1007`. The finished reply:

| Offset | Size | Meaning |
|---|---|---|
| 0 | 1 | `00` done, `01` busy |
| 1 | 3 | 0 |
| 4 | 4 | The opcode, echoed (`06 10 00 00` for `0x1006`) |
| 8 | 4 | 0 in every reply seen; perhaps a result code |
| 12 | 4 | The file's size for `0x05`, else 0 |
| 16 | 4 | Length of the data that follows |
| 20 | n | Data, zero-padded to the length asked |

**Opcodes seen**, in the order Home sends them:

| Opcode | Payload | Reply data |
|---|---|---|
| `0x0A` | none; data length 16 | The setup version as text, NUL-padded: `02.02` |
| `0x05` | A NUL-terminated path in a 4080-byte buffer; data length 32 (the path's length) | The file. Home reads `/tmp/scanner/app/eeprom_info.ini`: section `[EEPROM]`, keys `IMG_MEM_ADDR`, `PRODUCT_NAME`, `USE_START_DATE`, `SERIAL_NO`, `MAIN_VAR` (the firmware version), `MDC_MAIN`, `IMP_POST`, `IMP_PRE`, `PUC`, `SCF_BOOT`, `SCF_MAIN`, `ACF_BOOT`, `ACF_IMAGE`, `ACF_ROOT`, `FORCE_DRC_MODE`, `PRODUCT_MODEL`, `PRODUCT_DEST`, `SRCH_RETRY_CNT` |
| `0x01` | none; data length 0 | u32: the length of the settings file `0x02` returns |
| `0x02` | none; data length = `0x01`'s answer | The settings file, INI text with LF line ends, exactly that long (below) |
| `0x07` | none; data length 560 (`0x230`) | The scanner's network state (below) |
| `0x09` | 16 bytes, all zero or byte 0 = 2; data length 16 | 3456 bytes (`0xD80`), all zero in every capture; probably the installed certificates (below; 3456 is 32 × 108) |
| `0x06` | none; data length 1928 (`0x788`) | The networks the scanner sees (below) |
| `0x1006` | 248 bytes: the network to join (below) | none (data length 0) |
| `0x1004` | none; data length 0 | Start WPS (below); still busy when Home cancelled it |
| `0x1007` | none; data length 0 | Cancel WPS (below); none |
| `0xF001` | u32 1 or 0; data length 4 | Sent around `0xF003` (1 before, 0 after); perhaps a maintenance mode. No reply data |
| `0xF003` | A NUL-terminated path in a 4080-byte buffer; data length 41 (the path's length), and 16 + 41 (`00 39`) at 0 | Runs a program on the scanner (Initialize, below); 4 bytes, `00 00 00 00` (its exit status, probably). Sent alone with `erase_token`'s path it turned an iX100's ScanSnap Cloud mode off (docs/PROTOCOL-iX100-WiFi.md, 2026-12-12) |
| `0x1008` | none; data length 0 | Initialize: reset the Wi-Fi settings (below); none |
| `0x1002` | 136 bytes: the scanner's name and password (below) | none |
| `0x100A` | 516 bytes: the notification port at 0, u16 little-endian, the rest zero (below) | none |
| `0x1003` | 140 bytes: DHCP or a fixed address (below, 2026-12-03) | none |

`0x05` reads a file by path from the scanner's own file system; only the path above has been seen, so do not
try others.

After `0x1006` Home reads `0x01`, `0x02` and `0x07` again: the settings file had changed to the new network,
so the scanner writes it itself; Home never sends the file back.

**Applying the same network again** sent the same sequence: the reads, `0x06`, then `0x1006`, then `0x01`,
`0x02` and `0x07` twice, then `SETUP NET END`. Its `0x1006` payload was byte for byte the one sent to join that
network the day before, so the key's encoding has no per-session part. The settings file was the same before
and after, and the same as after the first join. The payload can be rebuilt from the settings file alone: its
SSID, authentication, cipher and encoded key are `[wlan]`'s `Essid`, `ApAuth`, `ApCiphers` and `SecKey`
exactly, the rest zero (checked against this capture), so re-applying needs no passphrase. Re-applying the
settings already there is therefore a write that changes nothing, the right first write for this package to
try (done 2026-11-30: `USBScanner.reapplyNetwork()`).

**WPS.** Home's WPS setup sent, after the usual reads and `0x06`, `0x1004` with no payload: the scanner
answered busy for 14 s (28 polls) while it waited for the router. Home then sent `0x1007`, also with no
payload, without waiting for `0x1004` to finish; the scanner answered busy for about 6 s, then done with
opcode `0x1007` echoed and no data. `0x1004`'s own result was never read. So the scanner takes a new command
while one is busy, at least to cancel WPS. With no payload, `0x1004` is probably WPS push-button; whether Home
offered a PIN mode, and its opcode, is not known. Nothing was read after the cancel, and the capture stopped
about 25 s later during hardware-status polling, before any `SETUP NET END`.

**Initialize** (the Wi-Fi tool's Maintenance menu, captured 2026-11-30, firmware 0U00). After the usual reads,
`GET HOSTID …` and `0x05` again, Home sent `0xF001` with 1, then `0xF003` with the path
`/usr/local/scanner/bin/cldcmu/erase_token` (answered after one busy reply, 4 zero bytes), then `0xF001` with 0,
INQUIRY VPD page `F0`, then `0x1008` with no payload (six busy replies, about 3 s), then `CLR HOSTID ADATA`
(answered `00 00`), then `0x01`, `0x02`, `0x07` and `GET HOSTID …` again. The capture stopped in hardware-status
polling with no `SETUP NET END`. The name suggests `erase_token` clears ScanSnap Cloud's sign-in; `0xF003` runs a
program on the scanner by path, so **never send it with any other path**.

What changed in the settings file (compared by key, values not read except where shown):

- `[system] ScannerName` went back to `iX500-<serial>`, the same as `[ap] Essid`, so discovery shows the serial again.
- `[conn] PwdCode` went back to the factory password, the serial's last four (checked by comparing, not printing).
- `[wlan]`'s `Essid`, `ApAuth`, `ApCiphers`, `SecKey` and `SecKeyHex` were emptied; `[wlan2]` to `[wlan5]`, empty
  sections before, gained every key with defaults (`DhcpMode` 1, `HttpProxyMode` -1, `HttpProxyPort` 8080,
  `CaCertAuth` 1, `CloudAccessMode` 0, the rest empty).
- **`[system] WifiMode` stayed 0**, and `[ap]` was unchanged. Its `SecKey` decodes to the **whole serial**, so the
  scanner's own access point is `iX500-<serial>` with the serial as its passphrase, at least on this scanner.
- The host table was emptied (`GET HOSTID LEN` answered 8, then 8 zero bytes).

After unplugging USB and power-cycling, the Wi-Fi light was **orange** and no `iX500-…` network appeared, so
with `WifiMode` 0 and no network set the scanner does not fall back to its own access point. Which `WifiMode`
starts the access point is not known (the iX100's was 2, which PFU's help describes as joining a network and
falling back to its own); capture Home switching it before trying anything.

**After the reset** (four more captures the same evening, each starting part-way through Home's session, so
what came before each write is not seen; values compared, not read):

- **Name and password, `0x1002`** (Home's "set local password"): a 136-byte payload, the name as text at 0 (16
  characters here, NUL-padded), `01` at 76, the password at 80 in the settings file's digit encoding (12 digits
  for four characters), `01` at 132. The name and password sent were exactly the settings file's `ScannerName`
  and `PwdCode`, which stayed the factory ones; 76 and 132 are probably `PwdMode` and `PwdDisp` (both 1). Then
  `0x100A` with 516 bytes, only the first two set: `e4 cf`, 53220 little-endian, the file's
  `ReadyNotificationPort`; the other fields are not known. The settings file was the same before and after.
- **Joining after the reset, `0x1006`**: the join was answered done with result 0 and the network was back in
  `[wlan]`, the scanner joined (network state offset 116 = 1, 2.412 GHz). The host table stayed empty.
- **A wrong passphrase**: the join stayed busy about 13 s, then answered done with **`00 10 00 00` at reply
  offset 8** (u32 0x1000), the first non-zero value seen there, so offset 8 is a result code. The scanner was
  not joined (offset 116 = 0, no frequency), **but it kept the wrong key in `[wlan] SecKey` anyway**.
- **A second network** (named as the 5 GHz one): result 0 and joined, but on **2.412 GHz**, so the scanner used
  that network's 2.4 GHz band; whether the iX500 can use 5 GHz at all is not shown.
- `WifiMode` stayed 0 in every capture, and Home showed no way to start the scanner's own access point.

**"Recover USB"** (a button in the same tool, captured the same evening) sent no Wi-Fi setup at all: Home's find
sequence (INQUIRY, the VPD page, `DEBUG,E2T,RED`, `GET POWOFF TIME`, MODE SELECT page `2C` with `07`, `00`, `01`,
`06` and `3A`) plus SEND DIAGNOSTIC `FIRST READ DATE ` with 11 bytes, the first seven of which are the date and
time (`00 1a 0b 1e 16 24 08`: 2026-11-30 22:36:08), then `ff ff 65 50`.

**`0x06`, networks seen.** u32 count at 0, the same count again at 4 (seen 7 and 7; which is which is not
known), then 60-byte entries from offset 8, room for 32 (8 + 32 × 60 = 1928):

| Offset in entry | Size | Meaning |
|---|---|---|
| 0 | 36 | SSID, NUL-padded |
| 36 | 8 | Authentication as text: `WPA2`, `OPEN` |
| 44 | 8 | Cipher as text: `AES`, `NONE` |
| 52 | 4 | Signal in dBm, signed (-39 to -70 seen) |
| 56 | 4 | Signal quality: 3 down to -63 dBm, 2 below (bars, probably) |

Entries came sorted by signal, strongest first.

**`0x1006`, join.** The payload starts like a `0x06` entry:

| Offset | Size | Meaning |
|---|---|---|
| 0 | 36 | `<SSID>`, plain text, NUL-padded |
| 36 | 8 | `WPA2` |
| 44 | 8 | `AES` |
| 52 | 192 | `<key>`, **encoded**, NUL-padded |
| 244 | 4 | 0 |

The key is not sent in the clear. It is ASCII decimal digits, three per character (192 = 64 characters at
most), the shape of the registration password's encoding (`VENS.encodedPassword`: `key[i] + character + 11`
as three digits). Decoded with open-scansnap's iX500 key (`aQweSr…`), it gives exactly the network's
passphrase: the maintainer checked the decoded key against it (2026-11-30). With the registration key
(`pFusCANsNapFiPfu`) some characters come out below zero or above 127. So open-scansnap's note holds: the
passphrase is encoded like the registration password, with the 64-character iX500 key, the character at
position `i` using key character `i`. The same digits appear as `SecKey` in the settings file afterwards.

**`0x07`, network state** (560 bytes; most fields are text that look like Linux `iwconfig` output):

| Offset | Size | Meaning |
|---|---|---|
| 0 | 65? | The scanner's name (as `ScannerName`), NUL-padded |
| 65 | | 5-character text `NN.NN`; meaning unknown (not `0x0A`'s version) |
| 116 | 4 | 1 once joined, 0 before |
| 184 | 33 | SSID |
| 217 | | Authentication (`WPA2`) |
| 224 | | Cipher (`AES`) |
| 248 | 4 | `FF FF FF FF` once joined, 0 before |
| 304 | 17 | The scanner's own Wi-Fi MAC address as text, `xx:xx:xx:xx:xx:xx`: the same as the discovery reply's at 28 (checked on the iX500, firmware 0U00, 2026-12-05), and unchanged when the network changed. It links a scanner on USB to the same scanner on Wi-Fi (`USBScanner.readWiFiMACAddress`). It carries no part of the serial number (compared by the maintainer, 2026-12-05), so the factory password cannot be worked out from it |
| 324 | | Mode: `Managed` |
| 332 | | Frequency as text, `N.NNN GHz` |
| 344 | 4 | 1 |
| 348 | 4 | Signal in dBm, signed, then u32 quality at 352 (as in `0x06`) |
| 356 | 4 | 1 |
| 360 | | Standard as text, `IEEE 802.11` and letters |
| 380 | | Bit rate as text, `NN.N Mb/s` |
| 400 | 4 | 13; meaning unknown (not the channel the frequency gives) |
| 408 | | Link quality as text, `NN/94` |
| 416 | 4 | Signed, -96: probably the noise level in dBm; then u32 1 at 420 |
| 424, 440, 456 | 16 each | IPv4 address, netmask and gateway as text (`0.0.0.0` before joining) |

Before the join, the scanner was not on its configured network: the frequency, signal, rate and quality fields
were empty.

**`0x02`, the settings file.** Key names, by section (values left out: several are secret):

- `[system]`: `ScannerName`, `WifiMode`
- `[conn]`: `PwdMode`, `PwdCode`, `PwdDisp`, `ReadyNotificationPort`
- `[wlan]` (the network the scanner joins): `Essid`, `Mode`, `ApAuth`, `ApCiphers`, `EapMode`, `Phase2Auth`,
  `SecKey`, `SecKeyHex`, `UserID`, `Password`, `AnonymousID`, `CaCertAuth`, `DhcpMode`, `IpAddress`,
  `IpNetmask`, `IpGateway`, `IPv6DhcpMode`, `IPv6Address`, `IPv6Prefix`, `IPv6Gateway`, `DnsMode`,
  `PrimaryDns`, `SecondaryDns`, `HttpProxyMode`, `HttpProxyAddr`, `HttpProxyPort`, `HttpProxyUserName`,
  `HttpProxyPassword`, `CloudAccessMode`
- `[ap]` (the scanner's own access point): `Essid`, `ApAuth`, `ApCiphers`, `SecKey`, `SecKeyHex`, `WpsState`,
  `SecKeyDisp`, `ApChannel`, `HiddenSsid`, `IpAddress`, `IpNetmask`, `DhcpSvrMode`, `DhcpIpAddrStart`,
  `DhcpIpAddrEnd`, `DhcpLease`

`PwdCode` (the scanner's password), both `SecKey`s and both `SecKeyHex`s are digit strings in the same
three-digit encoding, and each decodes to printable text with the iX500 key. `SecKeyHex` decodes to 64
hexadecimal digits, most likely the 256-bit pre-shared key derived from the passphrase. `ApAuth` and
`ApCiphers` take the same words as `0x06`. The key names (`EapMode`, `Phase2Auth`, `CaCertAuth`, the IPv6 and
proxy keys) suggest enterprise Wi-Fi, static addresses and a proxy can be set, though Home's dialog was not
used for them.

**Pairing inside the session.** `GET HOSTID LEN  ` answers 4 bytes, `00 18 00 00`: big-endian u16 24 then `00 00`, the length of
the next reply. `GET HOSTID DATA ` answers 24 bytes: byte 0 = 1 (the number of hosts, probably), bytes 8-15 the
host ID (6 bytes then `00 00`, the shape `VENS.hostID(mac:)` gives), the rest zero. Applying sent `CLR HOSTID
ADATA` (answered `00 00`), then `REG HOSTID DATA ` with `<host ID, 8 bytes>` and 8 zero bytes (answered
`00 00`); the table then held just the new host, as open-scansnap describes. With one host in the table, where a
second would go is not known. Viewing the settings read the table but did not change it. Re-applying and the
WPS attempt also only read it (twice when re-applying), with no `CLR` or `REG`; the table already held this
computer's host ID. So Home seems to pair only when its own host ID is missing.

**Other commands.** SEND DIAGNOSTIC `DEBUG,E2T,RED  W` then RECEIVE DIAGNOSTIC of 512 bytes, inside the
session; its first 255 bytes equal the 255-byte reply to `DEBUG,E2T,RED   ` that Home's find sequence reads.
Meaning unknown ("E2" may be EEPROM); it holds part of the serial number.

**Against open-scansnap's notes** (in "Findings from open-scansnap" above): the session commands, opcodes
`0x0A`, 7, 6 and `0x1006`, the encoded key and the pairing layout all agree. Opcodes `0x01`, `0x02`, `0x05`
and `0x09` are new here; their 3, `0x1002` and `0x1003` were not sent. The pairs `0x02`/`0x1002`,
`0x03`/`0x1003` and `0x06`/`0x1006` suggest that bit 12 turns a read into the matching write, but that is a
guess, and `0x1004` and `0x1007` (WPS start and cancel, no payload) do not fit it: `0x07` reads the network
state. Their notes do not name either. Of the writes, Home sent only `0x1006`, `0x1004` and `0x1007`.

### Over USB: the Wi-Fi setup read and re-applied by this package

Read on an iX500 (firmware 0U00, 2026-11-30) from a Mac, with `USBScanner.readNetworkSetup(listNetworks:)`
(`scansnip usb wifi`), three times in a row: TEST UNIT READY, then `SETUP NET START` straight away (none of
Home's MODE SELECT pages first), `0x0A`, `0x01`, `0x02`, `0x07`, `0x06` on the last run, `GET HOSTID LEN`, `GET
HOSTID DATA`, `SETUP NET END`, asking Home's RECEIVE DIAGNOSTIC lengths. Every reply had the layouts above, the
settings file the same sections and keys as in Home's captures, and `0x06` seven networks (`WPA2`/`AES` and
`OPEN`/`NONE`). The scanner stayed on its network throughout.

**The secrets come out over USB.** Decoded with the iX500 key, each section's `SecKeyHex` is exactly the WPA2
pre-shared key of its `SecKey` (PBKDF2-HMAC-SHA1 of the passphrase, salted with that section's `Essid`, 4096
rounds, 32 bytes), in both `[wlan]` and `[ap]`. That checks the decoding without anyone reading the passphrase:
any program that can open the scanner over USB can read the key of the network it joins and the key of its own
access point. `PwdCode` (`[conn]`, the scanner's password) decodes to printable text too. On this scanner it is
not the factory password (the serial's last four; `[ap]`'s `Essid` is the model and serial, like the scanner's
Wi-Fi name); it is the password a Wi-Fi registration takes (checked 2026-11-30; see "Over Wi-Fi"). `ScannerName` held a
name chosen by the user, not the serial.

**Re-applying the network** (the first write, 2026-11-30, same iX500, `USBScanner.reapplyNetwork()`, `scansnip
usb wifi --reapply`): one session of the reads (with `0x06`), the join built from the settings file (`[wlan]`'s
`Essid`, `ApAuth`, `ApCiphers` and `SecKey`; byte for byte the joins in both of Home's captures, checked
against them first), the reads again, then `SETUP NET END`. The session took 10.4 s. The scanner was on its
network before and after, the settings file came back unchanged, the host table still held its one computer,
and the scanner answered Wi-Fi discovery at the same address afterwards. Only a WPA2/AES network with `WifiMode`
0 is re-applied, the only case seen.

### Over Wi-Fi

Checked from a Mac on 2026-11-30 (firmware 0U00, `scansnip discover` and `info`), after ScanSnap Home for Windows
had set the scanner up again:

- **Discovery** answered a broadcast: interface version 6, a registered host (the Windows computer Home paired),
  state 2 while the USB cable was in this Mac and 1 a few minutes after it was unplugged, matching the notes
  above.
- **Renaming hides the serial** (open question 8): Home's setup named the scanner `ix500`, and that is the name
  discovery announces, with no `iX500-<serial>`. The factory password cannot then be worked out from discovery
  (`Announcement.factoryPassword` is nil), and the client needs `Configuration.password`. A later name,
  `ix500-scansnip` (2026-12-04), had a dash, so the client took `scansnip` as the serial and sent `snip`; the scanner
  answered "wrong password". The factory name read over USB (`[ap] Essid`) is `iX500-` and ten capitals and digits,
  and `serialNumber` now takes only that shape.
- **A mobile registration** (reserve mode 1, zero host ID, a made-up client MAC) with the factory password was
  answered −3 (wrong password), not −6 or −7: the iX500 checked the password rather than the host table, as the
  iX100 does. This scanner's password had been changed from the factory one.
- **The scanner's password** is the one in its settings file (`[conn] PwdCode`, decoded with the iX500 key; see
  "Over USB: the Wi-Fi setup read"): a mobile registration with it was accepted.
- **A scan** (2026-11-30, `scansnip scan --resolution 150`, three slips about 4.75 in long): `WiFiScanner.scan(_:includeBacks:)`
  ran the scan sequence above (start, window, parameters, then per sheet a feed, the front and back reads and the
  image information, `D6` on a new connection), without the REQUEST SENSE Home sends after `D4`, the hardware
  status coming from its wait for paper. Six pages, front then back, image indexes 0 to 5; the scanner took a new
  registration straight afterwards, so the job had ended and the reservation been released.
  - Each side came in **one read** of `0x300000` asked: CHECK CONDITION, sense `60` (end of medium, incorrect
    length) with the information field the bytes not sent; the data starts with the image index and chunk 0.
  - The **image information** (32 bytes) has the layout of USB's page size: the window's width and length, then
    the sheet's (`00 00 05 18 00 00 08 98 00 00 05 18 00 00 02 C8`, 1304 × 2200, then 1304 × 712).
  - Unlike USB, **each JPEG's frame header already has the sheet's length** (712 lines), so nothing is fixed.
  - **Pages came upright**, front and back, with the slip loaded top edge first and its front towards the feeder
    chute, as over USB. ScanSnack's notes above say pages arrive rotated by 180°; orientation probably follows how
    the sheet is loaded, and no rotation is applied here.
  - The USB cable was in this Mac throughout (with nothing using it), and discovery showed state 1, not 2: state 2
    seems to mean a computer is using the scanner over USB, not just a cable.

Not yet checked on hardware: 200, 300 and 600 dpi; a side larger than one read (whether the chunk number rises;
only the image index is checked); more than 120 sheets (a new job); and whether ending a job with `D6` while the
scanner has started picking the next sheet leaves that sheet ready, as halting did not over USB.

### Joining with a passphrase, and a wrong one, from this package (2026-11-30)

Same iX500 (firmware 0U00), from a Mac over USB, on the network it was already on (WPA2/AES, an 8-character
passphrase), the passphrase typed at the terminal (`scansnip usb wifi --join <network> --trace`):

- **The right passphrase** (`USBScanner.joinNetwork`): the reads with `0x06`, then the join, with the passphrase
  encoded by `NetworkSetup.encodeSecret`; it was answered busy for 3.6 s, then done with result 0. Then the reads again and
  `SETUP NET END`: 11.0 s in all, the scanner on its network before and after.
- **A wrong passphrase** (8 or more characters): the join was answered busy for 14 s, then done with **result `0x1000`**, as
  in Home's capture. `joinNetwork` then sent the join for the network the scanner had before, built from the settings
  file it had read first (as `reapplyNetwork` does). That join was done in 3.2 s with result 0, and it threw
  `networkJoinFailed(result: 0x1000, restored: true)`.
- **Afterwards** a fresh read showed the scanner on its network, `[wlan]`'s key 8 characters with `SecKeyHex` its
  pre-shared key (so the right key was back), the factory password, no computer paired, and Wi-Fi discovery
  found it.

- **Another network**: joined in 11.0 s, on the new network afterwards, with the new key saved (8 characters,
  `SecKeyHex` its pre-shared key).
- **An iPhone's Personal Hotspot**: the scanner listed it as WPA2/AES at −54 dBm, its name (the phone's name) with a
  **straight** apostrophe (`27`), though iPhone names use a curly one (`’`). The join took 11.6 s and worked. A first
  try had been refused with "does not see that network". Neither suspected cause reproduced: with the iPhone
  plugged into the Mac by USB-C (the Mac not using its connection), the scanner listed the hotspot at −46 dBm, with
  the Personal Hotspot screen open and again 2 minutes after leaving it. What did vary was **how many networks one
  scan (`0x06`) returned in the same place: 7, 8, 11 and 9**. So one scan can miss a network in range, which most
  likely explains the refusal. ScanSnap Home scans twice before joining (its "configure Wi-Fi" capture), and
  `joinNetwork` now scans up to three times (`USBScanner.joinScans`) before refusing. Since then
  `NetworkSetup.Network.named` also matches names whatever their apostrophe or quote style, and the join sends the
  name as the scanner listed it.

**`USBScanner.recover()`** (`scansnip usb recover`) on the same healthy iX500: nothing to drop, REQUEST SENSE all
zero, then INQUIRY, the limits page and the hardware status as usual. It has not yet been run on a scanner that
was left stuck mid-read.

### Writing the host table without clearing it (2026-11-30)

On the iX500 (firmware 0U00), over USB, inside a `SETUP NET START` … `SETUP NET END` session, with one computer in
the table (24 bytes: count 1, its host ID at 8): `REG HOSTID DATA ` with a made-up, locally administered host ID
(`02:53:53:00:00:01` shifted left 16 bits) and 8 zero bytes, sent without `CLR HOSTID ADATA` first, was answered
`ff 00` (refused; open-scansnap's rule is success when byte 0 & 0x7F is 0), three times. The table read straight
after was unchanged, byte for byte. Writing the original back as ScanSnap Home pairs (`CLR`, then `REG` of the same
host ID, both answered `00 00`) gave the same 24 bytes each time. So a computer cannot be added beside the paired
one with `REG` alone. Nor after `CLR`: `CLR`, `REG` of the paired host (answered `00 00`), then `REG` of the made-up
one was answered `ff 00`, and the table held the paired host alone. **The iX500 holds one paired computer**;
"room for 31" (a type name) does not hold for this firmware. `scansnip usb hosts --try-add` and `--try-two` are the
checks (they print counts, never host IDs).

### The Scan button reaches a mobile registration (2026-11-30)

On the iX500 (firmware 0U00), with ScanSnap Home quit, `scansnip listen` (`WiFiScanner.standby`) made a mobile
registration (reserve mode 1, no host ID, the scanner's password) naming notification port 55265, and held it with
heartbeats every 5 s. A press of the Scan button, with no sheet in, sent the notice to the Mac's UDP 55265 from the
scanner's address 382 s after registering: event `00 00 00 01`, bytes 12–15 zero, counter 2. So the button needs
no paired-host registration, and the Mac need not be the paired computer. The registration lasted those six minutes
on heartbeats alone; after the release discovery showed state 1.

**A scan started by the button works.** `scansnip listen --scan` at 150 dpi, a marked slip in the feeder: the
notice (counter 3) came 9 s after registering, and `standby` ran the usual duplex job on the same registration, with
no second registration. Both sides arrived 2.7 s after the press, 1304 × 712 each, upright; the job ended 10 s
later when the feeder stayed empty, and the session stood by again until Ctrl-C released it (state 1 after). A
second session the same day, while the same Mac held the iX100 the same way on another port, did the same (counter
4; both sides 2.3 s after the press). The iX100 works too (docs/PROTOCOL-iX100-WiFi.md). Not yet checked: where a
press goes with no host registered, and several presses in one session on the iX500 (the iX100 did two).

**A held button and long pages** (same day). The 48-byte notice is the same for a press and for holding the button
3 s until it flashes, byte for byte apart from the counter (a hold sends its notice once the hold is done). The
hardware status (`C2`) read straight after the notice tells them apart: byte 4 `01` after a press and `21` after a
hold (bit 5 is the hold; Scan's USB notes mask byte 4 with `0x21`). The rest read `00 00 00 80 xx 01 00 …`, byte 16
`c0`, with no paper; byte 3 `00` with a sheet in. `standby` then scans with `PageSize.longPage`: the automatic block
(bytes 2 and 3 `1`) with the window 863 mm tall (`0x9f44` in 1/1200 in) in both `E9` and `D4`, PFU's documented
limit; ScanSnap Home's own long-page bytes have not been captured. The iX500 accepted it: a receipt held for a long
page came back whole at 150 dpi, 1304 × 2952 (500 mm) on both sides, 5.8 s after the notice, in one read per side;
the automatic window (373 mm) would not have held it. Not yet checked: what the iX500 does with a page longer than
the automatic window when the button is only pressed, and pages near 863 mm.

**Rechecked after the standby fixes** (2026-12-01, `main` at 0366487, ryanhunt/scansnipswift#45). `scansnip listen
--scan --trace` registered with the factory password (the scanner's Wi-Fi had been reset since the last run), a
marked slip in the feeder. The press (counter 2) was followed by the hardware-status read on its own connection,
closed before the scan opened its own; no two scan connections were open at once. Both sides came back 3.1 s after
the notice, the front upright; the job ended 10 s later when the feeder stayed empty, the session stood by, and
Ctrl-C released it (control `0x12`); `scansnip info` was answered straight after. Not checked on hardware: a stop
between the notice and the status read (the scan must not start), and a notice from a new address after a DHCP
change (`StandbyEvent.noticeFromAnotherAddress`); simulator tests cover both.

### Blank pages: on the computer over USB, on the scanner over Wi-Fi (2026-11-30)

Two USB captures of ScanSnap Home for Windows and the iX500 (firmware 0U00), each scanning one completely blank
sheet, both sides, with the same profile: the first with "Remove blank pages" on, the second with it off. Leaving
out hardware-status polls, the `F1 10` waits and the reads, Home sent the same 22 commands with the same data in
both, byte for byte: the MODE SELECT pages (`2C`, `3A`, `3C`, `38`, `39`, `34`, `35`), `SET PRE READMODE`, SET
WINDOW, the gamma and JPEG tables, OBJECT POSITION, SCAN and the next sheet's SET WINDOW and feed. Both times the
scanner sent both sides in full (reads of the front and the back, about 1 MB in all). So Home uses no
blank-page setting over USB and drops the blank sides on the computer, as ScanSnack's notes say. Over USB an app
that wants a receipt's blank back dropped must judge it itself, or use `includeBacks: false` when every back is
blank.

**Over Wi-Fi the scanner can do it** (same evening, firmware 0U00, 150 dpi, automatic page size, a mobile
registration from a Mac). With `D4` parameter byte 8 set to the iX100's blank-page value `E0` (a local build), one
completely blank slip was fed and measured (image information: 1304 × 696, a 4.6 in slip), but both side reads
came back with only the chunk header (`00 00`, then `01 00`) and end-of-medium sense, residual `0x2FFFD5` of the
`0x300000` asked for, as the iX100 answers a sheet it drops. The image information and `D6` then worked as usual.
The same slip with the usual `80` came back as two pages, 1304 × 696 each. So the iX500's Wi-Fi firmware accepts
the iX100's setting, though ScanSnap Home does not send it over USB. `VENS.ScanParameters.removesBlankPages` sets
it (off by default) and `scansnip scan --remove-blank` asks for it.

**One side printed: the front comes back, the blank back is dropped** (same evening, the committed
`scansnip scan --remove-blank`, 150 dpi): a slip with a small pen mark on the front only came back as one page,
the front (1304 × 696, 58 KB), while the back's read held only its header (`01 00`) and end of medium. The image
information and `D6` followed as usual. `WiFiScanner` yielded the front and counted the back in
`blankPagesSkipped`.

Not yet checked: how faint a mark survives, and what ScanSnap Home or the iOS app
send over Wi-Fi (not captured). Over USB there is no known equivalent; the `D4` block is Wi-Fi only.

### Small slips side by side are not seen (2026-12-01)

Trying the iX100's two-slips check on the iX500 (firmware 0U00): two torn slips about 3 × 4 in, side by side with one
over the centre of the chute and pushed all the way down, left the feeder sensor reading empty (hardware status
byte 3 bit 7 set, read over USB), so no scan started. Longer strips were not tried then.

**Longer items side by side are one page per side** (same day, later): two longer paper items side by side, one
over the centre, were detected and fed together. `WiFiScanner` read the usual two images (front index 0, back
index 1), each a whole-width colour JPEG of 2608 × 1960 at 300 dpi (8.7 × 6.5 in) holding both items, uncropped.
After the back the hardware status read the feeder empty (`00 00 00 80`), so the scanner held no further image.
The iX500 does not split documents side by side over Wi-Fi; separating them is image work on the host, as with
the iX100 over USB.

A `scansnip scan` killed by `timeout` while it polled for paper (registered, no job started, no release) left the
iX500 answering −4 (busy) to new registrations for more than four minutes, past the roughly 40 s the iX100 takes to
drop a reservation; a power-cycle cleared it. Let a scan end by itself (its first-sheet wait is 180 s).

### Discovery names who holds the scanner (2026-12-01)

On the iX500 (firmware 0U00) and the iX100 (0V00), `scansnip discover` before, during and after `scansnip listen`
held each with a mobile registration from a Mac:

| | iX500 state, holder IP (offset 120) | iX100 state, holder IP |
|---|---|---|
| free | `00000001`, 0.0.0.0 | `00800007`, 0.0.0.0 |
| held by a mobile registration | `00000003`, the Mac's address | `00800003`, the Mac's address |
| straight after the release | `00000001`, 0.0.0.0 | `00800007`, 0.0.0.0 |

So the last byte of the state word, with the IP at 120, says who holds the scanner over Wi-Fi without registering
(`VENS.Announcement.holdStatus` and `holder`). The host ID at 124 does not: it stayed zero on the iX500 while it was
held, and the iX100 showed one on record while free. A second client's registration during the hold got −4.
ScanSnack's state 4, with the holder's IP, while ScanSnap Home held an iX500 fits a paired host (`Holder.Kind.pairedHost`);
we have not yet seen it.

During a Wi-Fi setup session over USB (`scansnip usb wifi --networks`, about 5 s) the iX500's state read `00000005`
with no IP, then `00000001` again; a plain USB session (`scansnip usb recover`) left it at `00000001`. So a computer
using the scanner over USB need not show in discovery. Not yet known: what the IP shows after a reservation lapses
without a release, and whether a registration is refused during state 5.

`WiFiScanner.owner()` (`scansnip owner`) reads a fresh discovery reply, then registers and releases at once: it
answered "nobody" for both scanners while free, and "another client" with the Mac's address and `mobile` while
`scansnip listen` held the iX500.

**With ScanSnap Home running** (4.1.0 on macOS, same day; the iX500 and the iX100 both on the Mac's USB, the iX500
paired to no computer): `ScanSnapHome.runningOnThisMac()` found the app and `SshResident`. `SshResident` took the
iX100's USB interface (IORegistry `UsbExclusiveOwner`), not the iX500's, and Home showed "no connection". Over a
minute, discovery showed no Wi-Fi holder for either; the iX100's state read `00800002` (`00800007` before Home
started), the iX500's stayed `00000001`. `owner()` answered "nobody" for both: the iX100 accepted a Wi-Fi
registration while Home held it over USB.

**Where the iX100's Scan button went** (no paper in): with Home holding it over USB and nobody on Wi-Fi, Home started
a scan. Then, with `scansnip listen` also standing by over Wi-Fi from the same Mac, a press sent the notice to
`listen` (event `0x01`; hardware status byte 4 `01`) and Home did nothing. So a Wi-Fi registration takes the button
from a computer holding the scanner over USB. `owner()` reports that case as `.computerOnUSB` (hold status `2` with a
registration accepted). After Home and its helpers quit, the state read `00800007` again and `owner()` answered
"nobody".

**The iX500 the same way** (later that day, with the iX100 unplugged from USB: with both plugged in, Home took only the
iX100's USB and showed "no connection"). `SshResident` took the iX500's USB; discovery read `00000002` with no IP, and
`owner()` answered `.computerOnUSB`. With `scansnip listen` standing by over Wi-Fi, two presses reached it (counters 2
and 3) and Home did nothing; after the release (state `00000002` again), a press made Home start a scan. After Home and
its helpers quit, `00000001` and "nobody".

### Pairing a device, and a mobile registration taking over (2026-12-01)

On the iX500 (firmware 0U00), over USB with ScanSnap Home quit, its host table empty (8 bytes, count 0):
`USBScanner.pair(hostID:)` (`scansnip usb hosts --pair 02:53:53:00:00:02`) sent `CLR HOSTID ADATA`, answered **`80 00`**,
and the table stayed empty; this package had expected `00 00` and stopped. By open-scansnap's rule (byte 0 & 0x7F
zero means done) `80 00` is done, so `FujitsuUSB.NetworkSetup.hostCommandSucceeded` follows that rule. Paired again,
`CLR` and `REG` were accepted and the table held just the made-up host (24 bytes, count 1).

Over Wi-Fi (`--paired`: reserve mode 0, that host ID, the same MAC as client MAC):

- A registration with another host ID was refused −7 (unknown host).
- With the paired ID it was accepted, and discovery read **state `00000004`** with the Mac's IP: ScanSnack's
  ScanSnap Home state, now seen (`Holder.Kind.pairedHost`). The paired client got a notice 3.8 s after
  registering: event `0x11` with `01` at byte 17 (counter 6), unexplained then. It means a mobile registration took
  the scanner (see "Notice `0x11`: the scanner was taken" below).
- **A mobile registration takes the scanner from a paired host.** `scansnip info` (mobile, another MAC) was accepted
  while the paired client held it; after its release discovery read `00000001`, no holder, though the paired client
  was still sending heartbeats. The reverse does not happen: while a mobile registration held it (state `00000003`),
  a paired registration and another mobile one both got −4.
- With the paired client holding it and then a mobile standby (`scansnip listen --port 0`) taking over (state
  `00000003`), a press of the Scan button reached the mobile standby (counter 7); the paired client got nothing.

So an app standing by as a mobile client gets the button from ScanSnap Home on Wi-Fi as well as on USB, and pairing
is not needed for it. `WiFiScanner.owner()` therefore does not register when discovery shows a paired holder, which
would take the scanner from it. Afterwards `unpairAll()` emptied the table again (8 bytes, count 0).

### ScanSnap Home's own pairing on a Mac did not connect over Wi-Fi (2026-12-01)

ScanSnap Home 4.1.0 for macOS, its Wireless setup run over USB on the iX500 (firmware 0U00), table empty before.
Its log (`~/Library/Logs/ScanSnap/PfuSsHomeWifiTool.log`) shows the network set (`scn_Wifi_Setting`, ret 0), then
`scn_WifiConnectPC_Register` writing one host ID (ret 0) and the table read back with one host. That ID was locally
administered, its last two bytes zero, and matched no interface's current or hardware address on the Mac, so
open-scansnap's `en1` rule did not hold here; the discovery reply announced the same ID (offset 124).

With the USB cable out and Home started again, Home never registered: no TCP connection to the scanner, discovery
`00000001` with no holder, and Home's Scanner settings showed "No connection". Its helper `SshResident` did send
discovery probes from UDP 55264 and got replies, and listened on 53220 for the start-up notice; closing and opening
the paper chute brought nothing to 53220. Why Home declined is not known. To be tried: Home for Windows, which also
allows a capture of its registration.

Rechecked on 2026-12-02 and 03 (macOS 27.2.1, Home 4.1.0, then 4.2.0 from its software update), with Home for Windows
quit and the PC off. Still no connection; what was ruled out:

- **Not blocked broadcasts or permissions:** the scanner answered broadcast probes from the Mac; Home and its helpers
  had Local Network access; the macOS firewall was off.
- **A stray interface, fixed but not the cause:** with an iPhone and a Thunderbolt dock attached, Home 4.1.0 sent its
  probes from Wi-Fi but put another interface's self-assigned `169.254.x.x` address in the probe's host IP field.
  With both unplugged (and in 4.2.0) the field held the Wi-Fi address, and Home still did not connect.
- **Not the paired ID:** Home's Wi-Fi tool paired the same ID on every run (it judged the Mac already paired after
  the first), and it matched no interface; the helper's probes carried a different locally administered MAC, the
  same across a restart of Home 4.2.0. Pairing the scanner under that MAC with `scansnip usb hosts --pair` (the
  discovery reply then announced it) changed nothing: the helper kept probing, got replies and never registered.
- Quitting the Wi-Fi tool left `SshResident` stopped every time, and Home then showed "The operating environment of
  the program is abnormal"; reopening Home restarted it.
- Home's probes come in threes: `VENS` (flag `0x0010`), plus 32-byte probes starting `ssNR` and `V2ss` on the same port,
  presumably for other ScanSnap families.

So Home for macOS sees the scanner and declines for a reason that is not the network, its permissions or the host
table.

**Solved the same day: stale ScanSnap data on the Mac.** A MacBook Air (also macOS 27.2.1) that had never had ScanSnap
software ran Home's setup and connected over Wi-Fi. Its capture: the helper's probes carried the Air's current Wi-Fi
address (`en0`, a private address); the scanner answered, free and announcing the paired ID; within a second the
helper registered on 53219 with a 128-byte body holding that ID, ran about a dozen exchanges on 53218 and 53219, then
sent heartbeats, and discovery read `00000004` with the Air's IP. On the failing Mac the helper's probes carried a
locally administered MAC that no interface had (not stored in any ScanSnap file), and it never opened a connection.
That Mac had ScanSnap data from earlier installs, among it ScanSnap Manager's folders and a `PfuSsHostID.plist` from
January 2021 holding a universally administered host ID that matched none of its interfaces (likely carried over from
an older Mac). Moving all of it aside (`~/Library/Application Support/PFU`, which is root-owned, the `com.fujitsu.pfu.*`,
`jp.co.pfu.*` and `com.ricoh.pfu.*` preferences and caches) and setting Home up as new fixed it: Home created a new
`PfuSsHostID.plist` (locally administered ID) and held the scanner over Wi-Fi (`00000004`, the Mac's IP). Which of
the old files was to blame was not narrowed down; the old host ID file is the likeliest.

On both Macs, quitting the Wi-Fi tool after setup stopped `SshResident` and Home showed "The operating environment of
the program is abnormal"; reopening Home restarted it, so that error is not the cause. An app using this package is
not affected: a mobile registration needs only the password.

### ScanSnap Home for Windows holding the iX500 over Wi-Fi (2026-12-01)

Home's Wireless setup on a Windows PC, the iX500 on the PC's USB, then the cable out and Home restarted. Discovery,
polled every 5 s from a Mac, read `00000005` (the setup session over USB), `00000002` (Home on USB), then
**`00000004` with the PC's IP**: ScanSnap Home's own paired session, as ScanSnack described. `scansnip owner` from the
Mac answered "a paired computer: ScanSnap Home" without registering, and Home kept the scanner.

A mobile standby from the Mac (`scansnip listen --port 0`) then took the scanner from Home within 3 s (`00000003`, the
Mac's IP) and got three presses of the Scan button (counters 3-5); Home did nothing and did not take the scanner back
in the 3 minutes the standby held it. Straight after the standby's release discovery read `00000005` with no holder
(no USB session this time, so `5` is not only a USB setup state), and Home held it again (`00000004`) soon after; a
press then opened Home on the PC. So **Home takes a free scanner back by itself**, and an app that wants the button has
to keep standing by.

**How soon** (2026-12-02, same setup, discovery polled every 0.25 s from the Mac): six times a standby held the scanner
for 15-60 s and released it. Home took it back 0.5 s, 0.5 s, 1.5 s and 34 s after the release, and twice did not in
the 12 s before the next standby took it. So there is no fixed delay: a free scanner can stay free for half a minute
or more, and an app cannot count on Home's absence after it lets go. Home's retakes came 75-83 s apart, which fits
Home retrying on a cycle of its own (its tries while the standby held the scanner would get −4), not reacting to the
release. Each retake showed Home's "ready to scan" pop-up on the PC. After a release discovery read `00000001` each time
(not `5` as on 2026-12-01), and about once a minute one probe went unanswered while Home held it. A press during the
first hold reached the standby, not Home.

### ScanSnap Home for macOS reconnecting, and no notice `0x11` (2026-12-03)

A capture of Home 4.2.0 on a Mac (macOS 27.2.1, iX500 firmware 0U00, Home paired over USB by its own setup) being quit
and opened again, then left alone for 37 s after it connected:

- On quitting, Home sent control command `0x12` (release) on 53219 and closed its side at once; the scanner went on
  resending its 16-byte answer with growing gaps (0.2 s up to 26 s) for about a minute.
- On opening, Home sent its three probes (`VENS`, `ssNR`, `V2ss`), then registered on 53219: a 128-byte frame,
  control command `0x11`, laid out as this package's (`VENS.registrationBody`): interface version 6, timeout `0x1e`,
  reserve mode 0, the Mac's IPv4, **notification port 55265**, local date and time, the paired host ID and the
  time-zone bias, bytes 88-95 zero. Answered with 20 bytes.
- Then on 53218, seven 64- to 72-byte requests (word 8 `1`, the SCSI tunnel) with answers of 136, 52, 72, 44, 40, 48
  and 40 bytes, and on 53219 control command `0x13` answered with 112 bytes; after that only heartbeats (flag
  `0x1000`) every 30 s, each answered with three 12-byte replies.
- **No notice came to Home**, so the event `0x11` our own paired client got 3.8 s after registering on 2026-12-01
  is not part of a paired host's normal connection. That client had just been paired over USB; one guess is that the
  scanner sends `0x11` once after its host table or settings change. Not yet tested.
- The only other sighting we know of is on the iX1500 (ScanSnack, open PR elte0/scansnack#28, `docs/protocol-ix1500.md`,
  not merged as of 2026-12-03): in a session where its client wrote scan profiles (`0x0110`), the scanner sent event
  `0x30` to UDP 53220 after each accepted write, and once event `0x11` to the client's notification port with the IP
  and MAC fields zero; ScanSnack does not know what either means. Both sightings followed a change to what the scanner
  stores, which fits the guess above; neither proves it.

### A paired registration with nothing changed: no notice `0x11` (2026-12-03)

ScanSnap Home quit (menu bar Quit; closing its window left it holding the scanner, state 4), the iX500 (firmware 0U00)
free (state 1). `scansnip listen --paired` with the Mac's `en1` address, so Home's own host ID, the table unchanged
since Home paired: accepted, and in 45 s nothing reached notification port 55265; released cleanly (state 1 again).
So a paired host's registration alone does not bring `0x11`, matching Home's reconnect.

Then the host table rewritten over USB with the same single host (`scansnip usb hosts --pair` with the same address:
`CLR`, then `REG`; 24 bytes, count 1, before and after), and the same paired registration over Wi-Fi a second later:
accepted, and again nothing in 45 s. So writing the table is not enough when its contents stay the same.

Then the table changed to a new host ID (a made-up locally administered address), a paired registration as that host,
then back to Home's ID and a registration as Home: each accepted, each 45 s with no notice, the scanner free after each
release, and Home's pairing left as it was. **So a change to the host table does not bring `0x11` either**, and the
guess above is wrong for the iX500. What else happened in the 3.8 s on 2026-12-01 is not recorded. The notice's event
word was `0x11` with byte 9 `01` (the button's is `00 00 00 01` at bytes 8-11), and `0x10` is the lid closing, so `0x11` may be
another sensor event. Paper is not it: standing by as the paired host for 90 s while a blank sheet was put in the
feeder, left about 5 s and taken out brought no notice at all. Nor does an empty table: emptied (`--unpair-all`, 8
bytes, count 0), Home's ID paired again (24 bytes, count 1), then a paired registration as Home, 45 s, no notice.

**Where `0x11` stands:** not a paired registration, not a rewritten, changed or newly filled host table, not paper
in the feeder, and not a power-off write by Home (next section). Settled later the same day: `0x11` means another
client took the scanner (see "Notice `0x11`: the scanner was taken"). "Byte 9" above counts from byte 8 as `listen`
prints it, so it is byte 17, the reason.

### ScanSnap Home's Scanner settings over Wi-Fi (2026-12-03)

A capture on the Mac (`tcpdump` on the Wi-Fi interface, the scanner's address only) of Home 4.2.0 holding the iX500
(firmware 0U00) over Wi-Fi as its paired host, while Preferences > Scanner's Details, consumable status and automatic
power-off windows were opened, and the power-off time was set to 1 h, 2 h, 4 h, 8 h, Never and back to 4 h.

**Automatic power off** is `E6` on the scan channel, an 8-byte CDB:

| | CDB | Data |
|---|---|---|
| Read | `e6 00 01 00 00 00 00 04` | 4 bytes in |
| Write | `e6 00 00 00 00 04 00 00` | 4 bytes out |

Home reads, then writes all four bytes back with byte 0 changed; each write answered GOOD with no data. Home offered
1, 2, 4 and 8 hours and Never for the iX500 (no minute values):

| Setting | Bytes |
|---|---|
| 1 h | `04 1e 00 00` |
| 2 h | `08 1e 00 00` |
| 4 h (the default, and what was there) | `10 1e 00 00` |
| 8 h | `20 1e 00 00` |
| Never, set from 8 h | `a0 1e 00 00` |

So byte 0's low seven bits are the time in 15-minute steps and bit 7 turns power-off off. Never was set only from 8 h,
so whether Home keeps the earlier time under bit 7 or always sends `a0` is not known; this package sends `a0` for
Never, the value seen. Byte 1 stayed `0x1e` (30) throughout; what it is is not known. Home also read and wrote the
value back unchanged (`10 1e 00 00`) when it connected. Over USB, `GET POWOFF TIME ` answers the first two bytes
(`10 1e`); the USB write, `SET POWOFF TIME ` with the same two bytes, is in the section on Home's Wi-Fi tool below.

This package does the same (`WiFiScanner.readPowerOff()`, `setPowerOff(_:)`, `scansnip power-off --set`), as a mobile
registration with Home quit: it read 4 h (`10 1e 00 00`), set 2 h (`08 1e 00 00`, read back the same in a new session),
then set 4 h again (2026-12-03, firmware 0U00). A mobile registration may write it; no pairing is needed.

**Consumable status** read `D9` (three u32, `0x0d5b` = 3419 each) several times while the window was open, and Home
showed 3419 for both the total page count and the roller set count. With all three equal, which is which is not
shown; a reset would tell, but loses the roller count. **Details** brought nothing new on the wire.

No notice of any kind reached the Mac during the capture: no `0x11` to the notification port and no `0x30` to 53220,
so on the iX500 a power-off write does not bring them as profile writes did on the iX1500. Home polled the status
request (control `0x30`), answered with status word 3 each time.

### The paper chute closed and opened, captured (2026-12-03)

With the iX500 (firmware 0U00) off at the start (it answered no discovery), a capture of everything to and from the
scanner and to UDP 53220, while the paper chute was opened and, about 20 s later, closed again. ScanSnap Home's
resident helper (`SshResident`) was running, though Home had been quit from its menu bar earlier in the evening; it
had started again by itself at some point before the capture, for a reason not seen.

- **Opening** powered the scanner up: about 20 s later it sent event `0x21` (counter 1, its IP and MAC) to 53220 five
  times from two source ports. Home answered within a second: its three probes, a paired registration on notification
  port 55265, its connect sequence (INQUIRY, serial, status, `E6` read and written back unchanged, `D5`, `D6`), then
  heartbeats.
- **Closing** sent event `0x10` (counter 2) to Home's 55265, three times about 0.5 s apart, and the scanner went off.
- **No `0x11`** in either direction. So the chute (power on and off) is not what sent it on 2026-12-01 either.

### ScanSnap Home's Wi-Fi tool over USB: port, name, fixed address, power-off (2026-12-03)

Seven USB captures of ScanSnap Home for Windows and the iX500 (firmware 0U00), each a single change made in Home's
Wi-Fi tool or Scanner settings; settings files compared by key, secret values not read.

- **Startup-notice port.** Home sent `0x1002` (name and password exactly as the settings file held them) and then
  `0x100A` with `e5 cf` (53221) at 0 and the rest zero. Only `[conn] ReadyNotificationPort` changed, 53220 to 53221.
  So `0x100A` is the port, and Home sends `0x1002` with it even when only the port changes.
- **Scanner name.** The same pair: `0x1002` with the new name (14 characters, NUL-padded; 76 and 132 still `01`, the
  password unchanged), then `0x100A` with the current port. `USBScanner.rename(to:)` sends this pair (checked on
  an iX500 (firmware 0U00, 2026-12-05): renamed, discovery announced the new name at once, a Wi-Fi registration with the unchanged password worked, then renamed back; about 6 s for the session): the name NUL-padded to 76, `PwdCode` at 80 NUL-padded to 132; names of 1 to 64 letters, digits and `-`
  (the Wireless Setup Tool's help). Only `[system] ScannerName` changed (the file 2 bytes
  shorter, as the new name was). Discovery announces this name, so a renamed scanner no longer shows its serial.
- **A fixed address, then DHCP again: `0x1003`**, 140 bytes, busy about 1 s:

  | Offset | Size | Meaning |
  |---|---|---|
  | 0 | 4 | 1 for DHCP, 0 for a fixed address (the file's `DhcpMode`) |
  | 4 | 16 | IPv4 address as text, NUL-padded |
  | 20 | 16 | Netmask as text |
  | 36 | 16 | Gateway as text |
  | 52 | 88 | All zero both times; DNS, IPv6 and proxy fields not set |

  With 0, `[wlan]` `DhcpMode` went to 0 and `IpAddress`, `IpNetmask` and `IpGateway` to the text sent; `0x07` showed the
  new address at once, still joined. The address given was outside the network's subnet, so the scanner was out of
  reach over Wi-Fi until USB set DHCP back. With 1, Home sent the same addresses again, and the scanner wrote
  `0.0.0.0` into all three and took its DHCP address back. `DnsMode` stayed -1 throughout.
- **Certificates.** Home's certificate list sent only `0x09` twice: once with byte 0 = 2, once all zero. Both answered
  3456 zero bytes. So `0x09` most likely lists certificates (for `CaCertAuth` and enterprise Wi-Fi), with byte 0
  choosing which kind; none are installed here, so the entry layout is unknown.
- **Pairing again.** "Reconfigure Wi-Fi and pair" with the network unchanged sent no `0x06` or `0x1006`: it read the
  host table three times, then `CLR HOSTID ADATA` and `REG HOSTID DATA ` with the Windows computer's host ID (both
  answered `00 00`). **The table had held ScanSnap Home for macOS's host ID**, so this evicted the Mac, as pairing
  always does.
- **Details** over USB sent only `READ COUNT` twice (16 bytes: `5b 0d 00 00`, `5b 0d 00`, `5b 0d 00`, then zeros, so
  3419 three times, matching `D9` over Wi-Fi), the field widths not certain.
- **Automatic power-off over USB.** Each change was `GET POWOFF TIME ` then SEND DIAGNOSTIC `SET POWOFF TIME ` with
  two bytes, no RECEIVE after: 1 h `04 1e`, 2 h `08 1e`, 4 h `10 1e`, 8 h `20 1e`, Never `80 1e` (set from 8 h), then 4 h
  again; each read back what was last written. So over USB Home writes **`80`** for Never, while Home for macOS wrote
  `a0` from 8 h over Wi-Fi: bit 7 is Never either way, and the low bits are kept or dropped depending on the client.
  The write takes the same two bytes the read gives.
- Each session that ended ran Home's find sequence, with `FIRST READ DATE` carrying the computer's clock as before.

This package sends the address write (`USBScanner.setAddressing(_:allowingOtherSubnet:)`, refusing an address outside
the subnet the scanner is on unless told otherwise) and the power-off write over USB (`USBScanner.setPowerOff(_:)`,
`80` for Never as Home for Windows wrote it), both built from these captures. The power-off write was then run on
hardware (below), and the address write after it (end of this section).

Read from this Mac (`scansnip usb power-off`, twice, 2026-12-03, with Home for Windows holding the scanner over
Wi-Fi): **`10 00`**, 4 h, but byte 1 `00` where every read by Home gave `1e`. What byte 1 is, and what sets it, is
not known.

**What Home writes in byte 1** (facts read from ScanSnap Home 4.2.0's macOS helper `SshResident`, arm64, by
disassembly; no code taken): the iX500's power-off setter, used for USB and Wi-Fi alike, reads the current two bytes,
then builds byte 0 from the minutes asked (`minutes / 15` for 15 to 1905 in steps of 15; `7f` for 3; else the old low
seven bits), sets bit 7 for Never (plain `80` on one kind of connection, else ORed in, which matches `80` over USB and
`a0` over Wi-Fi), and **writes byte 1 as `1e`, or `06` when byte 0 is `7f`, never the byte it read.** So Home would
have written `1e` over this `00`; `USBScanner.setPowerOff` now does the same. What byte 1 means, and why the scanner
answered `00`, is still not known.

**Checked on hardware** (`scansnip usb power-off --set`, iX500 firmware 0U00, 2026-12-03): read `10 00`, set 1 h
(`SET POWOFF TIME ` with `04 1e`, status good), read back `04 1e`; then set 4 h (`10 1e`) and read back `10 1e`. The
setting ended where it started, 4 h, now with byte 1 `1e` as Home leaves it.

### Notice `0x11`: the scanner was taken (2026-12-03)

**ScanSnap Home's names for the notices.** In ScanSnap Home 4.2.0 for macOS, the Wi-Fi framework
(`SsSvcPCWIFIFrmwk.framework`, `-[SsSvcPCWIFISCTriggerController triggerTransceiverProcess]`, read as disassembly;
facts only) logs each notice by name. It reads the 48 bytes as data size (0), key `VENS` (4), command code (8, the
event), SensorCondition1 and 2 (12, 13), operationPanelCondition1 and 2 (14, 15) and SequenceID (16, our counter):

| Event | Home's name | Seen here |
|---|---|---|
| `0x01` | StartScan | Scan button, press or hold |
| `0x10000001` | StartScanLGSW | no; perhaps a long press on another model (the iX500 sends `0x01` for a hold) |
| `0x10` | ReleaseForPowerDown | lid closed |
| `0x11` | ReleaseForForceRelease | another client took the scanner (below) |
| `0x20` | BeforeLot6Timeout | no |
| `0x21` | PowerOn | lid opened |
| `0x22` | BeforeBatterySaveMode | no |
| `0x23` | HostIDRegist | no; the host-table writes above sent nothing |
| `0x30` | ProfileUpdate | no; matches the iX1500's notice after profile writes |

For `0x11` only, Home reads **byte 17** as a reason: 0 to 3 become `0x00010011`, `0x00020011`, `0x00100011` and
`0x00110011`, anything else stays `0x11`, and each reaches the app as its own callback (3 to 7). In every case Home
first stops its heartbeats and all work: it no longer holds the scanner. For the iX500 (not `ssNR` or `V2ss`) it
does this the same way for each reason.

**On hardware** (iX500, firmware 0U00, ScanSnap Home quit on both computers): this Mac paired over USB (`scansnip
usb hosts --pair`, which unpaired the Windows PC), then held the scanner as the paired host with `scansnip listen
--paired`, and 10 s later something else took it. Each time the paired client got one `0x11` within 0.1 s, and
discovery then read no holder (state 1); nothing else reached it.

| What took it | Bytes 8-17 | Reason (byte 17) |
|---|---|---|
| A mobile registration (`scansnip info`, another MAC) | `00 00 00 11 00 00 00 00 02 01` | `01` |
| A USB session (`scansnip usb hosts`, a read) | `00 00 00 11 00 00 00 00 03 00` | `00` |

So the 2026-12-01 notice (reason `01`, 3.8 s after a paired registration) was a mobile registration taking the
scanner; what made it is not recorded. Reasons `02` and `03` were not seen (ScanSnap Cloud or another paired host are
guesses), nor whether a mobile holder gets `0x11` when USB takes it. `VENS.Notice.Event.taken(by:)` parses it;
`WiFiScanner.standby` reports it, stops its heartbeats and ends with `ScannerError.taken(by:)`, sending no release
(the reservation is the other client's now).

**The address write from this package, on hardware** (iX500, firmware 0U00, 2026-12-03, `scansnip usb wifi`, on a
/24 network; addresses here are stand-ins). The scanner was on DHCP at `192.0.2.63` (`DhcpMode=1`, the file's three
addresses `0.0.0.0`).

1. `--fixed 192.0.2.63 --netmask 255.255.255.0 --gateway 192.0.2.1`, its own leased address: accepted in about 7 s
   for the whole session, read back as fixed with those three values (`DhcpMode=0`); over Wi-Fi it answered discovery
   at its address and by broadcast, and a mobile registration (`scansnip info`) worked.
2. `--fixed 192.0.2.230` (same mask and gateway, an address nothing answered at): the scanner **moved at once**. It
   answered discovery at `.230` about 20 s after the write (the first tries, 5 s apart, got nothing), no longer at
   `.63`, and by broadcast and `info` at `.230`.
3. `--dhcp`: the reading straight after the write already gave DHCP at `.63` again, the old lease, and the file's
   addresses went back to `0.0.0.0` (as in Home's capture); discovery found it at `.63` 5 s later and `info` worked.
4. `--fixed 10.0.0.5 --netmask 255.255.255.0 --gateway 10.0.0.1`: refused before anything was written (`setupRefused`,
   outside the subnet it is on); it stayed on DHCP.

Not checked: a gateway that does not exist (only the scanner's reach to this Mac on the same subnet was tested), and
the iX100.

**600 dpi, blank-page removal and the next sheet** (iX500, firmware 0U00, 2026-12-04, from an iPhone XR and a Mac).

- 600 dpi works: three sheets gave six 5224 × 8808 JPEGs of 1.7-2.9 MB, each side in one `28` read (the read asks
  for 3 MB, `30 00 00`), the front about 8 s after `E0` (the scanner scans while the read waits), the back 1 s later.
- With blank-page removal on (`D4` byte 8 `E0`) at 600 dpi, the first read waited 45 s and answered with no data; the
  scanner then stopped answering discovery, its Wi-Fi light turned orange, and over USB it refused `SETUP NET START`
  until it was turned off and on. Seen three times (twice from the phone, once from the Mac with only that byte
  changed). `ScanParameters.invalidReason` refuses the combination. 150 and 300 dpi with removal worked; 200 is
  untested.
- The scanner picks the next sheet while it reads one. With three sheets, the third left the feeder sensor (hardware
  status byte 3 bit 7 set) before the second was read; the client took that as the end, waited, and ended the job
  with the third sheet about 1 cm into the scanner, never read. An `E0` sent anyway feeds and scans that sheet, and
  answers 3/80/03 when no sheet was picked; the job then still takes a sheet put in later (both checked with marked
  sheets). `WiFiScanner` now feeds once before trusting an empty sensor.
- A mobile registration's hold (discovery state `03`) lapsed 20-30 s after the app was killed mid-standby. While the
  scanner was in the hung state above, the hold stayed listed for minutes, until it was power-cycled.

### One-batch standby on iPhone (2026-12-21)

iX500 over Wi-Fi, iPhone 15 Pro Max on iOS 27.3, 300 dpi colour duplex, blank removal
off. One press with three sheets on 0.5.10 returned just two images. The waiting loop
logged `C2` bytes 0–3 as `00 00 80 80` then `00 00 00 80`. The earlier status check and
any preceding `E0` were not logged. All three sheets had exited.

In a double, a loaded first status followed by an empty second status made the client
wait without asking for the sheets already picked. Within an open job the local fix
asks `E0` after one status check regardless of the hopper bit, respecting Stop first.
Only a feeder-empty answer starts the wait for additional paper. In the hardware retry
the first status after sheet 1 was `00 00 80 80` and after sheet 2 it was `00 00 00 80`.
Both times `E0` succeeded. The phone received six sides. Neither bit alone establishes
that there are no more images. The first run's precise timing remains unconfirmed.

### ScanSnap Home for macOS: no rename over Wi-Fi (2026-12-05)

With the iX500 (firmware 0U00) unplugged from USB, ScanSnap Home 4.2.0 for macOS connected over Wi-Fi, and the user
looked for a way to rename the scanner while everything to and from it was captured. Home offered none. On the wire it
released (`0x12`), registered (`0x11`), read the name (`0x13`) and status (`0x30`), and sent scan-channel commands; no
control command `0x40` (Wi-Fi setup) at all. So the rename is a USB write (`SETUP NET CMD 0x1002`, above) as far as
Home goes; whether the iOS app can rename an iX500 or an iX100 over Wi-Fi has not been looked at.

### The JPEG's height: whole window at 600 dpi, the sheet's at 300 dpi (2026-12-12)

Checked from a Mac over Wi-Fi (iX500, firmware 0U00, factory name and password), colour, automatic size, one small
marked slip each, with the trace on.

The image information read after both sides (`28`, byte 2 `80`, byte 5 `80`, the back's image index at byte 10, 0x20
bytes back; `VENS.imageInfoCommand`) **is answered over Wi-Fi**, with the layout `FujitsuUSB.PageSize` reads over USB:
the window's width and lines, then the sheet's width and lines (big-endian u32s at 0, 4, 8, 12), x and y resolution
as u16s at 18 and 20 (`01 2c 01 2c` at 300 dpi, `02 58 02 58` at 600 dpi), as on the iX1500.

| dpi | information (window, then sheet) | JPEG's own height |
|---|---|---|
| 600 | 5224 × 8808, then 5224 × 2768 (`00 00 14 68 00 00 22 68 00 00 14 68 00 00 0a d0`) | 5224 × 8808, the whole 373 mm window (grey below the sheet) |
| 300 | 2608 × 4400, then 2608 × 1424 (`00 00 0a 30 00 00 11 30 00 00 0a 30 00 00 05 90`) | 2608 × 1424, the sheet's length |

So the old note that the JPEG "already has the sheet's height" holds at 300 dpi only; at 600 dpi the scanner sends
the whole window and the sheet's length is only in the information. The width is the whole window's at both (5224 and
2608: Home's block, no cropping). `WiFiScanner` now reads the information after each sheet and cuts both sides with
`FujitsuUSB.cutting(_:to:)` (the frame header's height set to the sheet's lines; the data is not touched, and a JPEG
already as short is left as it came). Checked at 600 dpi (the cut itself is in simulated tests, built from the bytes
above); the 150 and 200 dpi information has not been read.

### The iX500 crops on the scanner with the iX1500's iOS-app block (2026-12-12)

The ScanSnap iOS app could not be captured with the iX500 (neither an iPhone 15 Pro Max nor an iPhone XR found the
scanner in the app, though it was free, answered discovery from the Mac, and had joined the home network by DHCP on
the Mac's wired subnet; read over USB, setup version 02.02; the phones' network was not confirmed). So the iX1500's
cropping block (`SSNR.croppingParameterBlock`, from its iOS-app capture) was sent to the iX500 instead, from a Mac
over Wi-Fi, in place of Home's block (80 bytes, same `D4` layout; no other change; `E9` sent as before). Risky: it
could have hung the scanner, as the iX1500's did at 600 dpi. It did not.

- **It crops.** Colour, 300 dpi, automatic size, front only, firmware 0U00. A printed receipt came back 922 × 2880 and
  a blank slip with a pen mark 1731 × 1202, where Home's block gives the window's whole 2608 pixels wide. The window
  was 2608 × 4400 both times. Nothing hung; the scan took about 5 s after `D4`.
- **The image information then gives the cropped sheet** (slip): `00 00 0a 30 00 00 11 30 00 00 06 c0 00 00 04 c0
  01 00 01 2c 01 2c 00 00 06 ba 00 00 04 ba 00 00`: the window 2608 × 4400, the sheet 1728 × 1216 (u32s at 8 and 12),
  300 dpi, then 1722 × 1210. The JPEG is 1731 × 1202 (deskewed, so not those numbers exactly): its height is below the
  information's lines, so the cut to the sheet's lines (above) leaves it alone. Over Home's block the sheet's width in
  the information is the window's.
- `WiFiScanner` sends the block when `cropsToPaper` (on by default) is set, in colour (`VENS.iX500CropsToPaper`,
  `VENS.iX500ParameterBlock`): first at 300 dpi and the automatic size only, since 2026-12-13 at every resolution at
  the automatic size, and as a long page below 600 dpi (next sections). A fixed size and a long page at 600 dpi get
  Home's block. The iX1500 hung on the block at 600 dpi; the iX500 did not (below).
- Whether the iOS app's own iX500 block differs from the iX1500's is not known.

### The crop at 150 and 200 dpi, as a long page, on a hold, and in a stack (2026-12-13)

Checked from a Mac over Wi-Fi (iX500, firmware 0U00, factory name and password), with the trace on, the same cropping
block as above with only the resolution and the window's height changed (`00 96` or `00 C8` twice, `44 DC` automatic or
`9F 44` long page; `SSNR.croppingParameterBlock`, byte 13 `00`). Marked blank sheets, except the long page and the hold
(a receipt strip, deleted unseen). Nothing hung.

| Setting | Window (image information) | Each side's JPEG |
|---|---|---|
| 150 dpi, automatic, one sheet | 1296 × 2200 (`0510 0898`), sheet 656 × 872 | 609 × 867 front, 642 × 872 back |
| 200 dpi, automatic, one sheet | 1728 × 2936 (`06C0 0B78`), sheet 832 × 1152 | 843 × 1152 front, 819 × 1146 back |
| 300 dpi, long page, one strip | 2608 × 10192 (`0A30 27D0`), sheet 976 × 8816 | 976 × 8812 front, 964 × 8816 back |
| 300 dpi, Scan-button hold (long page), one strip | 2608 × 10192, sheet 896 × 8752 | 782 × 8752 front, 888 × 8751 back |
| 300 dpi, automatic, three sheets in one job | not read | six sides in order, 1190 to 1224 × 1713 to 1747 |

Each side comes back cropped to the sheet (the window's width is 2608 pixels at 300 dpi) and at the sheet's own length,
so the cut to the information's lines leaves it alone. The width is a few pixels off the information's sheet width,
as at 300 dpi before (deskew). The back of a sheet is a few pixels narrower or wider than its front. The hold came
through `standby(scanOnButton:)`, which makes it a long page. Not checked:
a fixed page size, which is Home's block; a long page at 600 dpi (never run on the iX500; the iX1500 refused it).

### Blank-page removal with the crop block, and the crop block at 600 dpi (2026-12-13)

Same setup, Mac over Wi-Fi, trace on. Straight after the USB runs one registration was refused as busy (status 6) and
discovery's state word read `02`; within about a minute it read `01` again and registration worked (the USB cable was
unplugged in that time, so the cause, the USB session or the cable, is not known).

- **Blank-page removal below 600 dpi** (`--remove-blank`, `D4` byte 8 `E0` inside the cropping block): 300 dpi,
  automatic size, a marked sheet and a fully blank one. The marked sheet came back both sides cropped (2472 × 3496 and
  2475 × 3493, an A4 sheet in a 2608-pixel window), and both sides of the blank one came back with no image (the client
  reports them as skipped). Nothing hung. Blank removal at 600 dpi stays refused (`ScanParameters.invalidReason`).
- **The crop block at 600 dpi, automatic size, no blank removal** (the block as `croppingBlockHeader` builds it, byte 13
  `80`, `E9` sent): the scanner took it and scanned, where the iX1500 hung. One marked sheet, 19 s: the image
  information read `1460 2268 0970 0D80` (window 5216 × 8808, sheet 2416 × 3456), and the JPEGs were 2414 × 3425 front
  and 2410 × 3452 back: the width cropped (the whole window is 5224), the length the sheet's. Three marked sheets in one
  job: six sides in order, 2360 to 2556 × 3452 to 3600, no hang.

`WiFiScanner` therefore sends the block at 600 dpi at the automatic size. Not checked: a stack longer than three sheets,
or another sheet size, at 600 dpi.

### A long page at 600 dpi jams the iX500 (2026-12-13)

Home's block (`D4` as `VENS.parameterBlock`, long window `E9` at 600 dpi, `scan --resolution 600 --paper long`), automatic
colour, one strip of paper no longer than about 30 cm: `D4` and `E9` were taken (status 0, where the iX1500 refused
`D4` with 05/26/00), the strip fed (`E0`), and the first image read ended 10 s later in CHECK CONDITION sense **03/80/01**,
a paper jam. No image came back; `D6` on a new connection ended the job; the scanner did not hang. The strip had to be
taken out by hand. Why was not found: PFU's help caps a long page at 600 dpi at about 360 mm, and the library's window is
863 mm, but the strip was short, so the window's size and not the strip's length is the likely cause. The crop-block
variant was not tried (it would very likely jam the same way).

`WiFiScanner` therefore refuses a long page at 600 dpi in colour (`scan` and `standby`, before anything is sent), and a
Scan-button hold at 600 dpi scans a long page at 300 dpi (`Job.forLongPage`), as the iX1500's hold does. A hold with
`onHold` naming 600 dpi and a long page is refused. 300 dpi and below, and the automatic size at 600 dpi, are unchanged.

### The iX500 crops over USB with page `3C` `80 80 80 80` (2026-12-13)

Checked from a Mac over USB (iX500, firmware 0U00, IOUSBHost, the iX1500 also on the bus and left alone), with the
trace on: ScanSnap Home's setup with only MODE SELECT page `3C` changed to automatic width, automatic length, deskew and
overscan off (`FujitsuUSB.DuplexJPEGWindow.croppingModePages`, the iX1500's pages of 2026-12-09). Never automatic width
with overscan on: it hung the iX1500. Marked blank sheets, except the hold (a receipt strip, deleted unseen). Nothing
hung or stalled. The page size read after the sheet (16 bytes, window then sheet, big-endian u32s):

| Setting | Page size read | Each side's JPEG |
|---|---|---|
| 150 dpi, one sheet | 1304 × 2224, then 640 × 872 (`0518 08B0 0280 0368`) | 638 × 872 front, 635 × 872 back |
| 300 dpi, one sheet | 2608 × 4456, then 1208 × 1728 (`0A30 1168 04B8 06C0`) | 1206 × 1728 front, 1207 × 1728 back |
| 600 dpi, one sheet | 5224 × 8912, then 2440 × 3488 (`1468 22D0 0988 0DA0`) | 2434 × 3488 front, 2445 × 3488 back |
| 300 dpi, Scan-button hold (long page) | 2608 × 10192, then 992 × 8824 (`0A30 27D0 03E0 2278`) | 987 × 8824 front, 973 × 8824 back |
| 300 dpi, three sheets in one job | not read | six sides in order, 1207 to 1287 × 1736 to 1760 |

So the iX500 crops the width at 600 dpi over USB, which the iX1500 does not (it cuts only the length there). Without
the crop page the same stack came back 2608 pixels wide (1904 to 1920 lines), as Home's pages always did.

**A third sheet was lost with the crop page, then fixed.** Twice, with three sheets loaded, only two were scanned and
the third was fed and pushed out unscanned. The trace showed the iX1500's pattern: after the second sheet the hardware
status read `00 00 80 80` (byte 2 bit 7, a sheet already picked; byte 3 bit 7, the feeder sensor empty), and
`USBScanner` took the empty sensor as the end and ended the job with the feed that pulled the picked sheet through. The
iX500 sets byte 2 bit 7 as the iX1500 does, so `USBScanner` now takes it as paper on every duplex JPEG model
(`waitForSheet`); the iX500 keeps its own end of job and early stop (no extra feed, no discharge loop:
`ScanSnapModel.picksNextSheetEarly` is still the iX1500's). The nine-sheet job of 2026-11-30 had come through by timing.
With the fix, three sheets with the crop page gave six sides. Not checked: an early stop (`maximumSheets`) with the
fix, which is unchanged for the iX500.

