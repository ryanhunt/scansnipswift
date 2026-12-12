# Capturing a ScanSnap's USB traffic

To learn what an app such as ScanSnap Home sends a scanner over USB, record the traffic, then turn it into a
list of SCSI commands with `scansnip decode-usb`. This is how to find commands nobody has documented, such as
what ScanSnap Home sends to change a setting, or a new model's scan sequence.

**Captures hold private data.** They contain the scanner's serial number (in device ID and VPD replies), any
passwords and Wi-Fi keys sent during setup, and the images of whatever was scanned. A capture of the Wi-Fi setup
also holds the settings file, whose `PwdCode` decodes to the password that signs in to the scanner over Wi-Fi
(checked on an iX500, 2026-11-30). Keep them in `captures/`
(ignored by git), scan a blank sheet with a pen mark rather than a document, and never commit or attach a
capture. Commit the facts you learn from it.

## Where to capture

| Route | Status |
|---|---|
| **Windows with USBPcap** (Wireshark's installer includes it) | The usual way. Run ScanSnap Home for Windows and capture on the USBPcap interface of the root hub the scanner is on. |
| **Windows 11 on ARM in a VM** on an Apple silicon Mac, with the scanner passed through to the VM | ScanSnap Home for Windows supports the iX100 on ARM-based Windows 11 since May 2026 (PFU's announcement). Whether USBPcap installs on ARM64 Windows is not yet checked. |
| **Linux with usbmon** (`sudo modprobe usbmon`, capture on `usbmonN`) | Works for any app that runs on Linux; ScanSnap Home does not. |
| **macOS** | Not available: the `XHC` capture interfaces need System Integrity Protection turned off on Apple silicon and are reported broken on recent macOS. Do not turn SIP off for this. |

## Steps (Windows)

1. Install Wireshark with USBPcap, and ScanSnap Home for Windows. Plug the scanner in and let Home find it,
   then quit Home.
2. Start Wireshark as administrator and capture on the USBPcap interface for the scanner's hub (with USBPcap's
   "capture from all devices" on, or only the scanner's device).
3. Do the one thing you want to learn, and nothing else: for example open Home's Wi-Fi tool and rename the
   scanner. Note the time.
4. Stop and save as `captures/<what>.pcapng`.
5. Decode on the Mac (on Windows, only the `ScanSnipCapture` library builds, not the `scansnip` tool; see
   "Decoding on the PC" in [CAPTURING-iX1500-USB.md](CAPTURING-iX1500-USB.md)):

```bash
swift build --package-path Tools/scansnip
Tools/scansnip/.build/debug/scansnip decode-usb captures/<what>.pcapng --bytes 32
```

Each line is one command: its name, CDB, the data sent (SEND DIAGNOSTIC's 16-character command name, such as
`SETUP NET START `, is shown as text), the data read back and the SCSI status. `ScanSnipCapture` does the
decoding (classic pcap and pcapng; USBPcap and Linux usbmon link types).

## Wi-Fi setup captures

ScanSnap Home's Wi-Fi settings talk to the scanner over USB with SEND DIAGNOSTIC `SETUP NET CMD   ` and RECEIVE
DIAGNOSTIC (layouts in docs/PROTOCOL-iX500-WiFi.md, "Over USB: Wi-Fi setup and pairing"). Its replies run to
4100 bytes, so decode with `--bytes 4200` to see them whole:

```bash
Tools/scansnip/.build/debug/scansnip decode-usb captures/<what>.pcapng --bytes 4200
```

These captures are the most private kind: the settings file (opcode 2) and the join (opcode `0x1006`) carry the
network's name and the encoded key (which decodes with a published key), the scanner's password, its serial
number and the computer's host ID. When working out a layout, print each field's offset, length and kind
(digits, text, binary) rather than its value, and write placeholders such as `<SSID>` in the notes.

## What to capture next

- Done (2026-12-07): the iX1500 with ScanSnap Home for Windows, following
  [CAPTURING-iX1500-USB.md](CAPTURING-iX1500-USB.md): its panel-user commands, scans, quitting and the Wi-Fi tool's
  reads (docs/PROTOCOL-iX1500-WiFi.md, "Over USB").
- Done: opening and quitting ScanSnap Home with an iX100 in Cloud mode (MODE SELECT page `2C` ends and restarts
  the Cloud wait; docs/PROTOCOL-iX100-WiFi.md). Home has no switch for Cloud mode itself; its Wi-Fi tool's
  Initialize runs `erase_token`, which alone turned an iX100's Cloud mode off (2026-12-12).
- **iX100, Wi-Fi setup** from ScanSnap Home's Wi-Fi tool: viewing the settings, then re-applying the same
  network (see the staged plan in docs/ROADMAP.md).
- Done (2026-11-29): an iX500 found by ScanSnap Home, a duplex colour scan, a grey front-only scan, and Home's
  Wi-Fi settings viewed and then applied (which also pairs the Windows computer). USBPcap's default snapshot
  length keeps 65,508 bytes of each 64 KiB read, enough for the commands but not for whole images.
- Done (2026-11-30): the iX500's network applied again, and WPS started then cancelled.
- Done (2026-11-30): the iX500's Wi-Fi settings initialized (Maintenance menu), and "Recover USB"; then the
  name and password set, a network joined, a wrong passphrase, and a second network. Home offered no switch to
  the iX500's own access point.
- Done (2026-11-30): the iX100 set to Direct Connect in Home (`0x1013`; it stayed on the home network). Home
  showed no such switch for the iX500. Still to capture: Home's Wireless mode set to Direct Connect *fixed*,
  which should change `WifiMode`.
  Leave each capture running until Home closes the session (`SETUP NET END`), 7 s or more after its last reads.
