# ScanSnap iX100 Wi-Fi protocol

Observed by scansnipswift on 2026-11-27 with an iX100 on firmware `0V00`, on a home Wi-Fi network (the
scanner joined the access point; its own access-point mode was not tried). Sources:

- probes and registrations sent from a Mac;
- two captures of the ScanSnap Home iOS app on an iPhone scanning blank sheets, recorded with `rvictl` and
  `tcpdump`: one with the default (automatic) settings, one with each colour mode, each image quality and
  A4 paper. The captures stay private; only the facts below were taken from them.

Read [PROTOCOL-iX500-WiFi.md](PROTOCOL-iX500-WiFi.md) first: the iX100 speaks the same `VENS` protocol (ports,
framing, discovery reply, password encoding, SCSI tunnel), and this file lists what was seen and what
differs. Everything here is from one scanner on one day.

## Discovery (UDP 52217)

- The iX100 answers the iX500's `VENS` probe (flag 0x0010) with the same 132-byte reply: interface version 6,
  device type 0x30, `ffffffff` at 12, scan port 53218 and control port 53219, name `iX100-<serial>` at 40,
  model `ScanSnap iX100` at 104. It ignores `ssNR`, `V2ss` and `SAV2` probes.
- With no computer or phone connected, the registered-host IP is `0.0.0.0` and the host ID is all `FF`
  bytes. The state word at 36 read `0x00800007` (the iX500 reports 1, 2 or 4; meaning unknown). Its last byte reads `03`
  while a mobile registration holds the scanner, with the holder's IP at 120 (2026-12-01; docs/PROTOCOL-iX500-WiFi.md,
  "Discovery names who holds the scanner").
- The iOS app broadcasts four probes at once (`VENS`, `SAV2`, `ssNR`, `V2ss`) from UDP 55264, then sends
  heartbeats (`VENS`, sequence 1, flag 0x1000) to the scanner in bursts of three, about 0.5 s apart, every
  ~6 s. The scanner answers each with 12 bytes, `VENS 80 01 00 00 00 00 00 00`, as the iX500 does.
- Turning the scanner on (by opening its paper guide) broadcast the lid-opened notice (event 0x21) to UDP
  53220 three times.

## Control channel (TCP 53219)

**Send each command as soon as the 16-byte greeting arrives.** A registration sent about a second after the
greeting found the connection closed, with no answer; the app sends 2 ms after the greeting.

### Registration (0x11)

The app's registration is accepted (status 0) and carries:

| Body offset | App's value | Note |
|---|---|---|
| 0 | `00 06 1e 00` | interface version, scanner timeout, as on the iX500 |
| 4 | u32 **1** | reserve mode: 1 for a mobile client (a Mac with ScanSnap Home sends 0) |
| 8 | u32 1 | a password follows |
| 12 | phone IPv4 | |
| 16 | u32 55275 | notification port (ScanSnap Home on a Mac uses 55265) |
| 20 | encoded password | the factory password, encoded as on the iX500 |
| 68 | local date and time | |
| 76 | **8 zero bytes** | no host ID |
| 84 | i32 −39600 | time-zone bias (UTC+11) |
| 88–351 | zeros | the body is 352 bytes, the iX1500's length |

From a Mac, with the factory password:

| Reserve mode | Host ID | Body length | Status |
|---|---|---|---|
| 1 | zero | 352 | 0, accepted |
| 1 | zero | 96 | 0, accepted |
| 0 | zero | 352 | −6 |
| 0 | the Mac's (`en0` MAC shifted left 16 bits) | 96 | −6 |

So a mobile registration needs only the password: no pairing, no host ID and no real MAC (the header MAC was a
random locally administered one). The registration reply is 20 bytes with `00 06 00 00` at 12, as on the iX500.
`VENS.RegistrationStatus.notPaired` names −6.

### Other control commands

| Command | Body | Reply |
|---|---|---|
| 0x30 status | none | u32 3 (2 right after power-on), then `02 00`, flags (`80`; `c0` with the battery at 6%, so 0x40 is probably "battery low") and the battery level in percent: `VENS.ControlStatus` |
| 0x40 Wi-Fi setup | 4100 bytes: a big-endian u32 0x1000, then the `SETUP NET CMD` header's opcode and data length (`VENS.WiFiTool.request`) | 4100 bytes in the USB reply's layout; see "Wi-Fi setup over Wi-Fi (control 0x40)". ScanSnap Manager calls 0x40 EXEC WIFI TOOL CMD |
| 0x12 release | none | a bare 16-byte frame, status 0 |

## Scan channel (TCP 53218)

Device information, each on its own connection, before scanning:

| CDB | Reply |
|---|---|
| `12 00 00 00 60 00` INQUIRY | `FUJITSU ` `ScanSnap iX100  `, revision `0V00` |
| `12 01 f0 00 90 00` VPD page 0xF0 | 144 bytes: the scanner's limits, decoded below (USB) |
| `e7 00 01 00 00 00 00 0c 00 00` | the serial number (not recorded here) |
| `e7 00 00 00 00 00 00 40 00 00` | firmware `0V00`, then `ff` padding |
| `d9 00 00 00 20 00` | three equal u32 page counters |
| `eb 00 01 00 00 00 00 04` | 4 bytes, `05 01 00 xx` (battery-save setting; the iX500 answers 0) |
| `e6 00 01 00 00 00 00 04` | 4 bytes, `00 00 00 00` (auto power-off) |
| `c2 … 20 00` hardware status | 32 bytes; see below |

The app then writes `e6 00 00 00 00 04 00 00` with `00 00 00 00` and `eb 00 00 00 00 04 00 00` with
`05 01 00 00` (4 bytes out each).

The scan itself, on one connection:

```
D8                    (CancelRead)
D4 00 00 00 LL 00     scan parameters: 128 bytes with automatic colour, else 80 (see below)
D5 00 00 00 08 08     StartJob, 8 zero bytes out, 8 zero bytes back
E0                    StartPaper
28 00 00 02 00 00 04 00 00 00 nn 00   read page nn, up to 0x40000 bytes: one whole image, then CHECK CONDITION
03 00 00 00 12 00     REQUEST SENSE: key 0, end of medium and incorrect length, information = residual
C2 …                  hardware status, polled about 100 times over 13 s (probably waiting for another sheet)
D6                    EndJob, on the same connection, status 0
```

For more pages in one job the app repeats `E0` and the read with the next page number (0, 1, …): the
index counts pages, since the iX100 has one side. In the one two-page job seen, the app sent `D8` before
`D6`.

No `E9` (SetPreReadMode), no image-information read, and `D6` was answered on the scan connection (the iX500
answers it only on a new one). The control-channel release (0x12) followed about 11 s later.

Hardware status (`C2`, 32 bytes): with a sheet inserted `00 00 80 00 00 01 20 00 …`, after it was fed
`00 00 00 80 00 01 20 00 …`. Byte 3 bit 7 is set once the sheet is gone, as on the iX500
(`VENS.hopperHasPaper`). Bytes 16–18 were `c0 80 64` both times (0x64 = 100, probably the battery level).

### Scan parameters (`D4`)

`VENS.iX100ParameterBlock` builds these; its tests compare against all eight blocks the app sent. The app's
default (automatic) settings:

```
  0  00 01 01 01 80 01 c1 c1 e0 c8 a0 80 80 00 00 81
 16  00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 30
 32  00 10 00 00 00 00 05 82 0b 00 00 00 28 80 00 00
 48  a5 43 04 00 00 00 01 01 01 00 00 00 00 00 00 00
 64  00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
 80  01 10 00 00 00 00 02 82 0b 00 00 00 28 80 00 00
 96  a5 43 04 00 00 00 01 01 01 00 00 00 00 00 00 00
112  00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
```

32 bytes of parameters, then 48-byte window descriptors: two (colour and grey, the scanner picking one per
page) when the colour mode is automatic, else one. Changing one setting at a time in the app gave:

| Parameter byte | Automatic | Fixed |
|---|---|---|
| 2, 3, 5 | 1 (automatic page size) | 0 (A4) |
| 7 | 0xC1 (automatic colour) | 0x80 (colour, grey or black and white) |
| 8 | 0xE0 (remove blank pages, the default) | 0x80 (keep them; captured 2026-11-30) |
| 10 | 0xA0 (automatic resolution) | 0x80 (150, 200 or 300 dpi) |
| 15 | 0x81 (automatic page size) | 0 (A4) |

Bytes 1, 4, 6, 9, 11, 12 and 31 were `01`, `80`, `c1`, `c8`, `80`, `80` and `30` in every block.
See "Blank-page removal is done on the scanner" below for byte 8.

| Window byte | JPEG (colour, grey) | Black and white |
|---|---|---|
| 0 | window ID (0, or 1 for the second window) | 0 |
| 1 | 0x10 | 0x40 |
| 2–5 | u16 dpi x, u16 dpi y: 0 for automatic, else 150, 200 or 300 | 0 (automatic) |
| 6 | composition: 5 colour, 2 grey | 0 |
| 7, 8 | 0x82, quality 0x0B | 0x03, 0 |
| 10–17 | u32 width, u32 height in 1/1200 inch: `2880`/`a543` automatic, `26d0`/`36d0` A4 | same |
| 18, 22–24 | 4, then `01 01 01` | same |
| 25, 28 | 0, 0 | 1, 6 |

The iX100's A4 width (0x26D0) is not the iX500's (0x26C1); the height matches. The app offers no 600 dpi
("Excellent") for the iX100, and black and white was only captured with automatic resolution.

### The images

Each read returns the chunk header `00 00` (page number, chunk 0) and then one whole image:

| Settings | Image |
|---|---|
| automatic | grey JPEG, 1644 × 2315 at 200 dpi |
| colour | colour JPEG (3 components), 1664 × 2363 at 200 dpi |
| grey | grey JPEG, 200 dpi (two pages) |
| black and white | **TIFF**, little-endian, CCITT Group 4, 1 bit, white is zero, one strip, 3296 × 4616 at 400 dpi |
| Normal / Better / Best | grey JPEG at 150 / 200 / 300 dpi (2464 × 3475 at 300) |
| A4 | grey JPEG, 1648 × 2336 at 200 dpi: the full A4 area (8.24 × 11.68 in) |

So the iX100 crops the page on the scanner when the size is automatic, and with automatic colour it sent grey
for the blank sheets. The iX500, by contrast, always sends whole-area colour JPEGs. Whether pages need
rotating was not checked (the sheets were blank).

## Scanning from a Mac with this package

On 2026-11-27 a throwaway Mac tool that used only `ScanSnipProtocol` for the wire format scanned four blank
sheets from the iX100, one job each. It discovered the scanner, registered with `Registrant.mobile`, then sent
`D8`, `iX100ParameterBlock`, `D5`, polled `C2` until a sheet was in, then `E0`, one read, `D6`, and released.
Heartbeats went every 5 s.

| Settings | Image |
|---|---|
| automatic | grey JPEG, 1647 × 2316 at 200 dpi |
| colour | colour JPEG, 1641 × 2315 at 200 dpi |
| grey | grey JPEG, 1641 × 2319 at 200 dpi |
| black and white | Group 4 TIFF, 3296 × 4636 at 400 dpi |

Each matched what the iOS app got with the same setting. Each image came in one read with end-of-medium
sense. Lessons:

- **Register before any other control command.** A status request (0x30) sent before registering got the
  connection closed with no answer; after registering it answered.
- **An unfinished job keeps the scanner busy.** One scan polled `C2` only 3 s after the previous sheet and fed
  at once; the read then got no answer in 15 s. The tool released (0x12) but never sent `D6`, and from then on
  every registration, from any client MAC, got −4 (busy) until the scanner was turned off and on again.
  Always send `D6` before releasing, even after an error.
- **Feed only a loaded sheet.** The stall above came from feeding on byte 3 of `C2` (a sheet at the slot)
  before the scanner had loaded it; see "Sheets, blank pages and large pages" below.
- The status word (0x30) read 2 right after power-on and 3 after a scan.

## From an iPhone

On 2026-11-27 the demo app (`Examples/ScanSnipDemo`) ran the same `ScanSnipScanner` code on an iPhone 15 Pro
Max with iOS 27.2.1: it found the iX100 at its address 2.6 s after launch, registered as a mobile client,
scanned a page (a 61 KB grey JPEG at 200 dpi), ended the job and released the scanner. The app declares
`NSLocalNetworkUsageDescription` and needs no entitlement for a scanner at a known address. Broadcast
discovery and background scanning were not tried at first.

Later the same day, with the scanner forgotten, the app found it **by broadcast** in 0.3 s: a development
build with no `com.apple.developer.networking.multicast` entitlement sent the discovery probe to the subnet
broadcast address and received the scanner's (unicast) reply. On the next launch it found the scanner at the
remembered address in 0.1 s. Whether an App Store build behaves the same was not checked; Apple's DTS states
that sending broadcasts needs the multicast entitlement and is enforced for BSD sockets from iOS 16, so do not
rely on it. From the Mac, probing each address on the /24 one by one (the fallback where a broadcast is
refused, or answered by nobody) also found it.

**iPad.** The same app on an iPad Pro 12.9-inch (5th generation, iPadOS 27.2.1) found the scanner by broadcast
and scanned a page. Once its Wi-Fi dropped after about two minutes ("Network is down"); the client ended the
scan and released the scanner.

**Background (iOS 27.2.1).** An app that asks for background time with `beginBackgroundTask` gets about 29 s
(`backgroundTimeRemaining` reads "unlimited" until the app is fully in the background). In that time the scan
carries on: a sheet put in after leaving the app was detected, loaded, fed and read, and a page being read
when the app left completed. Stopping with 15 s left released the scanner cleanly (a cancel mid-read lost the
page, hence `stopAfterCurrentSheet()`). A suspended app sends no heartbeats and cannot end a job, so never let
one be suspended mid-job.

**Battery.** Over an evening of scanning on battery the level fell from 100% to 6%. At 6% the scanner closed
one session about 35 s after registering and stopped answering another after about 57 s; charged, it behaved
normally. Check `ControlStatus.batteryPercent` before blaming the protocol.

**Power source: not found yet** (2026-12-06, firmware 0V00, battery at 100%). ScanSnap Home for macOS, with the
scanner on USB, shows "Current power: Battery 100%" with a charging symbol, and ScanSnap Manager's files name a
"battery status" field next to the level. But the status reply's flags byte (`ControlStatus.batteryFlags`, printed by
`scansnip info`) read `80` over Wi-Fi unplugged, plugged into the Mac's USB, and unplugged again. USB hardware status
(`C2`) while plugged in, nobody registered: `00 00 00 80 00 01 20 00`, then bytes 16-18 `80 80 64`; the `c0` seen at
byte 16 over Wi-Fi was read while registered, and on the iX1500 that byte tracks the holder (`c0` a mode-1 client),
so it is probably not power. Home may draw the symbol only because the connection is USB. A full battery may not
charge at all: repeat below about 90%, unplugged and then on a charger, before deciding the scanner does not say.

**Counters and identity.** INQUIRY answered `FUJITSU`, `ScanSnap iX100`, revision `0V00`; the three page
counters (`D9`) were equal and rose with every sheet.

## Sheets, blank pages and large pages

Found while building `ScanSnipScanner` (2026-11-27, firmware 0V00), with the `scansnip` tool's `--trace`
and the iOS-app captures.

**Hardware status (`C2`) has two sheet bits.** Byte 3 bit 7 clears as soon as a sheet reaches the slot
(`00 00 00 00`); byte 2 bit 7 sets once the scanner has loaded it (`00 00 80 00`). In both captures the app
fed only on `00 00 80 00`, at once (within 0.1 s), and never on `00 00 00 00`. `VENS.iX100SheetReady` reads
byte 2. The client waits for it, then starts a job and feeds straight away, one job per sheet.

**Some blank sheets come back with no image.** With the app's settings, several sheets with nothing on them
came back as a read of only the chunk header (`00 00`) and end-of-medium sense, residual `0x3FFD5`, in
automatic and in fixed colour mode. Every sheet with print (even faint show-through) scanned, but so did one
nearly blank sheet from the iPhone demo (a white page with a faint edge shadow). This is the scanner's
blank-page removal, which parameter byte 8 turns on (found 2026-11-30: see "Blank-page removal is done on the
scanner"). `WiFiScanner` counts such sheets in `blankPagesSkipped` and yields no page.

**A page larger than one read (0x40000 bytes) comes in several.** The first read answers GOOD with a full
buffer; the last answers CHECK CONDITION with end of medium. Every read after the first starts with the
same chunk header `00 00` (the chunk number does not go up), then two unknown bytes (`13 8f` and `8e b8`
seen) and a copy of the JPEG's leading `APP0` and comment segments: 43 bytes in all, which are not image
data. Joined without them, a 425 KB colour page decoded cleanly; joined with them, it had a smeared band
where the reads met. `VENS.iX100ContinuationPrefixLength` gives the length to drop; the client checks the
copy before dropping it. Multi-read black-and-white (TIFF) pages have not been seen.

**Other observations.**
- A printed page came back upside down (rotated 180°), as iX500 pages do. Whether that depends on how the
  sheet is put in was not checked.
- The status reply's last byte went 0x64, 0x5F, 0x50, 0x4A over an evening of scanning on battery: the
  battery level in percent.
- An idle iX100 announces an all-`FF` registered-host ID; `Announcement.hasRegisteredHost` treats it as none.

## Over USB

Checked on 2026-11-29 from a Mac (macOS 27.2.1), firmware 0V00, with a throwaway tool on Apple's IOUSBHost
framework (no libusb):

- **Device:** vendor `04C5`, product `13F4` (as Scan's tests had it), USB 2.0 high speed. One configuration
  with one interface, class/subclass/protocol `FF/FF/FF`, two endpoints: bulk OUT `0x02` and bulk IN `0x81`,
  512-byte packets. No macOS driver claims the interface, so a normal process can open it.
- **Commands** use the 31-byte block known from the iX500 (byte 0 `0x43`, the CDB at `0x13`) on bulk OUT,
  then the data on bulk IN, then a 13-byte status packet: `53` ("S") at byte 0, the SCSI status at byte 9.
- **INQUIRY** answered `FUJITSU`, `ScanSnap iX100`, `0V00`, as over Wi-Fi.
- **Hardware status (`C2`)** answered `00 00 00 80 80 01 20 00` with no sheet in: byte 3 as over Wi-Fi, but
  byte 4 `80` where Wi-Fi showed `00` (meaning unknown; perhaps the USB connection or power).
- **The Wi-Fi vendor commands are refused** over USB: `D9` (counters) and `E7` (firmware) gave CHECK
  CONDITION with sense 5/20/00 (invalid command). Scanning over USB therefore needs Fujitsu's SCSI command
  set, not the `VENS` sequence.
- **Wi-Fi stays on** while USB is connected: the scanner still answered discovery.
- Through a Thunderbolt dock the scanner did not enumerate at all; plugged straight into the Mac (micro-USB to
  USB-C) it did.

### Scanning over USB, and ScanSnap Cloud

A first USB scan (2026-11-29) ran the iX500's USB sequence (facts from Scan's driver). The iX100 accepted TEST
UNIT READY, INQUIRY, the VPD page, the feeder select (`F1 00`), four MODE SELECT pages, SET WINDOW, the gamma
table and lamp on (`F1 05`), but refused every command that moves paper with **sense 3/80/33**: the pre-read
setup (`1D`, "SET PRE READMODE"), OBJECT POSITION feed (`31 01`) and halt (`31 04`), with or without a loaded
sheet. The scanner was in **ScanSnap Cloud mode** (its Scan button lit purple, and pressing it sent the sheet to
the cloud). Over USB the hardware status byte 4 read `80` with the lamp off and `00` with it on.

**With ScanSnap Cloud off the scan works** (2026-11-29, the Scan button lit blue, ScanSnap Home quit): the same
sequence fed the sheet and read it at 150 dpi in colour. After the sheet was loaded (byte 2 bit 7, as over Wi-Fi),
in order: `F1 00`, `1D` pre-read (32 bytes), MODE SELECT pages `3C` (automatic length), `38` (multifeed off),
`39`, `3A` (buffering off), SET WINDOW (one 64-byte descriptor: 150 dpi, colour, 8.5 × 14 in), SEND gamma, `F1
05` lamp on, OBJECT POSITION `31 01` (feed), SCAN `1B`, then READ:

- The pixel size read (`28 00 80 … 20`) gave 1274 × 2100, the window's size.
- Image reads of 0x3F738 bytes (whole lines of RGB) came back full until the last, which ended with CHECK
  CONDITION, sense 0/00/00 with end of medium and incorrect length set, and the information field the number
  of bytes missing: 26 reads, 1767 lines, so the page length was found by the scanner (299 mm for an A4 sheet).
- The samples are inverted (255 is black). Lines come in the order the sheet is fed: a later sheet marked
  "top" and fed top edge first came out upright. (The first sheet came out upside down; it must have gone in
  bottom first.)
- A second OBJECT POSITION answered 3/80/03 (no paper): the end of the job.
- **Ending a job with a sheet loaded** (2026-11-30, firmware 0V00): that second OBJECT POSITION would take the
  sheet in. After a sheet was read and the next one loaded (byte 2 bit 7), ending the job either with nothing that
  moves paper (just MODE SELECT page `3A`) or with HALT (`31 04`) then CANCEL (`F1 04`), both answered GOOD, left
  the sheet held in the slot, unmoved and still reported loaded 5 s later; each time the next scan fed and read it
  normally. `USBScanner` halts and cancels, as on the iX500.
- The same sequence with the resolution changed (pre-read, SET WINDOW and reads sized for it) also scanned at
  200, 300 and 600 dpi in colour (2026-11-29): pages 1700, 2550 and 5100 pixels wide, as the window asks, reading
  51, 34 and 17 lines at a time. At 600 dpi a pen line showed no colour fringes, so the colour lines need no
  realigning there.
- Several sheets in one job (2026-11-29): the iX100 takes one sheet at a time, so the sheets went in one after
  another, each within the wait for the next sheet. Three sheets came back as three pages in the order fed,
  about 5 s apart. `USBScanner` sends the whole setup again (feeder, pre-read, mode pages, SET WINDOW, gamma,
  lamp) before each sheet's feed (`31 01`); the job ended when no sheet came within the wait.
- The scanner's own grey (2026-11-29): SET WINDOW with composition 2 instead of 5, the vendor colour code
  (descriptor 0x28) and RGB pixel order (0x2A) left 0, the downloaded gamma kept, and the pre-read's last byte 2
  instead of 5. The page came back as one byte a pixel (1274 × 634 at 150 dpi), upright, the paper white, so grey
  samples are inverted as colour ones are. The window bytes follow Scan's iX1600 grey transcript; the pre-read
  byte was a guess that worked.
- The limits page (INQUIRY `12 01 f0 00 90 00`, the same answer over USB as in ScanSnap Home's capture), with
  SANE's offsets: 600 dpi basic (u16 at 5) and maximum (0x0A), 50 minimum (0x0E); standard resolutions `ff fc`
  at 0x12 (60 to 600 dpi); the largest window 5184 × 21153 at 600 dpi (u32 at 0x14 and 0x18: 8.64 × 35.26 in);
  compositions `8f` at 0x1C (colour, grey, line art); paper handling `82` at 0x20 (a feeder, no duplex).

Byte 4 of the hardware status read `80` with no sheet and `00` once the sheet was being loaded.

**ScanSnap Cloud mode is a setting kept on the scanner** (2026-11-29). ScanSnap Home switches it in its Scan
window, and only with the scanner on USB; turning the scanner off and on does not change it. With it on, the
Scan button lights purple and every command that moves paper answers 3/80/33. The light turns blue while a
computer holds the scanner (ScanSnap Home open, or a `SETUP NET START` session over USB until `SETUP NET END`),
but that alone does not lift the block: inside such a session the first setup command after loading a sheet
still answered 3/80/33. With the scanner's **Wi-Fi switch off** it lit blue and scanned over USB normally, with
this package's `USBScanner` (`scansnip usb scan`): 1274 × 605 at 150 dpi for a short card, the job ended
cleanly. So for USB scanning, either turn Cloud mode off in ScanSnap Home or switch Wi-Fi off on the scanner,
or end the wait over USB as ScanSnap Home does (next section), which `USBScanner` now does.

The setup session over USB: SEND DIAGNOSTIC (`1D 00 00 00 10 00`) with the 16 characters `SETUP NET START ` or
`SETUP NET END   `, then RECEIVE DIAGNOSTIC RESULTS (`1C 00 00 00 40 00`); both answered GOOD, and the 64-byte
result started `00` (success).

ScanSnap Home's background helper (`SshResident`, started at login) holds the USB interface while it runs,
so no other process can open it (`IOUSBHostInterface` cannot be created). Its Wi-Fi tool stops the helper
before using USB; stopping it ourselves while it held the scanner left the scanner stuck (below).

**Stuck after an aborted run.** A process that failed in the middle and sent its halt commands with long
timeouts left the scanner accepting no transfers (every write timed out, `0xe00002d6`) though it stayed on
the bus; clearing the endpoint halt did not help, and closing and reopening the feed guide (which turns it off
and on) did. The first command after the scanner wakes can also fail once; a retry works.

### Two failed reads on main (2026-11-30)

A recheck of `scansnip usb scan --model ix100 --color color --resolution 150 --sheets 1` on main (`50e49f7`),
firmware 0V00, battery 100% (read over Wi-Fi), the scanner plugged straight into the Mac and waiting for ScanSnap
Cloud, failed twice the same way: the Cloud wait ended, the sheet loaded, the page started, then a USB read
failed and the tool ended the job. The tool reports the page as started before the feed, and its trace showed no
USB commands, so which command failed (the feed, SCAN, the pixel size read or an image read) is not known; the
sheet did pass through. No page was saved either time.

1. `USB read: Unable to send IO. (0xe00002ed)`, IOKit's "not responding". The scanner dropped off USB (gone from
   `ioreg`). The sheet came out and the Scan button flashed blue, then lit solid blue, still off USB; it came
   back only after the scanner was turned off and on and its cable reseated.
2. After that, `usb info` answered as before, then `USB read: Unable to send IO. (0xe00002e8)`, IOKit's
   "overrun" (a read that got more than it asked for). This time the scanner stayed on USB with the same
   registry entry ID, so it did not re-enumerate. The last hardware status read during the job was `00 00 80 00
   00 01 20 00` (byte 2 bit 7: a sheet loaded). The sheet came out and the button flashed blue, though after an
   error `USBScanner` halts and cancels, which left a loaded sheet in the slot on 2026-11-29 and 2026-11-30.

No cause in the code was found. The image reads (`readImage`, whole-line reads of about 0x3F738 bytes at 150 dpi in colour)
and `IOUSBHostChannel`'s transfers are unchanged since `83b59b6`, the 2026-11-29 checks that worked. Changes to
the iX100's USB scan since then, all suspects and none confirmed: the INQUIRY at the start of every scan (#25),
the hardware-status read before a clean end (#34) and the stop and poll change (#32). #34's own check on
hardware (2026-11-30, a throwaway program) read iX100 sheets of 634 and 638 lines; how its scans started is not
recorded. On the iPad the iX100 also drops off USB by itself (`0xE00002ED` among the codes there).

**A restart cleared it** (2026-11-30, the same day). The first attempt after the second failure, with no restart
in between, timed out on every USB write (`0xe00002d6`, TEST UNIT READY's command block), as in "Stuck after an
aborted run" above. Closing the feed guide did not turn the scanner off this time: it kept flashing blue and kept
its registry entry ID. Restarting it with the cable unplugged did (a new registry entry ID). Then `usb info`
answered, and a traced scan on main (`scansnip usb scan --trace` prints each USB command) read a sheet normally:
TEST UNIT READY, INQUIRY (96 bytes), hardware status, the Cloud wait ended, the sheet loaded, the setup, feed,
SCAN, pixel size 1274 × 2100, ten reads of 259,896 bytes, the last ending with end of medium and incorrect length:
1274 × 637. The job ended with a feed (3/80/03) and the Cloud wait was restored. So the code path, INQUIRY
included, works; the failures came from the scanner's state, cause unknown. Before the first failure the scanner
had been used that day over USB (a halt and cancel with a sheet loaded, then a scan reading it) and over Wi-Fi
(control command 0x40 reads), in an order not recorded; the second failure came after a Wi-Fi registration
(`scansnip info`, which registers and releases) and a broadcast discovery, but the same Wi-Fi `info` followed by
`usb info` and a traced USB scan worked (1274 × 642), so a Wi-Fi registration alone does not cause it. Nor does
#34's ending: a scan paused after its page while a second sheet loaded, so the clean end found it loaded and sent
HALT and CANCEL (both GOOD, the sheet held in the slot); `usb info` then answered, and a traced scan read the held
sheet (1274 × 640). Grey (1274 × 657, the scanner's own grey, one read of 261,170 bytes) and black and white
(1274 × 637) at 150 dpi worked the same day, so the iX100's USB scans are rechecked on main. Hardware status byte 4
read `80` in the `usb info` before each failure, but also at the start of the halt-and-cancel scan, which worked:
it does not predict a failure. If a USB scan fails like this, run it again with `--trace` only after restarting the
scanner with its cable unplugged.

### What ScanSnap Home sends on finding the scanner (USB capture)

A USB capture on Windows (2026-11-29, USBPcap, decoded with `scansnip decode-usb`; the capture is not in the
repository): the iX100 was plugged in in Cloud mode with ScanSnap Home quit, and stayed purple; opening ScanSnap
Home turned it blue. Home's whole conversation, in order:

1. TEST UNIT READY; INQUIRY of vital product data page `F0` (`12 01 f0 00 79 00`, then again for `0x8B` bytes);
   standard INQUIRY (36 bytes: `FUJITSU ScanSnap iX100`, revision `0V00`).
2. SEND DIAGNOSTIC `FIRST READ DATE ` with 11 more bytes: the computer's clock as year since 2000 (u16), month,
   day, hour, minute and second, then a signed 32-bit number of seconds that matched the computer's time zone
   offset with its sign flipped (UTC minus local time, as Windows counts it). All big-endian. The name suggests
   the scanner keeps the date of its first scan; not checked.
3. SEND DIAGNOSTIC `DEBUG,E2T,RED   `, then RECEIVE DIAGNOSTIC of 255 bytes: probably a read of a table in the
   scanner's EEPROM ("E2"). What the bytes mean is not known.
4. Hardware status (`C2`, 32 bytes): **byte 16 was `84`**.
5. **SEND DIAGNOSTIC `END WAITING SCAN`** (`1d 00 00 00 10 00`, the 16 characters only, no RECEIVE): GOOD.
6. MODE SELECT page `2C` four times (`00 00 00 00 2c 06 xx 00 00 00 00 00` with `xx` = `05`, `00`, `01`, `06`).
   These are what end the wait (below); what the bytes mean is not known.
7. Hardware status: **byte 16 now `80`**, and it stayed `80` for the rest of the capture.
8. SEND DIAGNOSTIC `GET POWOFF TIME ` then RECEIVE DIAGNOSTIC of 2 bytes (`10 1e`), and `GET BTR SAVE TIM` then
   2 bytes (`85 01`): the power-off settings, encoding not worked out.
9. Hardware status, read over and over (113 times in about 20 seconds); byte 18 read `64` (100) throughout,
   perhaps the battery level.

**Replayed from the Mac** (2026-11-29, iX100 firmware 0V00, Wi-Fi on, Cloud mode on, ScanSnap Home quit; the
scanner turned off and on between tries to start purple each time):

| Sent | Byte 16 after | Light | Paper commands |
|---|---|---|---|
| `END WAITING SCAN` alone | `84` a minute later | purple | refused, 3/80/33 |
| Home's whole sequence (with this Mac's clock in `FIRST READ DATE`) | `80` | blue | **a sheet scanned**, 1274 × 1163 at 150 dpi |
| `END WAITING SCAN`, then the four `2C` pages | `80` | blue | not tried |
| the four `2C` pages alone | `80` | blue | not tried |

So hardware status **byte 16 bit 2 means "waiting to scan for ScanSnap Cloud"**, and the **MODE SELECT page
`2C` writes end the wait**; `FIRST READ DATE`, the EEPROM read and `END WAITING SCAN` are not needed for it.
The wait stays ended after the computer lets go (the light flashed blue for a minute, then stayed blue) until
the scanner is turned off, when it starts purple again: the Cloud setting itself is unchanged. `USBScanner`
sends what Home sends: before a scan it reads the hardware status and, if bit 2 of byte 16 is set, sends
`END WAITING SCAN` and the four pages (`FujitsuUSB.endWaitingScan`, `FujitsuUSB.cloudWaitModePages`).

**Back to waiting.** On Windows the Scan button turns purple again as soon as ScanSnap Home quits (on the Mac it
stayed blue, probably because Home's helper keeps the scanner open). A capture of the quit (2026-11-29) shows
only three commands after the status polls: MODE SELECT page `2C` with `07` (`00 00 00 00 2c 06 07 00 00 00 00
00`), MODE SELECT page `3A` with `c0 11` (`00 00 00 00 3a 06 c0 11 00 00 00 00`; a scan's end sends `80 c0`
there), and TEST UNIT READY. From the Mac, the `2C` write alone put the scanner back: byte 16 read `84` again
about 1.8 s later, while the Mac still held the scanner, and the light turned purple. So page `2C`'s first byte
looks like an operation: `05`, `00`, `01` and `06` end the wait, `07` starts it again. `USBScanner` sends
`FujitsuUSB.resumeCloudWaitModePage` when a scan that ended the wait finishes, after errors too, unless
`Configuration.resumesCloudWaiting` is false. Checked on the iX100 (2026-11-29): a `scansnip usb scan` from
purple went blue, scanned, and turned purple again; the flag read `80` straight after the tool exited and `84`
a second later, so the scanner need not be held open while it switches. The ScanSnap Home app has no switch
for Cloud mode itself.

Twice the scanner dropped off USB (transfers failed with `0xe00002ed`, not responding) and came back only when
the cable was unplugged and plugged in again. The first time, with a sheet already loaded, it dropped straight
after `END WAITING SCAN` while its light stayed purple. The second time (2026-11-29) a scan started a few seconds
after the previous scan had put the scanner back to waiting; the wait ended, the sheet fed all the way through,
and the first image read failed; the light flashed blue, then stayed blue. The same scan run again after
replugging, with the wait on for longer, worked. The cause is not known: perhaps ending the wait so soon after
starting it.

Names and messages in ScanSnap Manager 7.2.70's files (read 2026-11-29, for interoperability; no code read)
point the same way: while the ScanSnap Cloud link is on, it will not scan over USB or Wi-Fi until that link is
turned off, it checks whether the device is "cloud enabled" or "cloud occupied" from the hardware status, and it
warns that a scanner can be taken over by a mobile device. So 3/80/33 most likely means "held by cloud or
mobile use"; no table in the files maps sense codes to messages, so this is inferred, not proven. The same
files name the registration results in an order that fits our codes (−2 password option, −3 wrong password,
−4 already occupied, −6 host ID not registered, −7 wrong host ID), making −5 most likely "unsupported interface
version"; name the status reply's fields (Wi-Fi status, battery status, battery level, Wi-Fi modes, signal
strength); and log the discovery reply's fields in an order suggesting offset 36 holds four bytes: set mode,
Wi-Fi mode, cloud status and device status.

### A USB scan just after power-on, and turning Cloud mode off (2026-12-12)

A recheck on 2026-12-12 (firmware 0V00, macOS 27.2, over IOUSBHost and IOUSBLib) failed after a power cycle: the
hardware status showed a sheet loaded and the Cloud wait (byte 16 `84`), `END WAITING SCAN` was GOOD, and the first
page `2C` write (`05`) answered CHECK CONDITION, 3/80/33. `USBScanner`'s Cloud steps had not changed since they
worked (2026-11-29 and 30), and the setup read over USB was as before (`WifiMode` 2, on its network, one computer
paired). Later that evening, the scanner plugged straight into the Mac and ScanSnap Home quit:

| What was sent | Result |
|---|---|
| `scansnip usb scan`, slot empty, the wait on | The wait ended (the four `2C` writes GOOD, byte 16 `80`); the sheet put in then scanned, 1274 × 635; the wait restored |
| A sheet put in while purple, then page `2C` `06` alone | GOOD; byte 16 `80` at once |
| The wait restarted (`07`), the sheet still loaded, then `05`, `00`, `01`, `06` | All GOOD |
| The same with `END WAITING SCAN` first (`USBScanner`'s sequence) | All GOOD |
| The same, then `scansnip usb scan` | Scanned 1274 × 634; the wait restored |
| A power cycle; a sheet put in at once; `scansnip usb scan` 26 s after the scanner came back on USB (byte 16 had turned `84` about 12 s in) | The wait ended (all GOOD), feed and SCAN GOOD, then the first image read overran (`0xe00002e8`) and every write after it timed out (`0xe00002d6`), as in "Two failed reads on main" above. Restarted with the cable unplugged |
| That restart; a sheet put in; only status reads for about 4 minutes; then `scansnip usb scan` | Scanned 1274 × 633; the wait restored |

So neither a loaded sheet, `END WAITING SCAN` nor the order of the `2C` writes causes the refusal. Both failures
came soon after power-on in Cloud mode; the same sequence worked minutes later. How long is soon is not pinned (26 s
failed, about 4 minutes worked), nor how the refusal and the overrun differ. The failures of 2026-11-29 and 30 above
(the scanner dropping off USB or overrunning a read) fit the same pattern, but their timing was not recorded.
Hardware status byte 17 read `80` after a power-on and `c0` after an earlier session's runs, and it stayed `80`
through the 4-minute run that worked, so it does not tell the two apart; its meaning is unknown.

**Turning Cloud mode off over USB.** ScanSnap Home's Wi-Fi tool clears ScanSnap Cloud's sign-in when it initializes
an iX500: `SETUP NET CMD` `0xF001` with 1, `0xF003` running `/usr/local/scanner/bin/cldcmu/erase_token`, then
`0xF001` with 0 (docs/PROTOCOL-iX500-WiFi.md, "Initialize"). Sent alone to the iX100 in a setup session, byte for
byte as Home sent them (`0xF003`'s header gives 16 + the path's length, `00 39`, not the 4080-byte buffer's), each was
answered done, `0xF003` with data `00 00 00 00` (its exit status, probably). The settings file (every key compared)
and the `DEBUG,E2T,RED   ` table did not change. **After a power cycle the Scan button never turned purple**, and
byte 16 stayed `80` for 2 minutes: Cloud mode was off. **Hardware status byte 6 read `20` in every read while Cloud
mode was on** (2026-11-30 and 12-12) **and `00` after**, so bit 5 is probably the Cloud setting (one change seen).
`USBScanner.turnOffCloudMode()` and `scansnip usb cloud-off` send exactly this (`FujitsuUSB.NetworkSetup`'s
`maintenanceRequest(on:)` and `eraseCloudTokenRequest`), on an iX100 only. `0xF003` runs any program it is given:
never send it another path. Afterwards page `2C` `07`, which restarts the wait in Cloud mode, was answered GOOD but byte 16 stayed `80` for 8 s (2026-12-13): it starts no wait once Cloud mode is off. Turning Cloud mode back on is ScanSnap Cloud's own setup with PFU's apps; not tried.

## Wi-Fi setup over Wi-Fi (control 0x40)

Checked on 2026-11-30 from a Mac, firmware `0V00`, with `WiFiScanner.readNetworkSetup(listNetworks:)` (`scansnip
wifi-setup`), twice: once without and once with the list of networks. Only the reads ScanSnap Home sends the iX500
over USB were sent (docs/PROTOCOL-iX500-WiFi.md, "Over USB: Wi-Fi setup and pairing"): opcodes `0x0A`, `0x01`,
`0x02`, `0x07` and `0x06`. No writes and no other opcodes.

**Request.** The layout comes from the ScanSnap iOS app's own `0x40` (opcode `0x0A`, in both iX100 captures of
2026-11-27; `VENS.WiFiTool.request` gives those 4100 bytes exactly) and the USB command's header. The body is the
USB `SETUP NET CMD` header with its first four bytes replaced, zero-padded:

| Body offset | Size | Value |
|---|---|---|
| 0 | 4 | `00 00 10 00`: big-endian 0x1000, the length of the block that follows |
| 4 | 4 | Opcode, little-endian (as over USB) |
| 8 | 8 | 0 |
| 16 | 4 | Length of the data wanted, little-endian (as over USB: 16 for `0x0A`, 0 for `0x01`, the file's length for `0x02`, 560 for `0x07`, 1928 for `0x06`) |
| 20 | 4080 | 0 (a payload would go here; none for these reads) |

ScanSnap Manager's names for the block's 16-byte header are opcode, offset and size, the fourth unnamed; which
names the 0 fields and which the data length is not known.

**Reply.** 4116 bytes: the 16-byte server header with status 0, then a 4100-byte body in the USB reply's layout
(`VENS.WiFiTool.reply` hands it to `FujitsuUSB.NetworkSetup.Reply`): `00 00 10 00` (where USB has the busy byte),
the opcode echoed at 4, zeros at 8 and 12, the data length at 16 and the data from 20, zero-padded. Each read is a
control command of its own: a new connection, sent the moment the greeting arrives, after registering.

**Session.** No Wi-Fi counterpart of `SETUP NET START` or `SETUP NET END` is known (Manager's files name only EXEC
WIFI TOOL CMD for Wi-Fi, and the iOS app sends `0x0A` alone), so none was sent. Every read answered without one.
The sequence was: register (mobile, factory password), status, the reads, release.

**What came back.** The same layouts as the iX500's over USB:

- `0x0A`: `02.02`, as on the iX500.
- `0x01` and `0x02`: the settings file (below).
- `0x07`: the 560-byte network state; byte 116 was 1 (on its network). It took about a second.
- `0x06`: the networks seen, in the same 60-byte entries (`WPA2`/`AES` and `OPEN`/`NONE`, strongest first). The
  scanner held the reply about 1.8 s while it looked, then answered on the same connection; no busy reply came,
  where over USB the host polls.

Afterwards the scanner still answered discovery and stayed on its network.

**The settings file** has the iX500's sections, in the order `[system]`, `[conn]`, `[ap]`, `[wlan]`, then
`[wlan2]` to `[wlan5]`, all empty (room for more networks, presumably). Differences from the iX500's keys: the
`[wlan…]` sections have `EeCertName`, and `[wlan2]` to `[wlan5]` have no IPv6 keys. `[wlan]` named its
authentication and cipher `MIX` and `AUTO`, words `0x06` does not use; `WifiMode` was 2.

**Secrets over Wi-Fi.** `PwdCode` decodes with the iX500 key to the factory password (the serial's last four), and
in both `[wlan]` and `[ap]` the decoded `SecKeyHex` is the WPA2 pre-shared key of the decoded `SecKey` (checked as
on the iX500, without reading the keys). So any client that registers with the scanner's password, the factory
one unless it was changed, can read the key of the network the scanner joins, over Wi-Fi and with no USB. The
factory password is the last four characters of the serial, which the scanner announces in its discovery name to
anyone on the network. An app using this must treat the reading as secret.

**ScanSnap Cloud.** The scanner is in Cloud mode and had just been turned on, which starts the wait for the cloud
(its Scan button was purple when this was planned; it was not looked at again). The reads answered all the same,
where over USB paper commands answer 3/80/33 during the wait, even inside a `SETUP NET START` session.

Not tried: `0x05` (read a file by path) and `0x09`, writes, the host table over Wi-Fi (no Wi-Fi command for it is
known), and `0x40` on the iX500 (open-scansnap's notes say ScanSnap Home's network setup calls do nothing on it).

## Wi-Fi setup over USB, from ScanSnap Home (2026-11-30)

One USB capture of ScanSnap Home for Windows (firmware 0V00), the user choosing the scanner's own access point
(Direct Connect) in Home's Wi-Fi settings. The session has the iX500's framing (docs/PROTOCOL-iX500-WiFi.md, "Over
USB: Wi-Fi setup and pairing"), with opcodes the iX500 captures did not have. Values were compared, not read.

Sequence: MODE SELECT page `2C` `07` and `3A` `c0 11`, TEST UNIT READY, `SETUP NET START`, `0x0A` (`02.0…`),
SEND DIAGNOSTIC `GET FIRMVERSION ` (32 bytes back: `0V00` then `ff`), `DEBUG,E2T,RED  W`, `0x05` (the same
`eeprom_info.ini`), then:

| Opcode | Payload | Reply data |
|---|---|---|
| `0x0104` | none | u32: 0, before and after `0x1013`; meaning unknown |
| `0x01`, `0x02`, `0x07`, `0x09` | as on the iX500 | as on the iX500 (the network state showed the scanner joined at 2.412 GHz) |
| `0x0B` | none; data length 3916 (`0xF4C`) | The saved networks: SSID, `MIX`, `AUTO`, the encoded key as digits, … (layout not worked out) |
| `0x0103` | none | u32: 2, the same as `[system] WifiMode` |
| `0x1013` | none; data length 0 | Busy about 4 s, then done, result 0. Probably the mode change; what it did is in the note below |
| `0x0102` | none; data length 712 (`0x2C8`) | The access point's settings: its SSID, `WPA2`, `AES`, the encoded key, addresses, lease 24 (`[ap]`'s values) |

Then `SETUP NET END` twice (both answered `00`) and Home's find sequence, including `END WAITING SCAN` and page
`2C` `05`, `00`, `01`, `06`.

**Pairing works on the iX100 too:** inside the session Home read an empty host table (`GET HOSTID LEN` 8), sent
`CLR HOSTID ADATA` (answered **`80 00`**, where the iX500 answers `00 00`), then `REG HOSTID DATA ` with its host
ID (answered `00 00`); the table then held that host (length 24).

**The settings file was the same before and after `0x1013`**: `WifiMode` 2, the home network still in `[wlan]`.
`[ap]`: `Essid` is the scanner's name (`iX100-<serial>`), `WPA2`/`AES`, `SecKey` decodes to the **whole
serial** (as on the iX500), `WpsState` 1, `SecKeyDisp` 1, `ApChannel` 0, `HiddenSsid` 0, netmask
`255.255.255.0`, `DhcpSvrMode` 1, lease 24. `PwdCode` is the factory password (the serial's last four). So anyone
who has the serial has the access point's passphrase and the scanner's password.

The scanner stayed on the home network after `0x1013` (Wi-Fi light solid blue, no `iX100-…` network), so Home's
choice did not start the access point; with `WifiMode` 2 (automatic) the scanner starts it only when it cannot
find its network at power-on.

**Direct Connect with no computer, checked 2026-11-30 (firmware 0V00).** PFU's documented button gesture: with
the Wi-Fi switch on and the feed guide closed, hold the Scan button and open the feed guide. The Wi-Fi light
flashed green, then turned orange, and `iX100-<serial>` appeared. It lasts until the scanner is turned off. A Mac
joined it with the serial as the passphrase and got an address from the scanner's DHCP server; then, with no
USB and nothing else configured, `scansnip discover` found it by broadcast (the scanner at its own address on
that network) and `scansnip info` registered with the factory password worked out from the discovery name and
read the firmware, battery and page counts. So **knowing the serial is enough to scan with an iX100**: the
passphrase and the password both come from it. Whether a scan over Direct Connect works was not tried.

**Our own read over USB (2026-11-30, firmware 0V00, `scansnip usb wifi --networks`).** After the scanner had been
restarted with its cable unplugged, the reads worked as on the iX500: version `02.02`, the settings file (sections
as over Wi-Fi: `WifiMode` 2, `[wlan]` `MIX`/`AUTO` with a key whose `SecKeyHex` is its pre-shared key, `[ap]` likewise), on its network, six networks seen (`WPA2`/`AES` and `OPEN`/`NONE`), one computer
paired. Two earlier tries failed on the first command (`0x10000003`, then `0xE00002ED`) and the scanner dropped off
USB until that restart.

**Joining from this package.** `joinNetwork` and `reapplyNetwork` take `WifiMode` 2 as well as 0, and send the authentication and cipher the scanner saved (`MIX`/`AUTO` here) rather than the seen network's
`WPA2`/`AES`. The iX500 saved exactly the words its join carried, so the iX100's `MIX`/`AUTO` probably came from the
join that set it up; no join to an iX100 has been captured, so that is an inference. With nothing saved (after
Initialize) the join carries the network's own words.

**Re-applying on the iX100, checked 2026-11-30 (firmware 0V00, `scansnip usb wifi --model ix100 --reapply`).** The
join carried `[wlan]` as saved (`MIX`/`AUTO`) with `WifiMode` 2, was answered busy for about 7 s, then done with
result 0. The whole session took 13.3 s; the scanner was on its network before and after, the settings file came
back unchanged and the one paired computer stayed. Afterwards it answered discovery at the same address (state
`00800001`) and `scansnip info` registered over Wi-Fi. So the iX100 takes a `MIX`/`AUTO` join in automatic mode.
A join to a new network with a typed passphrase (`--join`) has not yet run on it.

## The Scan button over Wi-Fi (2026-11-30)

Firmware 0V00, on USB power from the Mac with nothing using the USB side, in **Cloud mode** (USB hardware status:
waiting to scan for ScanSnap Cloud). `scansnip listen --port 0` (`WiFiScanner.standby`) made a mobile registration
naming a free UDP port (53743, then 65213 on a second run) and held it with heartbeats every 5 s. While the iX500
was held the same way by the same Mac on 55265:

- A press with no sheet in flashed the button blue, and the notice reached the named port from the scanner's
  address: event `00 00 00 01`, bytes 12–15 zero, counter 2, the iX500's layout. Any port works: the scanner
  sends to the one the registration names.
- With `--scan` (colour, 150 dpi) and a marked slip loaded, the press (counter 3) started the usual one-sheet job
  on the same registration, and the page came back over Wi-Fi 3.9 s later: an 854 × 615 JPEG, cropped. Nothing
  went to the cloud. So a Wi-Fi registration takes the button from Cloud mode, and over Wi-Fi the Cloud wait does
  not block feeding, as it does over USB (3/80/33).
- Discovery read state `00800007` before the first registration and `00800001` after each release.

- **On battery** (USB unplugged, 100%), a third run: the press (counter 4) scanned the marked slip as before (851 ×
  612, 3.9 s after the press). The session stood by, and a **second press** in the same session (counter 5) scanned
  again with no new registration; Ctrl-C released it. The scanner was in Cloud mode throughout (the user saw it
  set); discovery showed `00800007` before registering, as in the runs on USB power.

- **Rechecked after the standby fixes** (2026-12-01, `main` at 0366487, ryanhunt/scansnipswift#45; battery 100%).
  `scansnip listen --scan --trace`, a marked slip loaded: the press (counter 2) was followed by the hardware-status
  read on its own connection, closed before the scan opened its own (no overlap), and the page came back 4.0 s after
  the notice. The job ended 10 s later with no next sheet, the session stood by, and Ctrl-C released it (control
  `0x12`); `scansnip info` was answered straight after, not busy. A stop between the notice and the status read and
  a notice from a new address are covered by simulator tests only.

**A long receipt stops with a jam** (same day, on battery at 90%, byte 18 of the hardware status `5a`). A receipt
longer than 37 cm, loaded and started with the button (colour, 150 dpi, the automatic block with its 895 mm window):
the read answered CHECK CONDITION 3/80/01 (jam, or a page longer than the maximum) 11.4 s after the press, with no
image; the job ended and the session stood by. The button did not flash when held and the hardware status after the
notice read byte 4 `01`, with no hold bit, so the iX100 has no long-press mode (PFU's help gives the hold for the
iX500 only, and long pages up to 863 mm for both). The time fits the 360 mm custom-size limit, so the iX100 most
likely takes long pages only when the host asks for them with some byte of the parameter block other than the window
height, which the iOS app's captures never showed: capture the app scanning a long strip to find it. PFU's iX100
specifications (PFU Australia's product page, read 2026-11-30) agree: 216 × 360 mm at most for a normal scan, long
paper up to 863 mm, available in every quality mode except Excellent; no button is mentioned. The scan above used
fixed colour at 150 dpi, a block the app was never captured sending. Tried next with the captured automatic block
(automatic colour and resolution, byte for byte the app's): the same 3/80/01 11.4 s after the press, no image. So the
hardware status after this notice read byte 7 `5e` (`00` before).

**The iOS app jams the same way** (capture, same evening): scanning the same receipt, the app sent `D8`, the
128-byte `D4` block for automatic colour at 200 dpi (byte for byte the block this package builds for those settings,
window 895 mm), `D5`, `E0`, then one read of 0x40000; the read answered CHECK CONDITION 8.6 s later, sense 3/80/01,
and the app reported a paper jam, then sent `D8` and, 18 s later, `D6`. So there is no hidden long-page byte or
command: the same settings ask for long pages, and the iX100 stopped this receipt itself, while the iX500 scanned
the same receipt whole (500 mm, docs/PROTOCOL-iX500-WiFi.md). Thermal receipts can be lighter than the specification's
52 g/m². Whether a long sheet of ordinary paper gets past 360 mm on the iX100 is not yet checked. Hardware status
straight after the notice: `00 00 80 00 01 01 20 00 … c0 80 5a`.

Not yet checked: what the button does in Cloud mode with no registration held (presumably the cloud, as before).

## Blank-page removal is done on the scanner (2026-11-30)

Two captures of the ScanSnap Home iOS app on an iPhone (iOS 27.2.1) and the iX100 (firmware 0V00), each scanning
one completely blank sheet with the same settings (automatic colour and page size, 200 dpi), the first with the
app's "Remove blank pages" on and the second with it off:

- **On:** `D4` byte 8 `E0`. The read returned only the chunk header (`00 00`) and end-of-medium sense, residual
  `0x3FFD5`, and the app said every page was recognised as blank.
- **Off:** byte 8 `80`, every other byte of the 128-byte block the same. The read returned a 22 KB grey JPEG,
  1128 × 790: the scanner had cropped the blank sheet but sent it.

The commands around it (`D8`, `D4`, `D5`, `E0`, the read, REQUEST SENSE, `D8`) were the same in both. So the
iX100 judges and drops blank sheets itself; the app only reports the empty read. The rule for what counts as
blank is the scanner's; one nearly blank sheet with an edge shadow scanned with removal on (see "Sheets, blank
pages and large pages"). `IX100ScanParameters.removesBlankPages` (default true, as in the app) sets the byte, and
`scansnip scan --keep-blank` turns it off.

**Checked from a Mac** the same day (battery 42%): `scansnip scan --keep-blank --resolution 200` with one
completely blank sheet gave a page, a grey JPEG of 1136 × 792 (all near white), where removal on gives none.

**Both bits are needed** (same evening, battery 42–56%, a local build that set byte 8 by hand, 200 dpi, one
completely blank sheet each): with `C0` the sheet came back as a page (1151 × 801), with `A0` too (1147 × 802),
and with `E0` the same kind of sheet came back empty (residual `0x3FFD5`). So neither `0x40` nor `0x20` alone
turns removal on; the two may be one two-bit field (perhaps a sensitivity), but only `00` and `11` have been
seen from the app.

The iX500 over Wi-Fi honours `E0` too: it dropped both sides of a blank slip that `80` returned
(docs/PROTOCOL-iX500-WiFi.md, "Blank pages: on the computer over USB, on the scanner over Wi-Fi"), though ScanSnap Home removes the
iX500's blank pages on the computer over USB.

Not yet checked: blank pages from the iX100
over USB, whose commands are Fujitsu's SCSI set, not `D4`.

## Two slips side by side (2026-12-01)

The iX100 is advertised as scanning two documents at once. To see whether the scanner or the host splits them,
two blank slips with a pen mark each were fed together, side by side, over Wi-Fi (firmware 0V00, battery 100%,
`scansnip scan --trace`, automatic settings with blank-page removal on). Both slips went through the scanner.

- The sequence was the usual one: `C2` (sheet loaded, `00 00 80 00`), `D8`, the 128-byte `D4`, `D5`, `E0`, one
  read, REQUEST SENSE, `D6`.
- The single read returned one colour JPEG, 919 × 1199 at 300 dpi (about 3.1 × 4 in), cropped to **one** slip.
  The other slip was not in the image. The sense was key 0, end of medium and incorrect length (`f0 00 60`), as
  for a normal page, and the hardware status then showed the slot empty (`00 00 00 80`).

So `scansnip` lost the second slip without an error. It was not the crop: the scanner had kept it as a second
image, which the tool never asked for because it ended the job (`D6`) straight after the first read.

**What the iOS app does** (capture the same evening, two pen-marked slips side by side, 200 dpi automatic colour,
blank-page removal off; the app showed two pages, both slips whole). It runs **one job** and counts images up:

1. `D8`, the 128-byte `D4`, `D5`, `E0`, `READ` image 0 (byte 10 of the CDB `00`): a 15 KB JPEG whose chunk
   header is `00 00`, then REQUEST SENSE (key 0, end of medium, incorrect length).
2. `C2` at once: byte 2 still `80`, so the scanner holds another image ("loaded").
3. `E0` again, `READ` image 1 (byte 10 `01`): a 16 KB JPEG, chunk header `01 00`, the second slip; REQUEST SENSE as
   before.
4. `C2` now `00 00 00 80` (slot empty). The app polls `C2` about every 0.1 s for 18 s (188 reads) waiting for
   another sheet, then sends `D6` on the same connection.

So the two slips come from the scanner as two images; nothing is split on the host. A client gets both by checking
`C2` byte 2 after each image and, while it is set, sending `E0` and reading the next image index in the same job.
The same loop is how the app scans several sheets in one job.

**This package now does the same** (`WiFiScanner`, checked the same evening with two more slips): after each
image it reads `C2` and, while byte 2 is set, sends `E0` and reads the next index before `D6`. The two slips came
back as two pages, 874 × 1192 and 838 × 1206, each cropped to its own slip; the second read took 0.2 s. It still
starts a new job for each sheet put in later.

**Over USB the scanner splits nothing** (same evening, iX100 plugged into the Mac, `scansnip usb scan --model
ix100`, 150 dpi colour, Fujitsu's SCSI set): one feed gave one raw image of the whole window, 1274 × 619 (8.5 × 4.1
in), with both slips side by side on the grey background, both whole. After the read the hardware status read the
slot empty (`00 00 00 80`), so the scanner held no second image. Over USB the iX100 crops nothing, for one sheet as
for two; splitting the slips, as ScanSnap Home presumably does, is image work on the host.

## What ScanSnap Manager's files say

Facts read on 2026-11-29 from ScanSnap Manager 7.2.70 for Mac and its Wi-Fi setup tool, for interoperability:
its help pages, string tables and property lists, and the names and type layouts left readable in its programs.
No code was disassembled and the apps were not run. Layouts below are what those names say; anything not
also seen on the wire is marked as such.

**Consumables.** The scan-channel command `D9` is GET CONSUMABLES INFO: three u32 and 20 reserved bytes, which
matches our 32-byte read. The iX500 has one consumable, the roller set (pick and brake roller), with a
suggested replacement every 200,000 sheets (`ScanSnapModel.rollerSetReplacementSheets`); the window shows the
total page count and the roller set count, each with its own reset. Models with a separate pad count a third
value. The iX100 has no consumables (the window is not shown for it), which fits its three equal counters.
A RESET CONSUMABLES INFO command takes one byte, probably which counter; its opcode is not in the files. Over
USB the iX500 reads and clears the counts with SEND DIAGNOSTIC (`READ COUNT`, `READ COUNT CLR X`).

**Capabilities** (help pages):

| | iX500 | iX100 |
|---|---|---|
| Sides | duplex (default) | one side; "continue scanning" on by default |
| Image quality, colour/grey | Normal 150, Better 200, Best 300, Excellent 600 dpi | same |
| Image quality, black and white | 300, 400, 600, 1200 dpi | same |
| Custom paper size | 50.8–216 × 50.8–360 mm | 25.4–216 × 25.4–360 mm |
| Long pages | up to 863 mm: hold Scan 3 s or more, until it flashes | up to 863 mm |
| Multifeed detection | ultrasonic | none |
| Blank-page removal | on by default | on by default |

Automatic quality picks Better for pages longer than 148 mm and Best for shorter ones; Excellent turns long-page
scanning off. Whether the black-and-white resolutions come from the scanner or from the computer is not known.

**Errors.** Manager distinguishes paper jam, cover open, no paper, double feed, paper protection, lamp,
battery not installed, battery temperature, and the generic invalid-command and transfer errors. Its scanner
classes check sense key 3 (with qualifiers 01, 02, 07, 13), key 4, key 5 (codes 20, 24, 26, 2C) and key B. No
table pairs a sense code with a message, so the library keeps its own mapping (`SCSISense`). The iX100 has its
own wording for a jam: a jam or a page longer than the maximum.

**Notices.** The 48-byte notice has the event at 8, two sensor bytes at 12, two operation-panel bytes at 14
and the sequence number at 16 (our counter). Event names include a scan-button press, a long press (most
likely the 3-second press for long pages) and a warning before battery power-off; their codes are not in the
files beyond those we saw.

**Power.** Auto power-off can be Never, 1, 3, 5, 10 or 15 minutes, or 1, 2, 4 or 8 hours. Defaults: the iX500
turns off after 4 hours; the iX100 after 4 hours on USB power and 5 minutes on battery. The timer restarts on
loading, scanning, switching users or waking the computer. GET/SET POWER INFO (`E6`) and the battery save
mode (`EB`) both carry 4 bytes with no field names. A guess not yet checked: in `EB`'s `05 01 00 xx`, `05` is
the 5-minute battery default and `01` means on.

**Wi-Fi setup.** Control command 0x40 is EXEC WIFI TOOL CMD. Manager's block is 4096 bytes: a 16-byte header
of four u32 (its names: opcode, offset and size; the fourth is unnamed) and 4080 bytes of data. On the wire the
block follows a big-endian u32 length (0x1000), 4100 bytes in all, with the opcode first, little-endian
(inferred from the bytes we sent); opcode 0x0A asks for the functional version. The layout is now worked out:
see "Wi-Fi setup over Wi-Fi (control 0x40)". Field sizes in the type names:
SSID 33 bytes, security 7, cipher 5, key 193, and IPv4 settings as a flag and three 16-character strings, which
suggests text values. The host table has room for 31 computers (from a type name; medium confidence). Over USB the same commands go through SEND DIAGNOSTIC (`SETUP NET START`, `SETUP NET CMD`, `SETUP NET
END`), next to the host-table ones (`REG HOSTID DATA`, `CLR HOSTID ADATA`, `GET HOSTID LEN`, `GET HOSTID
DATA`). The tool's functions include listing access points, WPS (push button and PIN), Wi-Fi and IP settings,
and the iX100's own access point. The iX100 has two modes, access-point connect (joins a network) and direct
connect (its own network with a DHCP server and WPS), plus an automatic mode that falls back to direct when no
access point answers; 802.11b/g/n. Tool timeouts: WPS 185 s, network 30 s, search 5 s.

**Other.**
- Wi-Fi client defaults: largest read 0x300000 bytes (we read 0x40000), 0x20000 when front and back are
  interleaved; ports 52217 and 55264.
- There are two registration layouts, the one we send and a newer one that also carries the app and the
  computer's name. That one is probably why the iOS app sends 352 bytes.
- Wi-Fi status reply fields, in order: error, battery status, battery level, the scanner's configured and
  current Wi-Fi mode, signal strength (four levels in the UI). So the status word we read as 3 may be the
  signal strength; not yet checked.
- READ has variants for the pixel size, the paper size, multifeed and the carrier sheet. START JOB has a
  "clear counter" flag.

## Open questions

0. What MODE SELECT page `2C`'s values mean (answered in part, 2026-12-12: `06` alone ends the Cloud wait); what
   Home's page `3A` `c0 11` on quitting does; whether the discovery state (`00800002` in Cloud mode) shows the
   wait over Wi-Fi as hardware status byte 16 does over USB; how long after power-on in Cloud mode a USB scan is
   safe; and what hardware status bytes 6 and 17 mean (byte 6 `20` with Cloud mode on, `00` off).
1. `D4` combinations not captured: fixed colour with a fixed resolution, black and white at a fixed
   resolution, page sizes other than A4, and the meaning of the constant bytes. Answered (2026-11-30): byte 8
   turns blank-page removal on (`E0`) or off (`80`), and needs both of bits `0x40` and `0x20`.
2. The two bytes in front of a continuation read's copied segments (`13 8f`, `8e b8`).
3. Answered: the iX500 accepts a mobile registration too (docs/PROTOCOL-iX500-WiFi.md, "Over Wi-Fi",
   2026-11-30).
4. What −6 means exactly, and what the iX100 returns to a paired host.
5. The discovery state word `0x00800007`, the `SAV2` probe, and status word 2 versus 3.
6. Control command 0x40's other opcodes (0x05 and 0x09 were not sent; writes are not to be tried blind), whether
   it reads the host table, whether the iX500 answers it, and the opcode of RESET CONSUMABLES INFO.
7. The iX100's own access-point mode (the scanner as the network).
8. USB: the scan sequence with Fujitsu's SCSI set, and what byte 4 of the hardware status (`80` on USB,
   `00` over Wi-Fi) means.
9. Whether the status word (3, or 2 after power-on) is the Wi-Fi signal strength, and what the iX500's
   `D9` counters hold after a roller change.
10. Which models answer the `SAV2` and `V2ss` search packets. (The iX1300 speaks `VENS`: answered from
    [public notes](ROADMAP.md#public-wi-fi-notes-for-other-models), 2026-12-24.)
11. Whether `REG HOSTID DATA` without `CLR HOSTID ADATA` adds a computer to the host table instead of
    replacing them all. Answered on the iX500 (2026-11-30): neither; it is refused (`ff 00`) and the table is
    unchanged, and a second `REG` after `CLR` and one `REG` is refused too: the table holds one computer
    (docs/PROTOCOL-iX500-WiFi.md).
12. Answered (2026-12-01): two slips side by side come back as two images in one job ("Two slips side by side").
