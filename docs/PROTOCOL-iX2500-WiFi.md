# Experimental iX2500 Wi-Fi scanning

**Not yet checked on hardware.** This is an interoperability hypothesis from static inspection of
ScanSnap Home 4.2.0 for macOS and the bundled iX2500 firmware 0V00 on 16 December 2026.
The tests use a synthetic peer and generated images. A real scanner can reject the session, feed
incorrectly or jam. Start with a single disposable sheet with a different mark on each side.

## Finding and authenticating the scanner

[Discovery and source files](ROADMAP.md#scansnap-home-and-firmware-findings) describe the 164-byte
reply. Even when its tag is `ssNR`, Home uses `SSDevCtlIris` for product `031A`. The scan goes
over HTTPS on port 443. There is no iX1500 TCP reservation in this path. Probe the device first
with `scansnip discover <address>`. The separate `info` and `info --feeder` requests try GETs without
a session. A refusal there does not establish whether an authenticated scan will work.

The client uses system TLS trust by default. If the scanner uses a private certificate, the owner
can supply an independently verified copy of its exact leaf certificate in DER format. This selects
that certificate as the trust decision for this client, including for a self-signed device or a
name that differs from its IP address. A changed certificate requires fresh verification. Do not
automatically trust a certificate obtained from discovery or an unauthenticated connection.
The client refuses redirects. The CLI does not trace HTTPS bodies, credentials or image URLs.

Home's `SSNetworkComFrwk` and the firmware's `libweb_api.so` agree on the following sequence.
Paths are relative to `/api/v2/`. POSTs carry JSON with a `mode` and, when needed, `parameters`.

| Operation | Method and path | Data |
|---|---|---|
| Create session | POST `session/` | `create`, `access_mode=0`, `timeout_minute=1`, `connector_id.local_id`, optional `password` |
| Lock | POST `init-function/device/` | `lock`, `occupier_info` with the same `local_id` and `function_type=1` |
| Submit task | POST `scan-control/task/` | `register`, `connector_id` and `task.streams` |
| Start | POST `scan-control/` | `begin`, `connector_id`, `control_function` and `other_info` |
| Read sheet | GET `scan-control/images/info` | `mode=duplex`, odd `image_block_num`, `local_id` |
| Read each side | GET `scan-control/images` | `mode=0`, consecutive `image_block_num`, `local_id` |
| Acknowledge pair | POST `scan-control/images/` | `delete`, `connector_id`, first and last block, `image_part_num=0` |
| Stop on failure | POST `scan-control/` | `cancel`, `connector_id`, empty `control_function` |
| Finish job | POST `scan-control/` | `end`, `connector_id` |
| Unlock | POST `term-function/device/` | `unlock`, same `occupier_info` |
| Close session | POST `session/` | `delete` |

Use a stable random UUID per installation. Home sends it as 32 upper-case hex digits without
separators. The local path omits the account ID. Discovery byte 36 bit 3 is Home's RED flag.
When set, supply the provisioned device authentication code for session creation only. The CLI
prompts without echo. There is no code provisioning, password derivation or automatic retry.
The firmware's `session_create_` generates a 32-character `session_id`. Every subsequent request
in that session uses it as a Bearer token. Never share tokens, device codes, real IDs or raw replies.

The firmware's `occupied_lock_` applies an optional `system_time` before acquiring the lock.
We omit it to leave the scanner's clock alone. The firmware accepts an empty `control_function`
on begin and defaults its application type to 1. With a profile, `other_info` holds `prof_id`
(lower-case UUID without separators) and `manual_combine=false`. Without one it is empty.
The firmware proceeds to start the job when it cannot extract a profile, but a running scanner
might still require a matching profile or connector. This client never creates or edits panel users.

## Scan settings shared with iX2400 and iX2500 USB

Home's `SSDevCtlIris::ScanPrepare`, `SSDevCtlS2500::DoScanModeSetting`,
`SSDevCtlS500::DoSetWindowInfo` and `SSDevCtl5110::MakeWindowDescriptor` give the layout.
The firmware's `scan_control` parses the stream fields. The package constructs the bytes in
[FujitsuUSBRicoh.swift](../Sources/ScanSnipProtocol/FujitsuUSBRicoh.swift) and the JSON in
[IX2500Scan.swift](../Sources/ScanSnipProtocol/IX2500Scan.swift).

- The first Wi-Fi implementation requests 300 dpi colour duplex JPEG on ordinary paper.
  USB also allows 600 dpi and raises 150 or 200 to 300. There is no long-page mode here.
- `mode_select` carries pages `3C 38 35 3A 2B` in order, each with its parameter list length.
  Page 38 assumes ordinary feed. No counter clear is sent.
- `set_window` describes 200 bytes including the eight-byte header. Its data array contains two
  96-byte descriptors, IDs `00` and `80`. Resolution is at offsets 2 and 4. The dimensions
  `2880` by `4410` (hex, in 1/1200 inch) are repeated at offsets 14 and 78.
- `send` has one 266-byte gamma table, type `83` hex. `scanner_control` selects function 1.
  Home skips the older pre-read setup and separate JPEG quantisation tables.
- On USB the no-profile batch uses a 24-byte MODE SELECT page `2C` with `04` at start and
  `05` at end. Feeder selection is `F1 00 00 00 01 00 00 00 00 00`. USB still assumes the
  existing duplex feed, side reads and early-pickup cleanup work on these models.

## Image transfer and cleanup

Home's `SSDevCtl::ScanPapers_iris` requests metadata for blocks 1, 3, 5 and so on.
The second record describes the sheet. The firmware template at `work_tmp/image/_metadata.json`
uses strings for the flags. The client accepts booleans and numeric forms too. A detected error,
multifeed indication, inconsistent side labels or missing sheet size stops the scan. The firmware's
`scan_control_image_info::get_` reports a wait timeout as internal error with `error_code=1`.
Only this metadata condition gets another attempt, up to three attempts 500 ms apart.

For each pair, including the one marked `end_of_scan`, read both JPEGs. The big-endian line count
at offset 12 of `metadata[1].image.read80` shortens a window-height JPEG without recompression.
The client checks the JPEG framing and opens both images with ImageIO before calling the app for
the front and then the back. JSON is limited to 1 MiB and each JPEG to 64 MiB.

After both callbacks succeed, acknowledge only that pair. A failed save may leave a front file
on disk. A cancelled or failed job attempts cancel and end, unlocks if it obtained the lock and
closes its own session. Cleanup continues after an individual failure. There is no bulk deletion
or attempt to recover another session. A dropped connection can still leave the scanner busy.

## Findings from a real scanner

From [thecodinglab/snapctl](https://github.com/thecodinglab/snapctl) (MIT) `docs/protocol.md`, commit 5153f31, on firmware
0W00. Read on 2026-12-24. **Not yet checked on hardware by this package.**

- **Discovery:** it answers `ssNR` with 164 bytes, and does not answer `VENS`. The address field is `0.0.0.0`.
- **Approval:** the scanner runs in RED mode. It refuses a session (HTTP 400) without a key that the user approves on the
  panel. The key then goes in `password` for every session, so it is what this client calls the device code. The approval calls are
  in snapctl's section 6.2. This package does not send them.
- **Panel selection:** the scanner scans only for the host chosen on its panel. A host appears there only after it
  writes a profile. This client writes none, so an approved key alone may not be enough.
- **Certificate:** one leaf for `CN=ScanSnap` with no subjectAltName, from a PFU CA that is not public. System trust
  should therefore refuse it, and the client needs `trustedCertificate:`.
- **Scan button:** a 68-byte UDP notice with the `ssNR` tag, command 1, to the port the host registered. `C2` byte 4 bit 0
  also shows the press, in `device-info/hardware-status`.

## What needs a real scanner

Check TLS and authentication first, then whether a job without a profile feeds. Compare the
returned page count, order, height, colour, orientation and final-sheet flag against a marked
sheet. Verify release by repeating the scan. Only then try a stack or cancellation. Report the
firmware revision, failed operation and numeric status, keeping all identifiers and images private.
Panel standby, device-code enrolment, cloud workflows and detailed paper fault decoding remain open.
