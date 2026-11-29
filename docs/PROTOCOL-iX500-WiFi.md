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
| 7 to 9, 11, 12 | 0x80 |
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
or black and white on the host, as it also crops, deskews and drops blank pages.

## Device info (read-only)

| Query | CDB | Reply |
|---|---|---|
| Counters | `d9 00 00 00 20 00` | u32 total pages, then two u32 (UNVERIFIED: pick and brake roller) |
| Firmware modules | `e7 00 00 00 00 00 00 50 00 00` | firmware (`0U00`), module versions |
| Serial | `e7 00 01 00 00 00 00 0c 00 00` | u32 number, then the letters around zero padding |
| Auto power-off | `e6 00 01 00 00 00 00 04` | 4 B; `10 1e 00 00` observed. UNVERIFIED: byte 1 in minutes |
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
5. The E6 power-off block: whether byte 1 is minutes and what byte 0 (0x10) means.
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
  (`GET HOSTID LEN`, `GET HOSTID DATA`) but not yet written it.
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
