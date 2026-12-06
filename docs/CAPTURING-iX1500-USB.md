# Capturing ScanSnap Home with an iX1500 over USB (Windows)

A checklist for one session at the Windows PC. The general setup (Wireshark, USBPcap, decoding) is in
[CAPTURING-USB.md](CAPTURING-USB.md); this page says what to record for the iX1500 and why.

**Why:** over USB the iX1500 already scans with the iX500's sequence, but its panel offers Scan only to a host that
holds a panel user, and ScanSnap Home does that over USB with commands nobody has documented (`SETUP PROF INFO`,
`CONF DATA READ`/`SEND`/`SAVE`, `EXEC APP FUNC`, named in Home's helper). Until they are captured, `USBScanner`
refuses standby (the Scan button), the setup writes and power-off on the iX1500. These captures also give Home's
settings for 600 dpi, grey and black and white, and what it sends on quitting (over Wi-Fi, the quit call wiped the
panel's users when this library sent it).

## Before you start

- **Paper:** blank sheets with a pen mark (a letter or a line), never a real document. Captures keep image data.
- **Free the scanner:** quit ScanSnap Home on the Mac (quit it from its menu, do not kill `SshResident`), close the
  demo app on the iPhone and stop any `scansnip` listener. Otherwise they fight Home for the panel.
- **Plug the iX1500 straight into the PC** (no hub or dock), on its own USB port if you can. Leave its Wi-Fi as it
  is, but check that Home on Windows reports the scanner as connected **by USB**. If Home only shows it over
  Wi-Fi, turn the scanner's Wi-Fi off on its panel for this session and turn it back on at the end.
- **ScanSnap Home for Windows:** the current version. If it has never seen the iX1500, the first capture records
  adding it.
- **Wireshark with USBPcap**, started as administrator, capturing on the USBPcap interface for the iX1500's root
  hub (with "capture from all devices" on, or only the iX1500). The default snapshot length is fine.
- **A notes file** (template at the end): for each capture, the time you did each thing and what the panel showed.
  The panel's screen matters as much as the bytes.

One capture per step: start capturing, do the step and nothing else, **wait 15 s after the last thing happens**
(Home keeps talking after the screen settles), then stop and save as `ix1500-usb-<nn>-<name>.pcapng`.

## The captures

In order of importance. 1 to 4 are the ones that matter most; do the rest if there is time.

| # | File | Do this | Note down |
|---|---|---|---|
| 1 | `01-add` | Only if Home has never added the iX1500: with Home closed, start the capture, open Home and add the scanner by USB as Home asks. Skip if it already knows it | Each screen Home showed; the panel's screen when it finished; the user name the panel shows for the PC |
| 2 | `02-connect` | Quit Home. Start the capture. Open Home and wait until the panel shows the PC's user with its tiles and Scan **not** greyed out | How long it took; whether the panel switched user by itself or you chose the PC's user |
| 3 | `03-tile-scan` | Home open, the panel showing the PC's user. Start the capture. Put **one** marked sheet in and tap Scan on a tile. Wait until Home has saved it | Which tile; time of the tap; whether Home showed the scan |
| 4 | `04-quit` | Home open and holding the panel. Start the capture. Quit Home from its menu (or the tray icon's Exit). Wait 15 s | What the panel showed afterwards: which user, whether the PC's user is still listed |
| 5 | `05-switch-user` | Open Home again (not captured). Start the capture. On the panel, choose another user (any other computer or ScanSnip user), wait 10 s, then choose the PC's user again and wait until its tiles are back | Times of both switches; what the panel showed in between |
| 6 | `06-hold-scan` | As 3, but hold Scan on the tile for about 3 s until the button turns yellow, with one marked sheet | Whether it turned yellow; the page length Home saved |
| 7 | `07-profile-edit` | Start the capture. In Home, add a new profile (any name, for example `Capture test`), save, and wait until the panel shows the new tile. Then delete it and wait until the tile is gone | Times of the add and the delete |
| 8 | `08a-600dpi`, `08b-grey`, `08c-bw` | One capture each: scan one marked sheet from Home's own Scan window (not the panel) at 600 dpi colour both sides; then 300 dpi grey front only; then 300 dpi black and white | The settings chosen in Home for each |
| 9 | `09-power-off` | Start the capture. Open the scanner's settings in Home, read the automatic power-off value, change it to another value, apply, then set it back to what it was (4 hours on the panel) and apply | The values, in order, and the times you applied them |
| 10 | `10-wifi-view` | Start the capture. Open Home's Wi-Fi settings tool for the iX1500 (as you did for the iX500), let it read the scanner's settings, then **Cancel without applying anything** | Nothing to change: just confirm nothing was applied |

If Home offers a "Display of profiles" choice (selected user, all users, connected user), leave it on its default.
If anything goes wrong (a jam, "The device is not responding", Home losing the scanner), stop the capture and keep
it: label it `-failed` and note what happened. Those are useful too.

## Afterwards

- Turn the scanner's Wi-Fi back on if you turned it off, and set the power-off back if step 9 was interrupted.
- **The captures are private.** They hold the scanner's serial, its passwords and, in step 10, the Wi-Fi key. Copy
  them to the Mac's `captures/` folder (git-ignored) by USB stick or a local share, not by email or a cloud drive,
  and delete them from the PC once they are on the Mac.
- Tell Claude which files are there and paste the notes file. It decodes them on the Mac with:

```bash
swift build --package-path Tools/scansnip
Tools/scansnip/.build/debug/scansnip decode-usb captures/ix1500-usb-02-connect.pcapng --bytes 4200
```

## Notes template

```text
Date:              ScanSnap Home version:          iX1500 firmware (panel):
Home showed the scanner as connected by: USB / Wi-Fi     Scanner Wi-Fi turned off for the session: yes / no
Panel user for the PC is named:

01-add        start hh:mm:ss  ... what I did at each time ... panel showed: ...
02-connect    ...
03-tile-scan  ...
04-quit       ...
(and so on; anything odd, with its time)
```
