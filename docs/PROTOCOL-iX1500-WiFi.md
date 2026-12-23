# ScanSnap iX1500 Wi-Fi protocol

Observed by scansnipswift on 2026-12-05 and 2026-12-06 with an iX1500 (INQUIRY revision `AB00`) on a home Wi-Fi
network. scansnipswift speaks it with `SSNR` and `IX1500Scanner` over Wi-Fi, and with `SSNR.USBPanel` and `USBScanner` over
USB; these notes are what that code rests on. Sources:

- a read-only request from a Mac: discovery, device name (`0x13`) and the profile list (`0x41` sub `0x0100`), with
  no registration;
- a capture of ScanSnap Home for macOS adding the scanner over Wi-Fi, recorded with `tcpdump` on the Mac. The first
  attempt failed because the scanner's own settings screen was open; the second, after closing it, worked.

The captures stay private; only the facts below were taken from them. ScanSnap Home for Windows driving the same
scanner over USB (2026-12-07) is in [Over USB](#over-usb-scansnap-home-for-windows-2026-12-07): the same JSON calls,
carried by SEND and RECEIVE DIAGNOSTIC.

Read [ScanSnack's iX1500 notes](https://github.com/elte0/scansnack/blob/main/docs/protocol-ix1500.md) (MIT) first.
They give the framing (`u32 length | "ssNR"`, a 32-byte client header, a 16-byte server header and greeting),
discovery, registration (`0x11`), the JSON call (`0x41`), the SCSI tunnel, the scan sequence and the touch panel's
Scan notice, all checked by ScanSnack on its own iX1500. This file lists what we saw and where it differs.
Everything here is from one scanner over two days and is not yet checked again.

## What the touch panel shows

The panel's tiles are the scanner's **profile list**: JSON that computers read with sub `0x0100` and write back
whole with sub `0x0110`. The panel draws them; a client cannot draw on the screen or change its layout. Each profile
names its owner (`user_id`, `user_name`, `host_address`), so the panel can show one computer's profiles at a time.

| Field | Seen | Note |
|---|---|---|
| `prof_id` | 32 hex characters | new for each profile Home creates |
| `user_id` | 32 hex characters | the owner: the `current_user_id` the owner announces in sub `0x0210` |
| `user_name` | the computer's name | empty in one group, probably a phone or the default |
| `host_address` | the owner's IP, or empty | empty for the Scan to Cloud profiles |
| `prof_name`, `prof_desc` | text | the tile's label and a description |
| `disp_order` | 1, 2, ... | the order on the panel, across all owners |
| `icon_id` | numbers | from the scanner's own set: 1 ScanSnap Home, 2 Business Cards, 3 Scan to Email, 7 Scan to Folder, 12 Photo Album, 21 Scan to Cloud, 24 Receipts |
| `color_id` | 1, 2, 4 | one per owner on this scanner, so possibly the owner's colour rather than the tile's |
| `prof_type` | 0, or 1 for Scan to Cloud | |
| `classification_type` | 1, 2, 3, 4, 6 | 6 for automatic document types, 2 cards, 3 receipts, 4 photos, 1 others |
| `scan_info` | one entry per document type | `doc_type` (`document`, `card`, `receipt`, `photo`, `unclassified`), `color_mode`, `resolution`, `paper_handling` (`both`, `single`), each with its `_select` list, and `service_name` |
| `scloud_info` | object or `null` | ScanSnap Cloud: `access_token`, `refresh_token`, `username`, `password`, `api_url`, `auth_url`, `notify_url`, `isCloudEnabled` |
| `feed`, `feed_select`, `use_default`, `sdk_prof`, `operate_limit`, `scan_limit`, `prof_revision` | as in ScanSnack's template | |

## Which tile was tapped (2026-12-06)

From a capture of ScanSnap Home for macOS adding two profiles, scanning, and deleting them on a factory-reset
scanner:

1. **Scan on the panel** sends the 48-byte notice to the host port (55265) three times, 0.5 s apart, as ScanSnack
   describes: u32 at 8 is `1`, byte 16 a counter, the scanner's IP and MAC at 20-29. `C2` byte 4 reads `01` for
   one poll at the same moment.
2. **Home then asks which profile with sub `0x0200`** (no body). The reply is `{"profiles": [<one profile>],
   "version": 3}`: the tile shown on the panel, with every field a `0x0100` profile has. This is how a host learns
   the tapped tile. Not in ScanSnack's notes.
3. Home read `0x0100` and scanned (`D5` ...), without sending `0x0610` first.

The `0x0200` reply named Capture test A although Home's last `0x0810`, 23 s earlier, had named Capture Test B,
so it reports the panel's own choice, not the host's. Choosing a tile on the panel sent nothing over the network
(no notice, no `C2` change): a host learns it only by asking `0x0200` after the Scan notice.

**A scan started from Home's window** (the other three scans) is `0x0810` naming the profile, `0x0100`, `0x0610`
with the same `prof_id`, then `D5` ...; no notice comes from the scanner.

**Home tells the panel which tile to show with sub `0x0810`:** `{"version": 1, "prof_id": <id>, "req_mode": 1}`,
answered with status 0. Home sent it after adding a profile (naming the new one), after deleting (naming
ScanSnap Home), and each time a profile was chosen before a scan. So a host can put its own tile in front.

**The `0x0110` write on a reset scanner** carries `conn_user` (`users` and `select`, sent back as read), `version`
3 and the whole profile list. Adding a profile appended it at the next `disp_order` with `prof_revision` 1; deleting
one removed it and renumbered `disp_order` from 1. Each write was followed by three notices to UDP 53220 (u32 at
8 is `0x30`, byte 16 the same counter as the Scan notice), then `0x0810`, `0x0100`, `0x12` and `0x11` with
flag 0. Home sent `0x12` and `0x11` with flag 5 before each write, so writes go in the pairing state, as ScanSnack
found.

**Icons:** the letter icons A and B are `icon_id` 66 and 67. Home's picker offers 100 icons (pictures, then 0-9,
then A-Z); the picker's order does not match the numbers (Photo Album is 12, Scan to Cloud 21, Receipts 24).

**Settings changed on the panel** (2026-12-13, firmware AB00, from a Mac over Wi-Fi): with our tile changed on the
panel to simplex and black and white, the `0x0200` reply after Scan had `scan_info` `[{"doc_type": "document",
"color_mode": "monochrome", "paper_handling": "single", "resolution": "auto", "long_page": true, ...}]` with the
`_select` lists we wrote. So the panel's choice reaches the host in the tile's profile, and the host applies it
(`SSNR.ScanSettings`). Written by us over USB (2026-12-13), `resolution` `normal`, `fine`, `superfine` and
`excellent` showed as Normal, Better, Best and Excellent, `color_mode` `gray` as Gray, and `paper_handling` `single` as
Simplex. A tile changed on the panel and scanned showed its written settings again afterwards, with no write from us:
a panel change lasts one scan.

**Auto on the panel.** [Ricoh’s iX1500 touch panel guide](https://www.pfu.ricoh.com/imaging/downloads/manual/ss_webhelp/en/help/webhelp/topic/ope_lcd_window.html?model=ix1500)
describes automatic colour detection for each document (colour, grey or black and white). For Auto quality,
the guide specifies Best when the shorter edge measures 115 mm or less and Better above 115 mm.
We have not verified this cutoff on hardware.

The guide lists these output resolutions.

| Quality | Colour / grey | Black and white |
|---|---|---|
| Normal | 150 dpi | 300 dpi |
| Better | 200 dpi | 400 dpi |
| Best | 300 dpi | 600 dpi |
| Excellent | 600 dpi | 1200 dpi |

The 1200 dpi value is [produced in software](#1200-dpi-made-by-scansnaps-software-not-the-scanner-2026-12-12).
ScanSnip caps black and white at 600 dpi. When both colour and quality are Auto, ScanSnip uses the app's
colour mode and resolution over Wi-Fi and USB. It does not apply the paper-size rule above.

**Profile settings:** Home wrote `paper_handling` `single` and `color_mode` `color` for a profile set to simplex
and colour, and `both` and `auto` for the defaults. Home's file format, title and save folder are not in the
profile. The `E9` and `D4` blocks Home sent were the same for both profiles (colour, both sides, automatic), so
Home applies those settings on the computer.

**`scloud_info` is handed to anyone.** Sub `0x0100` answered a client that had not registered or paired, so if a
profile were set up for ScanSnap Cloud, its tokens and password would go to anyone on the network who asks. On this
scanner they were empty and cloud was off. Never log a `0x0100` reply as it is.

## Differences from ScanSnack's notes

- **The profile list is version 3, and the user list is not always there.** Before a factory reset the `0x0100`
  reply was `{"profiles": [...], "version": 3}` with no `conn_user` (ScanSnack's open question 13, its issue #19),
  so ScanSnack's write, which needs `conn_user.select`, would fail. After a factory reset and adding the scanner
  to ScanSnap Home on one Mac (2026-12-06) the reply had `conn_user` again: `select` is `{"id": <host ID>, "kind":
  1}`, and `users` holds one entry (`app_ver` 1, `color_id` 1, `host_id` 16 hex characters, `icon_id` 9, `name`
  the computer's name, `prof_stat` 1, `scloud_user` empty). Why the list was missing before is not known (perhaps
  no computer was selected on the panel). The user's `host_id` is not part of its profiles' `user_id`; the
  profiles' `user_name` is the user's `name`.
- **A reset scanner added to Home holds five profiles**: ScanSnap Home, Scan to Folder, Scan to Email, Business
  Cards and Receipts (icons 1, 7, 3, 2, 24, colour 1). Unlike the earlier add, no Scan to Cloud profile.
- **The write is the whole list with ours appended** (sub `0x0110`, body `{"version": 3, "profiles": [...]}`):
  Home read 24 profiles and sent back all 24 unchanged and in the same order, with six of its own at `disp_order`
  25-30 under a new `user_id`. It ended with exactly 30 profiles; whether 30 is the scanner's limit is not checked.
- **Sub `0x0410` cancels pairing** (probably): sent with the same JSON as `0x0210` 0.7 s after a pairing
  registration, when the panel was busy, then `0x12`. Not in ScanSnack's notes.
- **Home did not finish pairing with `0x11` flag 0**, which ScanSnack sends after writing profiles. Home's ending was
  `0x30`, `0x12`, `0x30`, then `0x0210` and `C2` reads.
- The `0x11` reply was 20 bytes with `01000000` at offset 12 and four zero bytes, in both attempts.

## Adding the scanner (ScanSnap Home for macOS)

1. **Search:** three probes (`VENS` flag 0x0010, `ssNR` 0x0100, `V2ss` 0x1000) to the broadcast address from UDP
   55264, three times 0.5 s apart. The scanner answers each round with its 144-byte `ssNR` reply. No Bonjour.
2. **Scan channel** (TCP 53218): INQUIRY, INQUIRY page `F0`, `E7`, one `C2`.
3. **Control channel** (TCP 53219, one connection per command): `0x13` (device name), `0x0100`, `0x30` (answered
   `3`), `0x11` with flag 5 (pair) and host port 55265.
4. **First attempt, settings screen open:** `0x30` again, then sub `0x0410`, then `0x12`. Home showed setup as
   failed. The `C2` read before it had byte 16 `d0` and byte 20 `80`; in the second attempt they were `80` and `00`,
   so `d0` may mean the panel is busy (not checked).
5. **Second attempt, panel idle:** `0x13`, `0x0100`, `0x30`, `0x11` flag 5, sub `0x0210` (announce:
   `host_address`, `function_level` 2, `current_user_id`, `host_port` 55265, `version` 1), `0x0100`, then the
   `0x0110` write.
6. **During the write** the scanner sent three 48-byte `ssNR` notices to UDP 53220 (u32 at 8 `0x30`; byte 16 `04`,
   a counter, as the later capture showed), with its IP and MAC at 20-29 (perhaps the panel taking the new list). The write's acknowledgement came
   about 3.6 s after it was sent.
7. Then three `D9` reads on new scan connections (32 bytes: one value three times, then zeros; meaning unknown),
   the 12-byte heartbeat replies on UDP 52217, `0x30`, `0x12`, `0x30`, a `0x0210` about 10 s later, and `C2` reads.

## Adding a user and profile of our own (2026-12-06)

With ScanSnap Home quit and the scanner idle (`C2` byte 16 `80`), a script on a Mac added a "ScanSnip" user and
one profile, with its own locally administered MAC and host ID (the MAC shifted left 16 bits, as Home makes its
own), a new `user_id` and host port 55266:

1. Scan channel opened as Home does (INQUIRY, page `F0`, `E7`, `C2`); `0x13`; `0x0100`, kept as a backup; `0x30`.
2. `0x12`, then `0x11` with flag 5: answered `01000000`, and `C2` byte 16 went to `e1` (pairing).
3. `0x0210` with our `user_id` and port; `0x0100` again; `0x0110` with the user list plus our entry (`icon_id` 9,
   `color_id` 2), `select` sent back unchanged, and the profile list plus ours (Home's document template,
   `icon_id` 68, `disp_order` 6). Acknowledged with status 0 after 1.8 s.
4. `0x30`, `0x12`, `0x11` with flag 0: answered `01000000`, and `C2` byte 16 went back to `80`.

The next `0x0100` listed both users and all six profiles, with `select` unchanged. A host that is not selected on
the panel can write the list, and the scanner leaves pairing after `0x11` flag 0 even though that host is not the
selected one. The panel showed the new tile as a red letter C: `icon_id` 68 is C (so the letters run A = 66
onwards) and `color_id` 2 is red.

## Standing by as our own user, and scanning from its tile (2026-12-06)

`IX1500Scanner` (`scansnip ix1500 listen`) connects as the user added above and scanned a marked slip from its tile:
both sides, 300 dpi colour JPEG, upright, 2608 × 1408.

- **The scanner keeps only the chosen user's profiles.** `0x0100` returns the profiles of the user chosen on the
  panel, and `conn_user` lists every user. Choosing another user on the panel empties the list; the panel shows
  "Waiting for the user [name] to connect..." until that user's host connects and writes its profiles, and after
  some time "The device is not responding". ScanSnap Home wrote its five back as soon as it connected. A tile
  written for a user is therefore lost at the next switch unless its host writes it again: the client must keep
  its own profiles and write them whenever its user is chosen.
- **That write needs the pairing registration.** `0x0110` while plainly connected (after `0x11` flag 0) was
  refused with a 20-byte reply; the same write between `0x11` flag 5 and flag 0 (step 2 to 4 above) was taken.
  `IX1500Scanner` writes back every user the scanner lists, with its own profiles replacing any of its own.
- **Noticing the switch.** Once, the host got notice kind `0x11` to its host port right after its user was chosen;
  another time nothing came. `C2` names the chosen user: bytes 32-39 changed to the new user's host ID within a
  second of choosing it on the panel, while byte 16 read `d0` (the user list open), then `e0` once that user's host
  had connected and written its profiles. `IX1500Scanner` watches those bytes (`SSNR.chosenHostID`) in the status
  it polls and connects again (registration, then the write) when they become its host ID.
- **Registering while another user is chosen is accepted** (`01000000`), but the panel greys out Scan until the
  chosen user's host connects.
- **The Scan notice and scan** went as for ScanSnap Home: notice kind 1, `0x0200` named our profile, then Home's
  `D5` ... `D6` sequence on the polling connection.
- **`0x0410` is not needed to leave.** A first run sent it on quitting, as Home does; the profiles were found gone
  afterwards, which the panel switch explains, but the client now sends only `0x12`.

## Adding a user from the library

`IX1500Scanner.addUser()` (`scansnip ix1500 add-user`) follows the script above, with two differences. It writes the
user only, not its profiles: the scanner keeps only the chosen user's profiles, so tiles written while another user
is chosen would show on that user's panel. `standby()` writes them once the user is chosen. And it writes nothing
if the scanner already lists the identity's host ID. `IX1500Scanner.Identity.generate(name:)` makes the identity: a
random locally administered MAC and user ID. Checked 2026-12-06 with ScanSnap Home quit: a new user was added
without profiles (the write acknowledged, `C2` byte 16 back to `80`, no `0x0410` needed), the chosen user and the
other users unchanged; choosing it on the panel had `standby()` write its tile (`icon_id` 84, a red S, so the letters
do run A = 66 to Z = 91), and Scan on that tile scanned. Running it again for a listed identity wrote nothing.

## Colours, and how the scanner refuses a field (2026-12-06)

A user's `color_id` colours its icon in the user list; each profile's `color_id` colours its tile (below). The listener wrote each value in turn
for one user (the user entry and its profile together) while that user was chosen:

| `color_id` | Colour on the panel |
|---|---|
| 1 | blue (ScanSnap Home's) |
| 2 | red |
| 3 | yellow-orange |
| 4 | green |
| 5 | teal |
| 6 | royal blue |
| 7 | purple |
| 8 | pink |

9 to 12 were refused: the `0x0110` reply carried status `ffffffff`, and the panel showed "An internal error is
detected..." with `#color_id(Number:1,8):9#profiles[0]` (the field, its type and allowed range, the value sent, and
where). After OK the panel went back to the last colour written. So the scanner checks the list against a schema
and names the broken rule on the panel, which is how to learn other limits. The refused write left no pairing
behind: the next registration was accepted.

**A tile can differ from its user.** Written with the user entry at 8 and its profile at 4, the scanner took the
write and the panel drew the user's icon (top left, and in the user list) pink and the tile green. The user's
`color_id` colours the user; each profile's colours its own tile. ScanSnap Home always gives its profiles the
user's colour. `SSNR.PanelProfile.colorID` sets a tile's own (nil takes the user's), and the listener rewrites the
tiles when a tile's colour on the scanner differs from it.

## Panel user and tile names

In December 2026 an iX1500 rejected a Wi-Fi panel write from an M1 Mac running macOS 27.3 with ScanSnipSwift 0.4.8.
The panel showed an internal error and identified `#name(String:1,30):…#users[4]`. The submitted user name was
31 ASCII characters and included a straight apostrophe. The report establishes an overlength user name in the
rejected payload. An independent apostrophe failure and the scanner's Unicode length rules are unverified.

`SSNR` bounds the app's `conn_user.users[].name`, profile `user_name` and `prof_name` to 29 UTF-8 bytes at a
character boundary. It removes straight and typographic apostrophes, collapses whitespace and uses `ScanSnip`
if the label is empty. Numbered suffixes and bracketed tags fit within the same limit. Comparison uses the names
that will be written, including any collision suffixes. Wi-Fi and USB share the encoder and comparison. Local
tests decode both transports' profile writes and check that reading the names back does not trigger another write.

The panel also shows the chosen tile's `prof_desc` on the Scan button ("Scan to ScanSnip").
ScanSnipSwift keeps the first 48 Swift characters of each app-supplied description, including any prefix.
The scanner's exact counting rule for Unicode remains unverified.

## Next to the iX500 and iX100: discovery and reads without registering (2026-12-06)

Checked from a Mac with ScanSnap Home quit and the panel idle, to bring the iX500 and iX100 features that need no scan
to the iX1500:

- **Discovery.** A broadcast of the `VENS` probe (flag `0x0010`) got no answer from the iX1500; the `ssNR` probe (flag
  `0x0100`) got its 144-byte reply. The first 132 bytes have the iX500's fields at the same offsets: interface version
  `0x0100` at 8, device type `0x30` at 10, the scanner's IP at 16, its Wi-Fi MAC at 28, state `00400001` at 36 (idle;
  last byte 1, as on an idle iX500), the factory name `iX1500-` and ten capitals and digits at 40, `ScanSnap iX1500`
  at 104, the holder's IP at 120 (zeros while idle). Bytes 124-131 were not zero while nobody was registered, so they
  are not a host ID here; 132-143 are not understood. `VENS.Announcement` reads it with `wiFiProtocol` `.ssnr`, and
  each discovery round sends both probes (`VENS.discoveryProbes`).
- **The scan channel answers before any registration:** INQUIRY (`FUJITSU`, `ScanSnap iX1500`, `AB00`), `C2` with
  0x30 bytes, and `D9`: 32 bytes, the page count three times then zeros, which reads as `VENS.PageCounters` (the
  iX500's `D9` too). That is the `D9` ScanSnap Home reads after adding the scanner. `IX1500Scanner.readInfo()`
  sends INQUIRY and `D9`.
- **`E6` closed the connection.** The iX500's power-off read (`E6 00 01 00 00 00 00 04`), sent unregistered, got no
  reply: the scanner closed the scan channel. It answered discovery and INQUIRY straight afterwards. Not tried
  while registered; ScanSnap Home's power-off setting for the iX1500 is not captured, so `scansnip power-off` refuses
  the iX1500.
- **Who is chosen, without registering:** `C2` (bytes 16 and 32-39) and sub `0x0100`'s `conn_user`, which needs no
  registration, give the panel's state, the chosen user's host ID and every user's name: `IX1500Scanner.readStatus()`,
  `scansnip owner`. This is the iX1500's answer to `WiFiScanner.owner()`, which registers and releases.

## App-initiated mobile scan without a profile

**Worked over Wi-Fi from a Mac, 2026-12-16, iX1500 firmware AB00.** ScanSnap Home was closed,
the panel was idle with an existing user selected, and the feeder held paper. With a fresh
mobile identity and no profiles, `scansnip ix1500 scan <address> --out scans/ --trace` fed one
sheet and returned both sides as 300 dpi colour JPEGs. Both decoded in ImageIO. No one needed
to press Scan. The client opened no notice listener and sent no JSON command (`0x41`).

1. Check `C2` on its own scan channel. Require a complete 48-byte reply, idle panel (`80`
   at byte 16) and paper (byte 3 bit 7 clear). Close the channel.
2. Start UDP heartbeats. Register with `0x11`, mode 1, a name and a zero host ID. The reply
   had status `01000000`. Read INQUIRY and page `F0` on a new channel, close it and ask
   for control status (`0x30`).
3. Open the job channel. Check `C2` for the mobile panel (`C0`) and paper. Send `D5 00 00 01 08 08`
   immediately. This run used `C2 D8 E9 D4 C2 03`, with a 32-byte window and 80-byte parameter
   block, then `E0`, the two side reads with sense and the image information read.
4. After `C2`, the next `E0` reported no paper. End with `D6`, close the channel and release with
   `0x12`. Separate status checks before and after the run found the same selected user and user list.
   After release the feeder was empty, the panel idle and discovery showed no holder.

This is a temporary reservation. Even though no tile is used, the panel changes to mobile mode
during the job. The initial idle check cannot exclude a simultaneous claim. This confirms the
iX1500 path only. The iX2500 uses a separate [HTTPS API](PROTOCOL-iX2500-WiFi.md).

## App-initiated scan without registration

**Connection closed at StartJob (2026-12-15).** With USB disconnected, an existing user selected
and the panel's Scan button disabled, discovery showed no holder. The iX1500 answered status with
the panel idle and paper loaded. On a new scan connection it answered `C2` again, then closed the
connection at `D5` with no status or sense. No `E0` or `D6` was sent. A fresh status read showed
the panel idle, the same selection and user list, and paper still loaded.

**Retry with Home’s opening reads (2026-12-15).** A temporary checker required each command to
succeed before proceeding. INQUIRY and page `F0` succeeded on the new scan connection. `E7`
answered CHECK CONDITION and REQUEST SENSE returned no usable sense data. The checker stopped
before `D5`, so this run says nothing about whether the two INQUIRY reads alone would help.
A fresh status read again showed idle, the same selection and users, and paper still loaded.

All successful Wi-Fi scans observed so far registered first. Mode 1 can temporarily take the panel
from a connected computer, so callers opt into it explicitly.

In the default `.panelUser` mode, `IX1500Scanner.scan(onPage:)` tries the existing job sequence on the same channel as a complete
idle `C2` (byte 16 equal to `80`). It sends no registration, announcement, profile request or release.
It attempts `D6` only after an acknowledged `D5`. If that reply is lost, ownership is unknown.
The idle check cannot exclude a simultaneous claim.

This result rules out the tested unregistered sequence. It does not establish which registration
or preamble is required. The next useful evidence would be a trace of a successful app-initiated
Wi-Fi scan that leaves panel ownership unchanged, starting before the first control command.

## Renaming and removing users and tiles (2026-12-06)

All four go through the same pairing write as adding a user (`0x11` flag 5, `0x0210`, `0x0100`, `0x0110`, then
`0x11` flag 0), with the whole list as read and our part changed. Checked with ScanSnap Home quit, reading the list
back after each:

- **Renaming a tile** (`IX1500Scanner.updateUser()`, `scansnip ix1500 update-user --tile-name`): our profile written
  again under the same `prof_id` with a new `prof_name` and `prof_desc`. Taken, with our user chosen.
- **Renaming a user** (`update-user --name`): our `conn_user.users` entry with a new `name`; the other users and
  `select` unchanged.
- **Removing a tile** (`update-user --no-tile`): the list written without our profiles. Our user stayed, with none.
- **Removing a user** (`IX1500Scanner.removeUser()`, `scansnip ix1500 remove-user`): the list written without our
  user entry and its profiles, once another user was chosen on the panel. The read-back no longer listed it, and the
  other users and the chosen one were unchanged. So leaving a user out of `users` deletes it, although ScanSnap Home's
  own writes, which hold only the profiles of the chosen user, never dropped the others: Home writes back every user
  it read. The library refuses to remove the chosen user, whose panel would be left waiting for a host that is gone.

`updateUser()` writes nothing when the scanner already holds the identity's name and colour and, while our user is
chosen, the same tiles (`SSNR.differs`); tiles are written only while our user is chosen, as with `standby()`.

## The ScanSnap iOS app: one Scan button, no panel user (2026-12-06)

From four captures of the ScanSnap Home app on an iPhone (iOS 27, `rvictl`): connecting, connecting again with a
computer's user chosen on the panel (ScanSnap Home running on the Mac and holding the scanner), a scan from the
panel, then the app sent to the background and quit.

- **The panel.** While the app is in front the panel shows no tiles and no user list: a phone icon, "Scan to the
  mobile device", the phone's name, one large Scan button, and an X at top left. Quitting the app put the panel
  back on the computer user chosen before. The phone never joins the panel's user list (`conn_user` was the same
  three computers before and after), and it sends no JSON call (`0x41`) at all: no `0x0100`, `0x0110`, `0x0210` or
  `0x0200`.
- **Registration is mode 1**: `0x11` with the usual 352-byte body (`01 00 1e 00`), mode `1` at 4, the phone's IP at
  12 and its notification port at 18, the local time at 68 and the time zone bias at 84 as ScanSnap Home sends
  them, **no host ID** (76-83 zero), and the phone's name as ASCII at 96 (the name the panel shows; its maximum
  length is not known). Answered `01000000`, straight away, while a computer's user was chosen and ScanSnap Home was
  connected: no pairing, no panel choice, no profile write. The same as the iX500's and iX100's mobile registration
  (reserve mode 1, zero host ID), except that no password was sent.
- **After registering** the app read, each on a new connection: INQUIRY and INQUIRY page `F0`, `0x30`, `0x40`
  (the iX100's `WiFiTool`, request `0x0A`: answered with the version text `03.03`, so control command `0x40` answers
  on the iX1500), `E7`, `0x30`, `D9`, **`E6`, answered with 44 bytes** (byte 40 `0x10`: the power-off read works
  once registered, where it closed the connection unregistered), and `C2`. Heartbeats as for a computer.
- **Scan.** Pressing Scan sent the 48-byte notice kind 1 to the registration's port, three times 0.5 s apart.
  The app then scanned on one scan connection with the iX500's Wi-Fi sequence and no `E9`: `D8`; `D4` with 128 bytes
  (32 bytes of parameters, then a front window descriptor `00 10 ...` and a back one `01 10 ...`, 48 bytes each; at
  200 dpi); `D5 00 00 01 08 08` (byte 3 set, where the iX500's is `00`: it restarts the panel's sheet count) with 8
  zero bytes; `C2`; `E0`; `28` for side 0 and side 1, each followed by REQUEST SENSE (end of
  medium); `C2`; `E0`, answered with status 2 and sense 3/80/03 (no paper: the end of the job); `C2`; `D6`. A blank
  sheet, so both sides were small JPEGs.
- **Background and quit.** Sent to the background, the app released (`0x12`) at once; brought back, it registered
  again with the same sequence; quit, it released again.

So a client can drive the iX1500 like an iX500 from a phone, with no panel user, tiles or pairing, by registering
in mode 1.

**From a Mac too** (2026-12-06): `IX1500Scanner` in `.scanButton` mode (`scansnip ix1500 listen --scan-button`)
registered in mode 1 with a new identity's name, while ScanSnap Home on the same Mac was running and its user chosen.
Accepted at once; the panel showed the one-button screen with our name. `C2` byte 16 read `c0` while we held it
(`SSNR.PanelState.scanButtonClient`; the iOS app's capture had `c0` there too), and bytes 32-39 kept the chosen user's
host ID. Scan sent kind 1 to our port, and our usual scan (`D5`, `D8`, `E9`, `D4` ... `D6`, 300 dpi) brought both sides of
a marked slip, upright, 2608 × 1416. On `0x12` the panel went back to the user chosen before (`80` idle, ScanSnap
Home's user chosen), and the user list was unchanged: nothing was written. Not checked: what ScanSnap Home makes of it
(it showed nothing), and a scan from an iPhone with our code.

## One-button mode from an iPhone with our code (2026-12-06)

The demo app (`IX1500Scanner`, `.scanButton`) on an iPhone (iOS 27):

- **Stacks.** Three sheets, then twenty, came back in the order fed, both sides, at 300 dpi; twenty sheets took about
  20 s from the press. The Mac did the same with sixteen. Quitting the app gave the panel back to the computer chosen
  before.
- **A phone client hides the scanner.** While another one-button client held the iX1500 (ScanSnap's iOS app, also
  named "iPhone" on the panel), the scanner answered ping and accepted TCP connections on 53218 and 53219, but sent
  no discovery reply to anyone: `scansnip discover` and the demo found nothing ("noAnswer"). Once that client was
  closed, discovery answered at once. An app that cannot find an iX1500 that is on the network should say another
  device may hold it. (`scansnip owner` printed nothing either while our Mac listener held it.)
- **One unanswered status read.** Once, standing by from the iPhone, a `C2` poll got no reply for 10 s and standing by
  ended before a press could scan; the next try, captured, was clean (heartbeats every 0.5 s, the notice three times,
  twenty sheets). Cause unknown. `standby()` now retries a status read once on a new connection, and timeouts name
  the command (`timedOut("reply to C2")`).
- **The panel's sheet count: `D5` byte 3** (2026-12-06). During a scan the panel shows a sheet count. With the
  iX500's StartJob (`D5 00 00 00 08 08`) it ran on from scan to scan, apparently since power-on: "29" at the first
  sheet of a twenty-sheet stack, then about 50 and 60 at the next scans, and the 70s on a later day's three scans, each
  showing "0" for a moment first. The iOS app sends `D5 00 00 01 08 08`; with that byte, after a power-cycle, two scans
  counted 1-2 and then 1-3. `IX1500Scanner` sends it (`SSNR.startJob`). The second scan starting again is the byte's
  doing; the first after power-on would have started at 1 either way.
- **A hold shows only from a tile** (2026-12-06). In `.scanButton` mode a hold sent the same notice (kind 1, three
  times) and the first `C2` after it read byte 4 `01` once and `00` another time (a 5-second hold), never `20` or
  `21`; the button did not turn yellow, and the sheet scanned as for a press. The one-button screen has no long-page
  hold. From our own tile
  (the panel-user mode, as ScanSnap Home), a hold turned the Scan button yellow, and the first `C2` after the notice
  read byte 4 `21`, then `20`: the iX500's hold values. A press read `01`, then `00`. The `20` stayed for the 7.7
  minutes to the next press, though the light went back to blue after the scan; that press read `01`. So only the
  first read after the notice counts (`VENS.scanButton`). The tile reply (`0x0200`) was identical for both, and Home's
  helper has `long_page_select`, `long_page_enable` and `getLongScanHardWareType` (not seen on the wire).
  ScanSnap's FAQ gives the hold for the iX1500 too. `IX1500Scanner` reports it (`scanStarted(_, longPage:)`) and
  scans a long page: checked from our tile, a hold then a press, the first reported and the second not, both sheets
  at their own length. A status read while the scanner slept showed byte 4 `80`, neither press nor hold.
- **Long pages: ask for 863 mm** (2026-12-06, 300 dpi, a 752 mm receipt). With the automatic size (`D4` height
  `0x44DC`, 373 mm) the scanner read about the first 37 cm of the front, the back's read came back empty, and the
  sense was 3/80/01 (jam), twice: it does not cut a long sheet as the iX500 does. With `PageSize.longPage` (863 mm)
  the receipt came whole, both sides, but as JPEGs of the whole window (10192 lines), grey below the receipt. The image
  information after the sheet (`28 00 80 ...`, 0x20 bytes) is the iX500's USB page size: window width and lines,
  then the sheet's width and lines (`0a30 27d0 0a30 22b0`: 2608 × 10192, then 2608 × 8880). Setting the JPEG's
  height to 8880 gave the receipt alone. A 163 mm sheet in the same window came as a 1928-line JPEG (the information
  said 1928 too), so short sheets are not padded. `IX1500Scanner` asks for a long page by default and cuts each side
  to the information's lines (`IX1500Scanner.cutting`); live, the same receipt came as two 2608 × 8896 JPEGs with no
  grey. The whole 32-byte reply that time: u32s `0a30 27d0 0a30 22c0` (bytes 0-15, 2608 × 8896 for the sheet), then
  u16s `012c` at 18 and 20 (300 × 300 dpi), `0a34` at 24 and `22c2` at 28 (2612 and 8898: a few pixels over the
  sheet's size, not explained), zeros elsewhere. Not yet tried:
  a sheet over 863 mm, other resolutions.
- **Notice 16 before going quiet** (2026-12-06): a Mac standing by in `.scanButton` mode for 3.7 hours with no scan
  got a notice it does not name (`0x10`), and then the scanner stopped answering (no ping) until turned on again. It
  looks like the scanner's automatic power-off; not checked.
- **In the background** (the demo app, iOS 27): with 29 s of background time the scan went on at about 2 s a sheet
  (1 s in front); `stopAfterCurrentSheet()` with 15 s left finished the sheet in hand, both sides whole, fed no more,
  ended the job (`D6`) 2 s later, and the app released the scanner; the panel went back to the chosen computer.

## Over USB: ScanSnap Home for Windows (2026-12-07)

USBPcap captures of ScanSnap Home 4.2 for Windows with the iX1500 (firmware `AB00`) plugged straight into the PC,
following `docs/CAPTURING-iX1500-USB.md`: Home connecting, a tile scan, a hold, quitting, a user switch, a profile
added and deleted, scans from Home's window at 600 dpi and in grey, and its Wi-Fi tool opened and cancelled. Not yet
done with our own code: everything below is what Home sent. The captures stay private.

### The JSON calls, through `SETUP PROF INFO`

Home talks to the panel over USB with the Wi-Fi JSON calls (`0x41` subs), each carried in five SEND DIAGNOSTIC /
RECEIVE DIAGNOSTIC pairs. The SEND data is `"SETUP PROF INFO "` (16 characters), a 16-byte header, and in step 1 the
body:

| Step | Header byte 0 | Header bytes 10-11 (BE) | Body | RECEIVE DIAGNOSTIC |
|---|---|---|---|---|
| begin | `00` | length of step 1's body | none | 8 bytes of zeros |
| request | `01` | the same | sub code (u16 BE) at 0, zeros, JSON length (u32 LE) at 12, then the JSON; 16 bytes when there is none | 8 bytes of zeros |
| reply length | `02` | 0 | none | 8 bytes, the reply's length L in bytes 6-7 (BE) |
| reply | `03` | L + 8 | none | L + 16 bytes: 8 zeros, the reply (sub code at 0, status u32 at 4, JSON length u32 LE at 12, then the JSON), then 8 bytes that repeat the start of the request's JSON (left in the scanner's buffer, apparently) |
| end | `04` | 0 | none | 8 bytes of zeros |

The other header bytes were zero. A refused call answers status `ff ff ff ff`, as over Wi-Fi. Each step took a few
to a hundred milliseconds, except a profile write (step 1 of `0x0110`), which took 1.7 to 1.9 s.

| Sub | When Home sent it | Body and reply |
|---|---|---|
| `0x0700` | first, on connecting | no JSON; the reply carries 4 bytes, `01 00 00 00` each time seen |
| `0x0a00` | on connecting after the panel switched to its user | no JSON; the reply carries `00 00 00 00` |
| `0x0210` | taking the panel | the Wi-Fi JSON: `version` 1, `function_level` 2, `current_user_id`, `host_address` (empty over USB), `host_port` |
| `0x0100` | after `0x0210`, and around every write | reply `conn_user` (`select` and `users`), `profiles`, `version` 3, as over Wi-Fi; no `profiles` entries while the scanner holds none for the chosen user |
| `0x0110` | writing the profile list: after adding or deleting a profile, and whenever its user came back with no tiles | `conn_user` and every profile, as over Wi-Fi. **Over USB it needed nothing before it**, where Wi-Fi needs the pairing registration |
| `0x0200` | after a tap or hold on a tile | no JSON; reply `{"profiles": [<the tile's profile>]}`, as over Wi-Fi |
| `0x0610` | a scan from Home's own window | `{"version": 1, "prof_id": <id>}` (over Wi-Fi Home sent `0x0810` first; here it did not) |
| `0x0810` | after adding a profile | `version` 1, `req_mode` 2, `prof_id`, `feed`, `feed_select`, one `scan_info`: accepted. Once with `req_mode` 1, five `scan_info` and a `prof_id` the scanner does not hold (an unrelated Cloud setting clicked in Home): refused |
| `0x0410` | quitting, and before Home's setup reads | the same JSON as its `0x0210`. The panel stayed on Home's user with Scan greyed and a yellow (!): the user and profiles stay |

### MODE SELECT page `2C`

Home brackets each step with MODE SELECT page `2C` (6 bytes; the first is the value). On the iX100 the same page
ends and restarts the ScanSnap Cloud wait.

| Value | When |
|---|---|
| `06` | after connecting and after each write: ready. Answered CHECK CONDITION, sense 3/80/31, once: sent just after the panel switched to Home's user, before Home had taken it |
| `04` | before a scan, after `0x0200` or `0x0610` |
| `05` | when the job is over: after the feeder reads empty, or, after a hold, once the user chose Finish in Home's "another page?" question (4 s later) |
| `07` | before a profile write, on quitting, and before Home's setup reads (then page `3A` `c0 11` too) |
| `16`, `17` | just before and just after the profile write; while `16` is set, `C2` byte 16 reads `81` |

### Hardware status (`C2`)

- **Byte 4: the tile's Scan.** `01` for a tap, `21` then `20` for a hold (the button turns yellow), as over Wi-Fi.
  There is no notice over USB: Home polls `C2` about every 200 ms and sends `0x0200` within milliseconds of the
  `01`. So over USB, as over Wi-Fi, a host learns of a tap only while it holds the panel.
- **Bytes 32-39: the chosen user's host ID**, the 8 bytes `GET HOSTID DATA ` returns at its offset 8. They change
  the moment another user is chosen on the panel.
- **Byte 16:** `80` with Home holding the panel; `d0` (with byte 20 `80`) while a user just chosen on the panel waits
  for its host, and while the panel's settings were open; `81` during Home's profile write; `e1` then `e0` while a
  Mac's ScanSnap Home took the panel over Wi-Fi (the values seen over Wi-Fi for pairing and connected).

### The panel's users over USB

- **Connecting** (0.4 s in all): TEST UNIT READY, INQUIRY, `FIRST READ DATE ` with the PC's clock (the iX500's), the
  INQUIRY page `F0` again, `DEBUG,E2T,RED  W` and its 511-byte reply, REQUEST SENSE, `0x0700`, page `2C` `06`,
  `0x0210`, `0x0100`. When the scanner held no profiles for Home's user: page `2C` `07`, `16`, `0x0110`, `17`, `06`.
- **The panel switched to Home's user by itself** when Home connected. Choosing another user and then Home's again
  on the panel sent nothing over USB while Home was not running, and the tiles were gone; with Home running, Home
  noticed the switch back within 2 s (`C2`) and wrote its profiles again (`0x0a00`, `0x0210`, `0x0100`, then the
  write). A Mac's ScanSnap Home over Wi-Fi took the panel in between, and the two handed it back and forth without
  trouble.
- **Adding or deleting a profile** in Home: page `2C` `07` and `16` as its editor opened, then on saving `0x0100`,
  `0x0110` with the whole list, `0x0100` again, `2C` `17` and `06`. The delete left exactly the profiles of before.

### Scanning

Home's scan is the iX500's USB sequence (`FujitsuUSBiX500`) with five extra MODE SELECT pages first: page `2C`
`04`, page `3A` `80 11`, page `2F` `01`, then page `2B` (16 bytes `10 80 80 90`, or `10 80 80 80` at 600 dpi). The
rest matched `USBScanner`'s bytes: `SET PRE READMODE`, TEST UNIT READY, pages `3C 3A 38 39 34 35`, SET WINDOW (both
sides, colour, JPEG), the two SENDs, OBJECT POSITION, SCAN, reads by side. Page `2C` `05` follows the job.

- **Grey and one side are made on the PC:** a scan set to grey, front only, sent the colour, both-sides bytes and
  read both sides, as Home does with the iX500. Home for Windows offers no black and white for the iX1500.
- **600 dpi** changed only the resolution, page `2B`, the window's length field (`45 a2` instead of `45 a4`) and
  window byte 41 (`0a` instead of `0d`).
- **A long page (a hold) differs from `USBScanner`'s:** `SET PRE READMODE` length `0xA577` (42359/1200 in, 897 mm)
  instead of `0x4332`, page `3A` `c0 00 00 00 00 00` (the `80` at byte 4 cleared), and the window's length
  `0x23740` (145216/1200 in, about 3 m) instead of `0x45A4`. A 60-70 cm receipt came whole. `USBScanner` uses the
  Wi-Fi long-page length (`0x9F44`, 863 mm) and keeps page `3A`'s `80`; not yet tried with Home's values. It took a
  752 mm receipt whole from a hold on our tile (2026-12-08); outside a hold, `USBScanner.scan` cut the same receipt at
  376 mm (the image information said 2224 lines at 150 dpi) with no jam, where Wi-Fi at the automatic size jammed.
- **Without Home's extra pages** (`3A 2F 2B`), `USBScanner` scanned at 600 dpi and in grey and black and white (made
  on the device), three sheets each in order (2026-12-08), so they are not needed for these.
- **While no data is ready** Home sends vendor CDB `f1 10 <side> 00 00 00 <u24 length>` (front `00`, back `80`),
  answered 3/80/13, and once at the end `f1 09`. Not yet looked at closely.

### Setup reads

Home's Wi-Fi tool, and Home's own settings screens, let go of the panel (`0x0410`, page `2C` `07`, page `3A`
`c0 11`), then read: `READ COUNT      ` (16 bytes, the counters), `GET FIRMVERSION ` (80 bytes: `AB00`, then the
versions of its parts), `SETUP NET START `, `SETUP NET CMD` reads (the iX500's framing: big-endian length at 0,
little-endian opcode at 4) for `0x0a` (version `03.03`), **`0x05` with a 32-byte payload naming a file,
`/tmp/scanner/app/eeprom_info`** (the reply is that file, an INI `[EEPROM]` section), `0x0104`, `0x01`, `0x02` (the
settings file), `0x07` (network state), `0x0d` (1320 bytes), `0x010f` (an address as text), `0x09` with a 16-byte
payload (3476 bytes; the iX500's network list is `0x06`), then `GET HOSTID LEN  ` and `GET HOSTID DATA ` (one host).
Each read answered "busy" (`01` at byte 0) first and the data about 0.5 s later. Cancel sent `SETUP NET END   ` and
nothing was written; Home then took the panel back.

After a long-page job Home also sent **`SETUP NET CMD2  `** (the same header) for opcode `0x0c` (672 bytes, starting
with the factory name `iX1500-<serial>`) and `0x010c` (38 bytes, the Wi-Fi MAC as text), each answered "busy" first
and the data about 1 s later. Home for Windows has no automatic power-off setting for the iX1500; the panel has its
own (4 hours).

### What the panel shows, read over USB (2026-12-07)

Read from Windows through its `usbscan` driver, with ScanSnap Home quit, sending only reads Home sends. To map them,
one setting at a time was changed on the panel and everything read again:

- **`READ COUNT      `** (RECEIVE DIAGNOSTIC of 16): only the first 10 bytes are the reply. Little-endian u32 at 0 is
  the panel's **Total Sheet Count**. Bytes 4-6 and 7-9 (two 24-bit counts, read little-endian) are the **roller set**:
  resetting the roller set on the panel (Check consumable status, "Current Count / Replacement Cycle", out of 200000)
  zeroed both, and the total stayed. Bytes 10-15 hold whatever the scanner sent before ("JITSU " after INQUIRY; the
  end of a `C2` reply in Home's capture), not counters. The panel has no cleaning counter: its one reset button is
  the roller set's. The roller counts are read here but never written.
- **`DEBUG,E2T,RED  W`** (RECEIVE DIAGNOSTIC of 512; Home sends it on connecting and in its settings screens): a table
  of settings and counters. Big-endian u32 at `0x190` and `0x194` are the roller set (zeroed by the panel's reset);
  `0x19C` and `0x1A0` count every sheet like the total and were not reset (which is which is not known); `0x198` stays
  0. All four went up by one per sheet across the captures. `0x54` and `0x60` hold dates as year − 2000, month, day:
  `0x60` matches `USE_START_DATE` in `eeprom_info.ini`; `0x54` is earlier, likely the manufacture date. **`0x0E6` is
  the panel's power-off time** in the iX500's 15-minute steps (4 h `10`, 1 h `04`; `PowerOff`'s encoding). The other
  nonzero bytes (`C06` at `0x5C`, and bytes near `0x12A`, `0x168`) are not understood; they did not change.
- **`GET FIRMVERSION `**: `AB00`, then the version of each part, matching the `*_BOOT`/`*_MAIN`/`ACF_*` entries of
  `eeprom_info.ini`.
- **"Save to a cloud service"** on the panel is not in the table but in the settings file (`SETUP NET CMD` `0x02`):
  `[system] GuiInformation` is JSON, `{"cldSvChk":false,"firm":{"alarm":0,"dev":{...},"notify":1,"ver":"AB00"}}`,
  and the setting flips `cldSvChk`. `[server] SCAMode` and every `CloudAccessMode` stayed `0`. The `firm` fields
  look like the firmware-update notice (not checked).
- **"Notify when glass is dirty"** (the panel's dust detection screen) is in none of these reads: turning it off and
  on again changed nothing in `READ COUNT`, the table, `C2`, the settings file (so it is not `notify`), or `SETUP NET
  CMD` `0x0104`, `0x0d` and `0x010f`. In `0x07` (network state) only the Wi-Fi link rate changed, as text at `0x17C`
  (`58.5 MBit/s`, then `65.0`), which moves by itself.
- **While a settings screen is open on the panel** (`C2` byte 16 `d0`, byte 20 `80`), `SETUP NET START` answered `80`
  instead of `00`. `SETUP NET END` straight afterwards answered `00`. With the panel back on its home screen (`80`,
  `00`), START answered `00` and the reads worked.

### Our own code over USB (2026-12-08)

`USBScanner` from a Mac (macOS 27.2) with the iX1500 (firmware `AB00`) plugged straight in, ScanSnap Home quit, as the
panel user `IX1500Scanner` had added over Wi-Fi (`scansnip usb panel`, then `usb listen --identity <file> --scan
--trace`):

- **`0x0100` alone answers**: the users, the chosen one and its tiles, with no `0x0700`, page `2C` or announce first.
- **The announce does not choose the user.** `0x0700` (reply `01 00 00 00`), `2C` `06` and `0x0210` were answered
  while Home's PC user was chosen, and the panel stayed on it. Choosing our user on the panel showed in `C2` bytes
  32-39 within a poll; then `0x0a00`, `0x0210`, `0x0100`, `2C` `07` `16`, the `0x0110` write (1.6 s), `17`, `06`:
  all answered, and the tile showed with Scan active.
- **A tap is byte 4 going to `01`, a hold to `21`**, as from Home; `0x0200` named our tile within 0.15 s. Byte 4
  read `00` again after each scan, so a second tap showed; before the run it read `20`, left from a hold earlier,
  so a client must take only a change to `01` or `21`. Two taps and a hold each scanned a marked slip at 150 dpi,
  both sides, upright, with `2C` `04` before and `05` after; the hold's long window came back cut to the slip.
- **Leaving**: `0x0410` and `2C` `07` answered on Ctrl-C. Our user then showed greyed with "The device is not
  responding", as Home's does after it quits (2026-12-08).
- **Another user chosen and back during a standby** (2026-12-08): the status reads saw the switch away and back; 3 s
  after our user was chosen again its tiles were written (`0x0100`, `2C` `07` `16`, `0x0110` in 1.5 s, `17`, `06`),
  and a tap on its tile then scanned a marked slip, both sides.
- **From an iPad through the driver** (2026-12-08): the same calls and timings (adding 2.4 s, the tile 3 s after the
  user was chosen, removing 2.1 s), and taps scanned. Seen there: with another user chosen (ours from the Mac), Scan
  was active on the panel as soon as the iPad stood by, so the panel may offer Scan to whatever host holds it over
  USB; a tap on that user's tile was not tried. The app letting go on going to the background greyed Scan at once.
- **A host cannot choose the panel's user by writing `select`** (2026-12-08, an experiment): our own unchosen user
  took the panel and wrote the list read back with only `conn_user.select` changed to its host ID (`kind` 1 kept).
  The scanner refused the `0x0110` in 0.2 s (an accepted write takes 1.5 s) and the chosen user stayed. With the
  announce (`0x0210`) not choosing either, no way is known for a host to choose a user: the panel does it. The
  experimental code was not kept.
- **Adding a user over USB** (`scansnip usb panel --add-user`): `0x0700`, `2C` `06`, the announce with the new user's
  ID, `0x0100`, `2C` `07` `16`, `0x0110` with the list read plus the new user (1.5 s), `17`, `06`, `0x0100`, `0x0410`,
  `07`: all answered, no pairing step, and the read after the write listed the new user. The chosen user and its tile
  stayed as they were.
- **Updating a user over USB** (`scansnip usb panel --update-user`, another user chosen): the same calls as adding,
  `0x0110` with the user's entry given the new name and colour; all answered, and the next read showed both.
- **Removing a user over USB** (`scansnip usb panel --remove-user`, another user chosen): the same calls, `0x0110`
  with the list read minus the user's entry and its tiles; all answered, and the read after it no longer listed the
  user. The chosen user and its tile stayed. The announce and `0x0410` named the user being removed, and both were
  answered.

## Cropping to the paper on the scanner (2026-12-09)

ScanSnap Home's iX1500 blocks bring the whole window's width over Wi-Fi and USB (2608 pixels at 300 dpi, grey backing
beside the paper); Home crops on the computer. The scanner can crop itself:

- **Over Wi-Fi**, the ScanSnap iOS app's `D4` block (from the app capture above, 200 dpi, automatic size and colour) is
  the iX100's layout with byte 1 = 3: byte 5 = 1, `C8` at 9, `80` at 10, and each window `.. 05 82 0B 00 ..` with
  `01 01 01` at 22. Its JPEGs came back 1166 × 806 and 1174 × 803 with a full-width window. Which byte does it is not
  known; `SSNR.croppingParameterBlock` sends them together with one colour window. Checked from a Mac (one-button
  mode, 300 dpi, long page, 2026-12-09): a slip came back 1720 × 1215 and 1722 × 1213 from an 863 mm window 2608
  pixels wide, and the job ended cleanly. The image information then had more than the iX500's layout: `0A30 27D0`
  (window), `06C0 04C0` (the sheet, 1728 × 1216), then `01 00`, the resolution twice (`012C`), and `06BA 04BD`, the
  back's JPEG size (1722 × 1213). The front came back rotated 180° from the same sheet's USB scan; whether the block
  turns on automatic rotation or the sheet was loaded the other way round is not known.
- **Over USB**, MODE SELECT page `3C` (offsets from the page code, as SANE's `fujitsu-scsi.h` names them; facts only):
  2 bit 7 automatic width, 3 bit 7 automatic length (Home sets this one), 4 bit 7 deskew, 5 bits 7-6 overscan (`11`
  on, `10` off). Home sends `00 80 00 C0` (overscan on). With `80 80 80 80` the page-size read gave the sheet's width
  (`06 C8`, `06 A0`, `06 C0` of `0A 30` at 300 dpi) and each JPEG came back that wide, within a few pixels, front and
  back, three sheets (firmware AB00). The limits page's hybrid crop and deskew bit (`F0` byte `0x59` bit 3) is clear
  on this scanner, so it says nothing either way.
- **Never automatic width with overscan on** (`80 80 00 C0`): the first READ waited 33.6 s and failed
  (`0xE00002D6`), and so did every command after it, a new IOUSBHost session included, until the scanner was turned
  off and on.

## Stopping early over USB: each sheet ejected drags in the next (2026-12-09)

`USBScanner` with `maximumSheets` 1 (`scansnip usb scan --sheets 1`) and five marked sheets in the feeder, from a Mac,
firmware `AB00`. After the first sheet the hardware status read `00 00 80 00`: the second sheet already picked
(byte 2 bit 7), more paper behind it. The early end used to send OBJECT POSITION halt (`31 04`, answered at once)
and `F1 04` cancel (0.75 s), as for the iX500. That ejected the second sheet cleanly, as on the iX500, but dragged
the third part-way in: the panel showed a jam and the status stayed `00 00 80 00`.

- OBJECT POSITION discharge (`31 00`, action 0, named so in SANE's `fujitsu-scsi.h`) sent before the halt answered
  at once and moved nothing: no sheet had been loaded.
- Load (`31 01`, answered in 0.02 s, nothing seen to move) then discharge (0.98 s) ejected the dragged third sheet
  and dragged the fourth in, the status again `00 00 80 00`. Load then discharge again ejected the fourth (0.9 s);
  the fifth had been taken out by hand, and the status read `00 00 00 80`, nothing in the path and the feeder empty.
- So byte 2 bit 7 tracks a sheet in the paper path, and a dragged sheet still covers the feeder sensor (byte 3 bit
  7 clear with only that sheet left).

`USBScanner` now follows halt and cancel with load then discharge while byte 2 bit 7 is set (at most 60 times): every
sheet left in the feeder comes out unscanned, about a second each, and none is left half fed. Checked with four
labelled sheets and `--sheets 1` (2026-12-10): sheet 1 scanned, then halt, cancel and two rounds of load and discharge
(0.97 s and 0.90 s), sheets 2 to 4 out cleanly with no jam, and the status read `00 00 00 80`. No way is known to keep the rest in the feeder, as the
iX500 does. What ScanSnap Home sends to stop partway is not known.

After that end the panel stayed on its scanning screen (a spinner and the sheet count), as it had after the iPad's
lost-sheet scan (2026-12-06) until a later scan ended cleanly. MODE SELECT page `2C` `05`, which Home sends once a job
is over, cleared it at once (2026-12-10; `C2` byte 16 read `80` before and after). `USBScanner` now sends it at the end
of a job that ended with halt and cancel on a scanner with a touch panel (checked 2026-12-10, three labelled sheets and
`--sheets 1`: sheets 2 and 3 out cleanly, the `05` answered in 0.36 s and the panel left its scanning screen). A clean
end (the last feed answered 3/80/03) needs none.

While another client held the scanner over Wi-Fi, `C2` byte 16 read `e0` and every paper command over USB answered
3/80/33 (the iX100's "waiting for ScanSnap Cloud" sense); once it let go, byte 16 read `80` and the scan worked.

## A USB cable keeps the one-button screen away (2026-12-09)

With the iX1500's USB cable plugged into a Mac (no program holding it), a Wi-Fi mode-1 registration was accepted
(`01000000`) but the panel stayed on the chosen user's "The device is not responding", `C2` byte 16 `80` instead of
`c0`, and Scan never reached the registered host (twice). With the cable unplugged the same registration brought the
one-button screen (`c0`) and the press arrived at once. Repeated `0x12` notices (kind 18) came while the cable was in;
what they mean is not known.

## Existing computer tile over USB (2026-12-21)

iX1500 AB00, M1 iPad Pro, iPadOS 27.3. The app used only the chosen DriverKit attachment.
Simple polling had missed the tap. The following sequence enabled the normal computer tile
without announcing the iPad or writing a user, profile or selection.

1. Read 48 bytes of `C2`. Check for idle (`80` at 16) and retain the chosen host at 32–39.
   Read the selected user's tiles with `0x0100`.
2. Send `SETUP PROF INFO` `0x0700` without JSON (status zero, four payload bytes), then
   MODE SELECT page `2C` value `06`. Re-read `0x0100`. The list matched. No `0x0210` or `0x0110`.
3. Poll `C2` every 40 ms. The normal computer tile became connected. An empty-feeder tap
   produced no event in the trial. Loading paper cleared byte 3 bit 7. A short tap then
   changed byte 4 from `00` to `01`. Byte 16 stayed `80`. The Wi-Fi mobile screen reads `C0`.
4. Read `0x0200`. The returned tile and user IDs matched an entry from the original list.
   A diagnostic that stopped here sent `2C 07` and the tile immediately showed the computer
   as unavailable. For the scan, recheck host, idle and paper, send `2C 04`, then scan with
   the iPad settings (300 dpi colour duplex, zero next-sheet wait). Send `2C 05` and `2C 07`.
   No `0x0410` was needed. Reopening the same attachment confirmed idle and unchanged panel data.

The prototype accepted a known tile from the initial list. The package further restricts
this to the specific tile requested by the app. There is no evidence yet for a panel
without an existing user and tile, or for entering the mobile screen over USB.

### Which USB reservation activates the mobile screen?

Two more trials on the same iPad sampled `C2` byte 16 immediately after `0x0700` and again
after ready (`2C 06`). Both reads gave `80` in both trials. The selected host stayed unchanged.
The control case above with a Mac and a Wi-Fi registration also stayed at `80` with USB connected.

In ScanSnap Home 4.2.0 for Mac, the USB branch of
`SSScanController.DoReserveOrReleaseForIX1500:lockDevice:` calls the controller's batch
method. The iX1500 dispatches to `SSDevCtlS2500::DoBatch(bool)`. For product `159F` the
observed branches select these pairs of MODE SELECT page `2C` values:

| Use in Home | Start / end |
|---|---|
| USB computer ready / leave | `06` / `07` |
| Scan | `04` / `05` |
| Profile editing | `16` / `17` |
| Wi-Fi setup tool or cloud setup | `0E` / `0F` |

These mappings come from static inspection. We left the editing and setup modes alone.
The explicit reservation mode is on the Wi-Fi path. [Ricoh's mobile instructions](https://scansnap-faq.pfu.ricoh.com/hc/en-us/articles/45728631501849-How-can-I-connect-iX1600-iX1500-to-my-computer-or-mobile-device-by-direct-connection)
also use Wi-Fi. Neither establishes a firmware prohibition on USB. A positive USB result
would need the actual temporary screen and a press delivered over the same attachment
without any saved user, tile or selection changes. No such request is known.

### Restarting the USB sheet display (2026-12-21)

On iX1500 AB00, send MODE SELECT `15 10 00 00 0C 00` with data
`00 00 00 00 2F 06 01 00 00 00 00 00` once before the first sheet's pre-read setup.
Home for Windows sends this page at scan start. The Mac helper's
`SSDevCtliX1500::ClearCounter(true)` constructs the same page. Maintenance commands
such as `DoClearCount` are separate and were never sent. The Wi-Fi job uses `D5` byte 3.

The first three-sheet prototype appeared to end at nine. The following trials used the
same iX1500 and selected M1 iPad Pro attachment, iPadOS 27.3, 300 dpi colour duplex.
The operator read the display. The iPad logged JPEGs and compared read-only `READ COUNT`
values before and after each job.

| Job | Page 2F | Display | JPEGs | Total / each roller increase |
|---|---|---|---|---|
| Existing tile, one sheet, control | omitted | 0 → 10 | 2 | 1 / 1 |
| Existing tile, one sheet, same sequence | `01` | 0 → 1 | 2 | 1 / 1 |
| Package `standbyOnExistingTile(_:)`, three sheets | `01` | 1, 2, 3 | 6 | 3 / 3 |
| Package `scan()`, one sheet | `01` | 0 → 1 | 2 | 1 / 1 |

The display briefly showing zero does not guarantee a restart. The first fed sheet
distinguishes a reset from carry-over. Page `2F` worked without Home's extra `3A` and `2B`
pages. All jobs released with the selection, users and tiles unchanged. The package sends
the command only on iX1500 USB, once paper is detected. Saved-user standby shares the same
batch code and has test-double coverage for this change.

## 600 dpi over Wi-Fi: no long page, no cropping (2026-12-11)

From a Mac in one-button mode (firmware AB00), one marked sheet each time, `D5`, `D8`, `E9`, `D4` as above:

| Page size | `D4` block | Result |
|---|---|---|
| Long page (863 mm) | cropping | `E9` taken, `D4` refused, sense 05/26/00 (invalid field in the parameter list) |
| Long page | Home's | the same refusal, twice, before any feed; the scanner stood by again |
| Automatic (373 mm) | cropping | `D4` taken and the sheet fed, but the first `28` read got no answer in 60 s; `D6` and `C2` went unanswered after it, until the scanner was turned off and on |
| Automatic | Home's | both sides, 5224 pixels wide (the whole window) and cut to the sheet, in 7.5 s; the job ended cleanly |

`E9` takes the long window at 600 dpi; only `D4` refuses it, so the limit is the scanner's and not the window field's
size. PFU's ScanSnap Home help also caps long pages at Excellent quality (600 dpi) at about 360 mm. The cropping
block's 600 dpi bytes (13 = `80`, as Home's; `82 0B` in the descriptor where Home's 600 dpi block has `81 0A`) were never
captured: which of them hangs the scanner is not known. `SSNR.wiFiParameters` therefore sends 600 dpi at the automatic
size with Home's block, and `IX1500Scanner` holds a long page at 300 dpi. Byte 13 and `E9` were then ruled out (next
sections): the scanner does not crop colour at 600 dpi.

## 1200 dpi: made by ScanSnap's software, not the scanner (2026-12-12)

PFU's manual for the touch panel ([Displayed Screens on the Touch
Panel](https://www.pfu.ricoh.com/imaging/downloads/manual/scansnap_help/en/pc/topic/ope_lcd_window.html), the iX1500,
iX1600 and iX2500 help) lists four fixed image-quality levels: Normal 150 dpi (300 in black and white), Better 200 (400),
Best 300 (600) and Excellent 600 (1200). 1200 dpi is only Excellent's black-and-white value; the page has no footnote on
how it is made. The ScanSnap iOS app does not offer it. The scanner does not take it as a resolution (firmware AB00):

- **Limits page** (INQUIRY page `F0`): identical over Wi-Fi and USB. Basic and maximum resolution 600 dpi (`02 58` at 5
  and `0A`), minimum 50 (`00 32` at `0E`), standard resolutions `FF FC` at `12` (60 to 600 dpi; the 800 and 1200 dpi bits
  clear), colour, grey and line art, feeder and duplex, 8.71 × 118.63 in at most.
- **Over Wi-Fi, colour** (one-button mode, Home's blocks at the automatic size): `E9` at 1200 dpi was refused with sense
  05/26/00 before anything was fed. At 600 dpi the same `E9` is taken, so the scanner checks the resolution there.
- **Over Wi-Fi, black and white** (the same, with the iX100 app's black-and-white window: composition 0 in `E9` and the
  `D4` window, which also has `40` at 1, `03` at 7, 1 at 25 and 6 at 28): the same refusal at `E9`.

ScanSnap Home asks for colour over Wi-Fi and USB and makes grey and black and white on the computer, so its 1200 dpi
black and white is a 600 dpi scan enlarged there. An app can do the same; the library's resolutions stay 150 to 600.
A 1200 dpi window over USB was not sent: the limits page rules it out. A black-and-white window at 600 dpi does bring a
TIFF labelled 1200 dpi, but a broken one (next section).

## Black and white over Wi-Fi: the scanner doubles the window's resolution (2026-12-12)

The ScanSnap iOS app's black and white at Best ("B&W: 600dpi" in its settings) was captured from an iPhone (one marked
sheet, about A6 sideways). The app sent `D8`, `D4`, `D5`, `C2`, `E0`, one `28` (front only) and `D6`, no `E9`. Its `D4`:

- Block: `00 01 01 01 D0 01 C1 80 80 C8 80 80 80 00 ...` with `30` at 31: the cropping block (`SSNR.croppingParameterBlock`)
  but byte 1 = 1 (one side, as the iX100's; ours is 3) and **byte 13 `00`**.
- Window: `00 40 01 2C 01 2C 00 03 00 00`, the automatic size (`28D0 45A4`), `04`, `01 01 01 01` at 22, `06` at 28: the
  iX100 app's black-and-white window, at **300 dpi**.

The scanner sent a CCITT G4 TIFF marked **600 dpi**, 3440 × 2412 pixels (5.73 × 4.02 in): twice the window's resolution,
cropped to the sheet on the scanner, and clean. So in black and white the iX1500 scans at twice the window's resolution,
which is how the app's Best reaches 600 dpi.

The same window at **600 dpi** from a Mac (no `E9`, as the app) was taken, and both sides came back as TIFFs marked
**1200 dpi**, 10448 × 5524 and 5528 pixels (8.71 × 4.6 in: the whole width, not cropped; cut to the sheet's length).
The image information after the sheet said the same (`04B0` twice). Both G4 streams are broken: libtiff found bad code
words from line 432 of the front and line length mismatches from line 2342 of the back, and the pen mark did not show.
The scanner went on answering. Not usable: the library does not offer it.

## Colour at 600 dpi does not crop on the scanner (2026-12-12)

After the black-and-white capture, the cropping block at 600 dpi (automatic size, one-button mode, one marked sheet
each) was tried with the app's **byte 13 `00`**, first with `E9` and then without it, as the app sends it. Both times
`D4` was taken and the sheet fed, then the first `28` got no answer in 60 s and the scanner answered nothing until it
was turned off and on, as with byte 13 `80` (2026-12-11). Of the block's 600 dpi guesses only `82 0B` (Home: `81 0A`) is
untried; with Home's `81` the block is Home's own, which does not crop. The iOS app offers colour up to 300 dpi (Best),
so no capture can show a colour block that crops at 600. At 600 dpi colour pages come back with the whole width
(`SSNR.wiFiParameters`); an app crops them.

## Black and white from our own block (2026-12-12)

`IX1500Scanner` with `colorMode` `.blackAndWhite` (`SSNR.blackAndWhiteParameterBlock`), from a Mac in one-button mode
(firmware AB00, USB cable unplugged), one marked sheet of about 5.8 × 4.1 in each time. The block is the app's with
byte 1 = 3 (both sides) and our height (`44DC` at the automatic size, `9F44` for a long page); no `E9`. Every run sent
`D5`, `C2`, `D8`, `D4`, `C2`, `03`, `E0`, `28` front (index 0), `28` back (index 1), the image information, `E0` (3/80/03)
and `D6`, and each side came back in one read:

| Pages asked | Window | Size | Front, back (pixels) | Image information |
|---|---|---|---|---|
| 600 dpi | 300 dpi | automatic | 3472 × 2460, both | not kept |
| 600 dpi | 300 dpi | long page | 3488 × 2490, both | window `0A30` × `27D1` (2608 × 10193), sheet `0DA0` × `09BA`, `0258` at 18 and 20 |
| 400 dpi | 200 dpi | long page | 2320 × 1660, both | window `06C8` × `1A8B` (1736 × 6795), sheet `0910` × `067C`, `0190` |
| 300 dpi | 150 dpi | long page | 1744 × 1224, both | window `0518` × `13E8` (1304 × 5096), sheet `06D0` × `04C8`, `012C` |

Every side was a CCITT G4 TIFF marked with twice the window's resolution, cropped to the sheet on the scanner, and
libtiff decoded each one without an error; the pen marks were sharp, and the blank backs held only a thin line at the
bottom edge. So both sides work in black and white (byte 1 = 3), the window doubles at every resolution, and a long
page's TIFF already has the sheet's length: the image information gives the window in window pixels and the sheet in
page pixels, with the page resolution at 18 and 20. About 3.5 s from Scan to both pages each time.

## Over USB at 600 dpi: the length is cut, not the width (2026-12-12)

`USBScanner` from a Mac (firmware AB00), one marked sheet of about 5.8 × 4.1 in, the iX500's sequence with page `3C`
`80 80 80 80` (`croppingModePages`), colour JPEG both sides, grey made from it on the Mac. The page size read after the
sheet (16 bytes: window width and lines, then the sheet's):

| Resolution | Page size read | Each side |
|---|---|---|
| 600 dpi | `1468 22D0 1468 0B10` | 5224 × 2832 pixels: the window's whole width, the sheet's length |
| 600 dpi, again | `1468 22D0 1468 0B08` | 5224 × 2824 |
| 300 dpi | `0A30 1168 06C8 04E0` | 1736 × 1248: cropped to the sheet |

The same pages were sent each time. At 300 dpi the scanner crops width and length, as on 2026-12-09; at 600 dpi it
gives the sheet's length and the whole width, so grey backing stays beside the paper. Nothing hung. As over Wi-Fi
(colour at 600 dpi does not crop), the iX1500 does not crop the width at 600 dpi; black and white over USB is made
from the same scan, so it is the same. Another app held the scanner over Wi-Fi (waiting for the panel) for 22 s during
the first 600 dpi run; the repeat ran with nothing else connected.

## The iX1600

It speaks `ssNR` too, but another project saw no UDP notice for its Scan button, so `standby` reads the
press from `C2` on that model (`SSNR.ScanRequest`). The notes are summarised in
[the roadmap](ROADMAP.md#public-wi-fi-notes-for-other-models). Not yet checked on hardware by this package.

## Open questions

1. Whether `0x0810` changes the tile the panel shows at once, and how long the panel waits for a host after Scan.
2. Whether 30 profiles is the limit, and what the scanner answers to a 31st.
3. The other `icon_id` numbers (letters A = 66 to Z = 91: C = 68 and S = 84 seen), and whether
   `color_id` belongs to the computer: every profile this Mac owns has colour 1, and Home offers no colour choice
   (answered: the user's colour, 1 to 8; see the table above).
4. The UDP 53220 notice (u32 at 8 `0x30`) and the `D9` reply's two repeats of the page count (answered in part: the
   first is the page count); `C2` byte 16 (`80` before connecting, `e0`
   connected, `e1` pairing, `d0` while the panel's settings screen was open, `c0` while a mode-1 client holds it) and
   byte 20.
5. What `prof_desc` holds: 48 characters in every profile seen.
6. How long the panel waits for a chosen user's host before "The device is not responding" (removing a user is
   answered above).
7. The iX1500's power-off and Wi-Fi setup over Wi-Fi (`E6` closed the connection; control command `0x40` not tried),
   and the discovery reply's bytes 124-143.
8. Over USB: what the `0x0700` reply (`01 00 00 00`) and `0x0a00` mean, pages `3A` and `2B`, and the `f1` CDB. (Whether our own
   `SETUP PROF INFO` calls take the panel and get the tile's Scan: answered, yes; see "Our own code over USB".)
9. Which byte of the cropping block hangs the iX1500 at 600 dpi over Wi-Fi (answered in part: not byte 13 and not `E9`;
   the app never sends colour above 300 dpi, so there is no capture to copy).
10. Black and white: answered (previous section): 150, 200 and 300 dpi windows give 300, 400 and 600 dpi pages,
    cropped, with both sides. Not yet run: a sheet longer than the automatic size, and a stack.
