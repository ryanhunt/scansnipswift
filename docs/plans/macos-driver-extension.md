# Plan: the DriverKit driver on macOS, as a third USB path

Written 2026-12-13 in Simple Technical English. **Status: proposed. Nothing here is built.** This is desk work: no code
was changed and no scanner was used. Claims about our own scanners come from CLAUDE.md and the driver's README; claims
about Apple come from the pages linked in the text. Anything marked **not checked** needs a run on hardware or a read of
Apple's own answer. "Inferred" means our reading, not Apple's words.

Background: [the iPad driver](../../Drivers/ScanSnipUSBDriver/README.md),
[the research on USB in the Mac App Sandbox](../research/mac-app-sandbox-usb-and-app-review.md).

## 1. Why, and when to build it

Today a Mac has two USB paths (`USBTransport`, 0.4.9):

| Path | Works sandboxed | Needs Apple's approval |
|---|---|---|
| IOUSBHost (`IOUSBHostChannel`) | No. The open is refused (macOS 27.2, 2026-12-12). | No |
| IOUSBLib (`IOUSBLibChannel`) | Yes, with `com.apple.security.device.usb`. | No |

A driver extension would be a third path (`DriverKitChannel` on macOS). It costs more than the other two:

- Apple must approve a DriverKit grant for vendor ID `0x04C5` before we can distribute it.
- The user must approve the extension in System Settings.
- The app must live in /Applications.
- **The driver may take the scanner away from other software** (section 4).

So it is a fallback. It buys one thing the other two paths cannot: a path that does not depend on IOUSBHost or IOUSBLib
staying open to sandboxed apps.

**Triggers to build it** (any one):

1. Apple restricts or removes IOUSBLib for sandboxed apps (release notes, a deprecation marker on
   `IOCreatePlugInInterfaceForService`, or a sandbox change that makes our sandboxed test app fail).
2. App Review rejects the `device.usb` plus IOUSBLib build of a Mac App Store app.
3. IOUSBLib proves unreliable on a scanner or macOS version that IOUSBHost handles (unsandboxed) and we need a sandboxed
   fix.
4. The maintainer wants one transport on Mac and iPad. This is a weak reason alone. The driver is the same code, but the
   Mac path adds approval, install and coexistence work that IOUSBLib does not.

**What else could do the job** (the driver is needed only where none of these fits):

| Alternative | Fits | Does not fit |
|---|---|---|
| Stay on IOUSBLib | Sandboxed, no approval | Gone if Apple restricts it (trigger 1) |
| Unsandboxed Developer ID build with IOUSBHost | Works today (inferred from unsandboxed runs) | Not the Mac App Store (guideline 2.4.5(i)) |
| Sandboxed Developer ID build with the `temporary-exception.iokit-user-client-class` entitlement for IOUSBHost | Nobody reviews it outside the Mac App Store | Not the Mac App Store; not tried |
| Wi-Fi (`WiFiScanner`) | All three checked models scan over Wi-Fi, no approval | The scanner's USB-only setup (pairing, the iX500's Wi-Fi setup) and users who want a cable |

So the driver is **uniquely** needed for one case: a Mac App Store app (sandbox required) with IOUSBLib restricted or
rejected, and users who need USB. Outside the Mac App Store a Developer ID build never needs it. Triggers 3 and 4 above
are weaker still: they are reasons to look again, not to build.

**Trigger to drop it:** Apple fixes `device.usb` for IOUSBHost, or says in writing that IOUSBLib is the supported
sandbox route (research question 1 and 2).

**Recommendation: keep it ready, and request the entitlement now.**

1. **File the DriverKit request once the bundle IDs are final** (section 6). The iPad driver needs the grant for
   TestFlight and the App Store (docs/ROADMAP.md), and Apple is slow. Ask for macOS in the same request, but accept an
   iPad-first answer: whether one request can cover both, and whether adding macOS later is cheap, is **not checked**.
   The request names a Mac app and its dext bundle ID, and `userclient-access` lists dext bundle IDs, so decide the
   final IDs first (the maintainer's local iPad build reuses another project's IDs, CLAUDE.md).
2. **Do not build the shipping path yet.** IOUSBLib works today with no approval.
3. **Run one short hardware spike when a scanner session is next free** (step 1 in section 8). It answers the claimed-
   interface question and the sandbox question, which decide how much work this is. Doing it before a trigger fires means we are not guessing on
   the day Apple changes something.

## 2. What carries over, and what differs

### Unchanged

- **The driver's byte-moving.** Write, read, reset (`ScanSnipUSBDriverProtocol.h`). All SCSI logic stays in Swift. The
  1 MiB cap, the abort on client close, and the clear-stall rules do not depend on the OS. **Lazy open (section 4) does
  change the driver**: it moves `Open`, `CopyPipe`, `CreateIOBuffer` and `ClearStall` out of `Start` and `Close` into the
  client's close. The source is shared, so the iPad driver changes too, and its hardware checks (2026-11-29 to
  12-08) no longer cover it: re-run the iPad checks after step 3.
- **`DriverKitChannel`'s framing and recovery.** It wraps `BulkCommand` as the other channels do. It drains leftover
  bytes before its first command. It maps IOKit codes to `ScannerError`. `USBScanner` runs on it unchanged. The package
  already builds this channel on macOS (`#if os(iOS) || os(macOS)`), but it has **not been tried on a Mac**.
- **The buffer rules** from the iPad (`kIOMemoryDirectionInOut` for buffers the driver fills; never write into the
  user client's large output, let the controller fill it). They crashed the driver on iPadOS. Whether macOS has the same
  read-only mappings is **not checked**. Keep the workarounds: they cost nothing.
- **The C client** (`Sources/CScanSnipDriverKit/client.c`): `IOServiceOpen` and `IOConnectCallMethod` exist on macOS.
  Whether the service shows up as an `IOUserService` with our `IOUserClass` on macOS, as it does on the iPad, is **not
  checked**. Apple's sample on macOS finds a driver with `IOServiceNameMatching(dextIdentifier)` instead
  ([sample](https://developer.apple.com/documentation/driverkit/communicating-between-a-driverkit-extension-and-a-client-app)).

### Different on macOS

| Topic | iPadOS (checked) | macOS (this plan) |
|---|---|---|
| Where the extension sits | `App.app/SystemExtensions/` | `App.app/Contents/Library/SystemExtensions/` ([Apple](https://developer.apple.com/documentation/systemextensions/installing-system-extensions-and-drivers)) |
| Turning it on | The user switches it on in Settings > General > Drivers. No code. | The app submits an `OSSystemExtensionRequest` activation. The user approves in System Settings. |
| App entitlements | `com.apple.developer.driverkit.communicates-with-drivers` | `com.apple.developer.system-extension.install` ([Apple](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.system-extension.install): "for all system extension types, including DriverKit"), plus `com.apple.developer.driverkit.userclient-access`: a list of dext bundle IDs, on the **app** ([Apple](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.driverkit.userclient-access)). `communicates-with-drivers` is iPadOS only; Apple's page says "On macOS, use `userclient-access` instead". Apple's sample app gets away without it only because its driver carries `allow-any-userclient-access`, which we reject. |
| Driver entitlements | `com.apple.developer.driverkit`, `transport.usb` for vendor 1221, app sandbox | The same. We do **not** add `allow-any-userclient-access`: it lets any app open the driver. |
| Location rule | None | The app must be in an Applications folder. Apple's list of activation checks includes this. `systemextensionsctl developer on` lifts it for development ([Apple](https://developer.apple.com/documentation/driverkit/debugging-and-testing-system-extensions)). |
| Updates | Raise `CFBundleVersion`; the running dext was replaced in seconds. | Same rule: raise the version, activate again. The delegate decides whether to replace (`request(_:actionForReplacingExtension:withExtension:)`). The result can say the change completes after a restart. Whether our dext needs one is **not checked**. |
| Removal | The user switches it off. | Deleting the app removes it. `deactivationRequest` also removes it ([Apple](https://developer.apple.com/documentation/systemextensions/installing-system-extensions-and-drivers)). |
| Several scanners | One at a time in practice. | Two scanners on one Mac is normal. The channel needs to choose one (below). |
| Bundle ID convention | The driver is `<app bundle ID>.Driver`. | The same, but a helper or login item has another bundle ID, so it must pass `driverBundleID:`. |
| Tooling | `devicectl` | `systemextensionsctl list`, `systemextensionsctl developer on`. |

### New pieces to write (all small)

1. **A Mac `Info.plist` with the three checked models only** (iX100, iX500, iX1500). The iPad plist has twelve
   personalities, nine of them for models that were never run. On a Mac those would claim scanners that other software
   uses (S1500, S510 and others) for no gain. Build it from the same source with a second plist file. The gap: `USBChannel.open` defaults to every USB model in
   `ScanSnapModel.usb`, so `.driverExtension` would find nothing for an S1500 that IOUSBLib opens. It must say "this
   model is not covered by the driver" and not "not connected".
2. **A second dext target in the demo project** for a Mac harness app. Its bundle ID must be `<Mac app ID>.Driver`, so it
   cannot reuse the iPad target.
3. **A Mac demo app.** SwiftPM cannot build or sign a dext, and the `scansnip` command-line tool cannot carry the
   entitlements (restricted entitlements need an app bundle and a provisioning profile; not checked for bare tools). So
   the harness must be an app: install button, state line, info, scan.
4. **`DriverExtensionInstaller`**: a small wrapper around `OSSystemExtensionRequest` that reports states
   (`needsUserApproval`, `activated`, `willCompleteAfterReboot`, `failed`). It picks `.replace` when the new version is
   higher. It goes in its own target, so users of the other two paths do not link SystemExtensions.
5. **Choosing among several scanners.** `DriverKitChannel.open` takes the first matching service. On a Mac it needs
   `productIDs:` and `locationID:` like the other channels. The driver's service is a child of the `IOUSBHostInterface`
   in the registry (inferred), so walk from the interface that `USBChannel.connected()` already finds. Whether the
   personality's `idProduct` is also readable on the service is **not checked**.
6. **A version selector** in the driver contract (read-only: the driver's contract version; an old driver answers
   `kIOReturnUnsupported`, which the client reads as version 0). On the iPad the dext and app
   are replaced together. On a Mac an activation can wait for a restart, so an old dext may meet a new client.
7. **A reopen policy.** After sleep and wake, or a re-enumeration, a channel held by a standby app or login item sees
   `MACH_SEND_INVALID_DEST` and a new registry entry (as on the iPad). The client must close, find the new service and
   reopen.
8. **Mac wording for errors.** `notConnectedMessage` talks about iPads and Settings > Drivers. The Mac message must name
   the approval and the other apps that hold the scanner.

## 3. Signing, distribution and where the user approves

- **Development.** A paid team and a development profile (any vendor ID is allowed there). `systemextensionsctl developer
  on` lets the app run from the build folder, but it also skips the version check (`man systemextensionsctl`), so the
  update test must run with it off. Apple's sample and page tell you to disable SIP first. Whether `developer on` is
  refused with SIP enabled is **not checked**. Run the spike from /Applications with developer mode off if it can be done.
- **Removal may need a restart.** `man systemextensionsctl` lists a state "terminated waiting for uninstall on reboot", so
  "deleting the app removes it" and "Turn off the driver" may end with a restart. Not checked for our dext.
- **Developer ID (outside the Mac App Store).** Sign the dext and the app with Developer ID and the grant's
  provisioning profiles, notarize the app, put it in /Applications. Reported to work
  ([thread 785223](https://developer.apple.com/forums/thread/785223), via the research note). No App Review.
- **Mac App Store.** Allowed ([thread 128181](https://developer.apple.com/forums/thread/128181)), if the grant covers
  that channel and the app is sandboxed. The App Store may rewrite `CFBundleVersion` into a build number such as
  `3433099.287482533`. On the iPad that stopped a driver loading, so keep Xcode from rewriting it. Whether macOS does the
  same is **not checked**.
- **The user's steps.** First launch: the app requests activation, the system shows a notice, the user opens System
  Settings and allows the extension (`requestNeedsUserApproval` fires). The path in System Settings differs between macOS
  versions; read it on the target version, as Apple's pages give none.
- **Sandboxed or not.** Both can be signed with these entitlements. Whether a
  sandboxed app may `IOServiceOpen` the driver's user client with no extra sandbox key is **not checked**, and so is the
  same question for a sandboxed login item.

## 4. The big risk: the driver claims the interface

### What we know

- The iPad driver opens the interface in `Start` and holds it for as long as the scanner is attached. Its own comment says
  the open is exclusive and fails while another driver holds the interface.
- On a Mac, other software wants the same interface:
  - ScanSnap Home's helper `SshResident` **holds the USB interface from login** (CLAUDE.md, checked on hardware);
  - our IOUSBHost and IOUSBLib clients;
  - the `scansnip` tool.
- A kill of Home's helper while it held the scanner once left the iX100 unresponsive until power-cycled (CLAUDE.md). Any
  plan that makes software fight over the interface must avoid forcing that.

### What we do not know (all **not checked**)

1. Does a dext that is matched but has **not opened** the interface stop IOUSBHost or IOUSBLib opening it?
2. Does an exclusive open by the dext stop them? (Expected yes: both report exclusive access for other holders.)
3. Does Home's helper open the interface with a "seize" option? A seize normally asks the current holder to close it;
   whether a dext is told at all is unknown. Home might also open the device and set its configuration again, which would
   tear the dext down too. Either way Home could end our session mid-scan, and our driver would see an abort.
4. If Home holds the interface when the dext starts, and the dext's `Start` fails, does macOS match the dext again when
   Home lets go? If not, the user must replug the scanner.
5. ~~Can a dext share the interface?~~ **Answered:** no. Apple says "Only one service at a time may open a session to the
   interface", and the only documented option selects an alternate setting
   ([Apple](https://developer.apple.com/documentation/usbdriverkit/iousbhostinterface/open)). Sharing is not an option.

### The options

| Option | Verdict |
|---|---|
| **Narrow the match.** Match only the three checked models, interface 0, configuration 1. | **Do it.** It is free. It stops us claiming scanners we never ran. It cannot go finer than a model: matching uses descriptor values (`idVendor`, `idProduct`, `bConfigurationValue`, `bInterfaceNumber`), not "an app wants this now". |
| **A probe score that leaves the interface unclaimed.** | **Reject.** `IOProbeScore` ranks drivers that compete for a provider. Nothing from Apple matches this vendor-class interface on our Macs (inferred from the registry reads with Home installed; other vendors' software is **not checked**), so there is nobody to lose to. DriverKit's `IOService` reference lists no probe hook either ([Apple](https://developer.apple.com/documentation/driverkit/ioservice)). A driver that declines in `Start` leaves the interface free, but then it is no driver. |
| **Open the interface only while an app is connected (lazy open).** `Start` registers the service and opens nothing. `NewUserClient` opens the interface and takes the pipes. The close follows the client's. | **Recommended, with limits.** Another program can use the scanner whenever no app has a channel open. If it already holds the scanner, the app gets a distinct "held by another program" error (not the "second client" code: `NewUserClient` must return something the client can tell apart). It also removes the dext's long-term hold that unknown 4 depends on. Unknown 1 and 3 decide whether it works. **Limits:** (a) `USBScanner.standby` polls every 40 ms, so an app waiting for the Scan button holds the interface for as long as it waits: the same exclusion as an eager open. (b) ScanSnap Home's helper holds it from login, so with Home installed the app gets "held" every time, as IOUSBLib does today. The driver does **not** improve coexistence with Home. Its value is a sandbox-safe path. (c) Today a transfer may outlive its client (`inFlight`), and resources are freed only in `free()` for that reason, so closing the interface at client close races with such a transfer. Close it when the in-flight transfer ends, not before. |
| **Match only while the app wants it** (activate before a scan, deactivate after). | **Reject as the normal path.** Activation takes seconds, it may prompt, and a request that fails or waits for a restart in the middle of a job is worse than a held interface. Keep `deactivationRequest` as the user's way out ("Turn off the driver"). |
| **Unload on demand** (the dext ends itself when idle). | **Reject.** After `Terminate` nothing rematches until the scanner is replugged (inferred). Lazy open gets the same benefit without that. |
| **Tell the user.** | **Required in any case.** The app's driver screen and the docs list what the driver does, what it blocks while a scan runs, and how to turn it off. This is the only option that works if the hardware answers are bad. |

### What the spike decides

If the answers to 1 and 3 are good (the dext does not block others when idle, and Home does not seize), lazy open makes
the driver a polite neighbour, and the rest of this plan goes ahead. If they are bad:

- A dext that blocks Home even when idle is only acceptable in an app whose users do not run Home. Then the driver
  ships in a separate, opt-in build, off by default, with a "Turn off the driver" button. The IOUSBLib build stays the
  default.
- If Home seizes, we cannot protect a running scan. We document it and fail the scan with the abort error.
- If the driver fails every sandboxed open anyway (unknown in section 3), the plan stops. Drop it.

Do not spend design time past the narrow match and lazy open until the spike answers these. Nothing else here can be
known without trying on hardware.

## 5. API

Keep it small and keep the existing paths untouched.

```swift
public enum USBTransport {
    case automatic, ioUSBHost, ioUSBLib
    case driverExtension          // new
}
USBChannel.open(transport: .driverExtension, productIDs: ..., locationID: ..., driverBundleID: nil)
```

- **`.automatic` never picks `.driverExtension`.** `firstChoice(sandboxed:)` and the fallback from IOUSBHost to IOUSBLib
  stay as they are. Unsandboxed and IOUSBLib users see no change in behaviour, no new link and no new prompt. An app that
  shipped the driver asks for it by name.
- **Source compatibility.** `USBTransport` is a public `CaseIterable` enum. A new case breaks a client's exhaustive
  `switch`. Ship it in a minor release with a note in the changelog. The `scansnip` tool's `--transport` option gets no
  `driver` value: the tool cannot carry the entitlements (section 2), so the option could never work.
- **`DriverKitChannel` on macOS** gains the selection arguments (section 2, piece 5) and the macOS wording. Its iPad behaviour does not
  change.
- **State for the app's UI.** A helper reports: not installed, needs approval, installed with no scanner, ready. Reading
  the I/O Registry needs no entitlement, so this works sandboxed.
- **Installer.** `DriverExtensionInstaller` (own target, macOS only). It owns the `OSSystemExtensionRequest` and its
  delegate.
- **A later option,** only if the spike and some real use show it helps: `automatic` falls back to the driver after both
  other paths fail with a refusal (not "held by another app") and the driver's service is already in the registry. Do not
  build this first.

## 6. Apple's approval

- **One request, not two.** The iPad TestFlight and App Store build already needs `com.apple.developer.driverkit` and
  `transport.usb` for vendor 1221. Ask for macOS in the same request and say so. Apple ties the grant to the team and
  asks for "the complete set of entitlements you use to support one product" in one group, and a profile can use only
  one group ([Apple](https://developer.apple.com/documentation/driverkit/requesting-entitlements-for-driverkit-development)).
  So the group must hold everything the driver needs. The portal makes profiles per App ID and platform (inferred), so
  expect one grant and two sets of profiles.
- **What the group holds:** `com.apple.developer.driverkit`, `com.apple.developer.driverkit.transport.usb` for
  `idVendor` 1221 (the entitlement allows every product of the vendor, whatever the plist lists). Add `userclient-access` to the request: it is the only macOS route. Whether it is a separate request or part of the group is **not checked**. The
  `system-extension.install` capability is self-service in Xcode ([Apple](https://developer.apple.com/documentation/driverkit/requesting-entitlements-for-driverkit-development)).
- **Third-party vendor ID.** DTS said in Aug 2026 that no authorisation from the device maker is normally needed
  ([thread 842748](https://developer.apple.com/forums/thread/842748), via the research note). The README and ROADMAP
  still say to expect a request for PFU's authorisation. Leave them until a real answer arrives.
- **Time.** Apple gives no figure. Developers report over three weeks, and one reports ten weeks or more after the wrong
  request was approved ([thread 847383](https://developer.apple.com/forums/thread/847383), search summary). Plan for one
  to three months. Get the request right the first time, and use the status thread Apple's email opens.
- **Channels.** Each grant says which channels it covers (search summary). Say in the request: TestFlight, Mac App Store
  and Developer ID, on iPadOS and macOS.
- **Channel.** Outside the Mac App Store there is no App Review, and IOUSBHost unsandboxed, or IOUSBHost with a
  temporary exception, already works without a driver (section 1). So a Developer ID build never needs the driver; it
  would use it only if both IOUSB paths failed. The driver's real use is the Mac App Store, which adds sandbox, review and
  the vendor-ID question. Stay on IOUSBLib there until a trigger fires.
- **Draft for the "Describe" field** (replace the brackets; add no app or company name beyond Fujitsu, PFU and Ricoh):

  > We write a document-scanning app, [app name], for Mac and iPad. It controls Fujitsu and Ricoh ScanSnap document
  > scanners over USB (USB vendor ID 0x04C5, three models: iX100, iX500, iX1500). We do not make these scanners. We own
  > them and test on them. Our code speaks the scanners' protocol, which we worked out from public information and our
  > own tests, with no vendor code. The driver extension only moves bytes between the app and the scanner's bulk
  > endpoints. It has no protocol logic. On the Mac, only apps signed by our team that carry `userclient-access` for this
  > extension can open its user client. The iPad driver holds the scanner's interface while the scanner is attached; for
  > the Mac we plan to open it only while our app has a connection open. We ask for the DriverKit entitlement and the
  > USB transport entitlement for vendor 0x04C5 (all products: three models are tested on our hardware, the others are
  > listed and untested), for iPadOS (M-series iPad) and macOS, for TestFlight, the App Store and Developer ID. The Mac
  > app activates the extension with the System Extensions framework and is installed in /Applications. Please tell us if
  > you need anything from the device maker.

  Write only what exists on the day of filing. If the iPad plist still lists nine untested models then, say so; or trim
  it to the three checked models first. If lazy open is not built, drop the sentence about the Mac plan.

## 7. Tests and the hardware checklist

### Without hardware (write these with the code)

- **Transport choice.** Extend `USBTransportChoiceTests`: `.automatic` is unchanged and never tries the driver;
  `.driverExtension` is the only way to it, and its errors are not retried on another path.
- **Service choice.** A pure function that takes a list of (registry entry, product ID, location ID) and picks one, as
  `USBRegistry.take` does. Test the empty list, two scanners, a location.
- **Error text.** The table in `DriverKitChannel.error`, with the new macOS wording: exclusive access names other apps;
  not found names approval and the cable.
- **Installer.** The state machine against a fake request manager: approval needed then done; replace only when the new
  version is higher; failure codes pass through.
- **Plist and entitlement checks.** Read the Mac `Info.plist` with `PropertyListSerialization` and expect exactly the
  `ScanSnapModel.checked` product IDs, interface 0, configuration 1, vendor `FujitsuUSB.vendorID`. Check the entitlement
  files the same way. Break one value to see the test fail.
- **Contract.** `SSUSB_MAX_TRANSFER` and the selectors, shared by both sides (the iPad notes warn that a mismatch breaks
  every connection and no Mac test catches it).
- **Builds (CI skips docs only).** The Mac dext builds unsigned with `xcodebuild -sdk driverkit CODE_SIGNING_ALLOWED=NO`.
  `codesign -d --entitlements -` on the signed app shows both sets.

### With hardware (not run; not checked)

Run in this order. Stop at the first bad answer and read section 4.

**A. The spike** (one scanner, development signing; from /Applications with developer mode off if it can be done,
otherwise `systemextensionsctl developer on`; see section 3). It needs a throw-away Mac dext target, a harness app with a
throw-away `OSSystemExtensionRequest` (step 5's installer comes later), and an eager and a lazy build of the driver. Run
A0 first: it is the plan's stop condition.

- A0. **Sandboxed first.** A sandboxed harness with the shipping entitlements (`app-sandbox`, `device.usb` if needed,
  `system-extension.install`, `userclient-access`) does `IOServiceOpen` on the dext's user client and runs `info`. If this
  fails with no fix, stop: the driver does not solve the sandbox problem (section 4).
- A1. The dext activates and the user approves it. `systemextensionsctl list` shows it activated.
- A2. With the dext matched and **no app connected**, IOUSBHost, IOUSBLib and `scansnip usb info` still open the scanner.
- A2b. The same, then **ScanSnap Home started** (with the idle dext): does Home find the scanner and scan? This is
  unknown 1 for the software that matters.
- A3. The same with the dext holding the interface (eager open; a throw-away build).
- A4. ScanSnap Home running (its helper holds the interface), then the dext activated or the scanner replugged: does the
  dext start, and does the app get a clear error?
- A5. The dext's session open, then Home started. Log the dext's `Stop`, the registry entry IDs and the IOUSBHost log, to
  tell a seize from Home opening the device and setting its configuration again, which would also tear the dext down.
- A6. After Home quits, does the dext match again with no replug?
- A7. The service appears with `IOUserClass` and the registry walk finds the interface's child.
- A8. A standby app (the 40 ms poll) holds the interface: confirm another program is refused for as long as it waits.

**B. The matrix.** Each cell is one pass of **info, a two-sided scan and a three-sheet stack**. Kill the app mid-page and
unplug mid-page **once per model**, with a single labelled sheet and Home quit. CLAUDE.md records an iX100 stuck until
restarted after a failed mid-page read, an iX500 jam from a job left open with paper, and an iX100 left dead after
software that held it was killed. Do not repeat those in every cell:

| | iX100 | iX500 | iX1500 |
|---|---|---|---|
| Unsandboxed, Home quit | | | |
| Unsandboxed, Home running | | | |
| Sandboxed app, Home quit | | | |
| Sandboxed app, Home running | | | |

Also: both scanners plugged in (choice by product ID and location); a sandboxed login item; sleep and wake; the iX100
dropping off USB (seen on the iPad, section "Seen on the iPad" of its README); a fresh user account for the approval
steps; an app update that raises the version (replace in place, and after a restart if needed); deleting the app
removes the dext; the app outside /Applications gives a clear error; a notarized Developer ID build on a Mac that never
built it; and, last, the IOUSBLib build still works on a Mac with the dext installed.

No model beyond the three is driven (CLAUDE.md).

## 8. Steps, sizes, risks, open questions

S is about a day, M is two to four days, L is one to two weeks (not counting waits).

| # | Step | Size | Needs |
|---|---|---|---|
| 0 | File the Apple request (section 6) | S, then a wait of weeks | the maintainer's Apple account |
| 1 | The spike (A0-A8): Mac harness app, throw-away dext target and activation code, eager and lazy open | M to L | scanners, a Mac with ScanSnap Home installed, a paid team |
| 2 | Decide from the spike (section 4); write the decision here | S | step 1 |
| 3 | Driver: Mac plist (three models), lazy open with the in-flight race handled, a distinct held-by-another error, version selector; re-run the iPad checks | L | step 2 |
| 4 | Client: service choice, macOS wording, `.driverExtension`, `driverBundleID` | M | step 3 |
| 5 | `DriverExtensionInstaller` and its tests | M | step 3 |
| 6 | Developer ID signing, notarization, update and removal flows | M | the grant |
| 7 | The hardware matrix (section 7B) | L | steps 3-6, scanners |
| 8 | Docs: README, DEVELOPER-GUIDE, the driver's README, apple-platform-notes entry | S | step 7 |
| 9 | Mac App Store build, if wanted | M plus review | the grant covers it |

Steps 3-5 are one change each. Steps 0 and 1 can run before any trigger.

**Risks**

- The driver blocks other scanner software (section 4). Highest.
- Apple's grant is slow or refused, or asks for PFU's authorisation. A request with errors costs weeks.
- Approval is a user step. Some users will never finish it. The app must work (through IOUSBLib) without it.
- The App Store rewriting the version stops the driver loading (**not checked** on macOS).
- A dext replaced after a restart meets a newer client (the version selector covers it).
- A sandboxed app or login item may be refused the driver's user client (**not checked**).
- A killed app mid-scan leaves a scanner stuck. The drain on open handles an iPad kill; a Mac run is **not checked**.
- A second code path means a second set of bugs. The tests above and the hardware matrix are the price.

**Open questions for Apple** (add to the questions in the research note, section 5)

1. Is `userclient-access` a separate request, or part of the DriverKit group? (It is the only route on macOS, so it goes in the request either way.)
2. Does a dext that failed `Start` because another client held the interface get matched again when that client closes?
3. Does a sandboxed app, or a sandboxed login item, need a sandbox key to open a dext's user client?
4. Do Mac App Store builds rewrite a dext's `CFBundleVersion` in a way that stops it loading?

## Review

An adversarial reviewer (a Fable model, given this file and the source paths, not our conclusions) tried to refute the
plan on 2026-12-13. It checked Apple's pages; it did not re-read the forum threads. Findings, ranked, with what we did:

| # | Finding | Result |
|---|---|---|
| C1 | The draft "Describe" text said only apps in `userclient-access` can connect (the entitlement lists dexts, on the app), that the driver opens the scanner only while scanning (the iPad driver holds it from `Start`), and "three models" (the plist has twelve). | **Accepted.** Checked against Apple's page and `ScanSnipUSBDriver.cpp`. Text rewritten to describe only what exists, with a note to write only what is true on the day of filing. |
| C2 | The spike had no sandboxed step, yet the plan's stop condition is a sandboxed failure. | **Accepted.** Added A0 (sandboxed `IOServiceOpen` on the dext, run first). |
| H1 | `communicates-with-drivers` is not a macOS alternative; `userclient-access` is the only route (Apple's sample works only because its driver has `allow-any-userclient-access`). | **Accepted.** Verified on Apple's page. The either/or is gone; `userclient-access` goes in the request. |
| H2 | "File now, macOS costs nothing extra" is unsupported, and the request needs a Mac app and final bundle IDs that do not exist. | **Accepted in part.** File once the IDs are final; ask for macOS in the same request but accept an iPad-first answer; "one request covers both" is marked not checked. We kept filing early for the iPad's sake: that grant is needed anyway. |
| H3 | Lazy open is weaker than claimed: a standby app holds the interface for good, Home holds it from login, A2 never tests Home after an idle dext, and A5 cannot tell a seize from a configuration reset. | **Accepted.** Limits stated in section 4 (the driver buys a sandbox-safe path, not coexistence with Home). Added A2b, A5 logging and A8. |
| H4 | "Unchanged driver logic" contradicts lazy open: it changes `Start`, the in-flight rule and the error codes, and the iPad driver shares the source. | **Accepted.** Section 2 says so; step 3 is now L, handles the in-flight race, adds a distinct held-by-another error, and re-runs the iPad checks. |
| M1 | Developer mode skips the version check and may need SIP off; removal may need a restart. | **Accepted.** `man systemextensionsctl` was read by the reviewer on its Mac. The SIP point stays marked not checked. |
| M2 | Alternatives missing (temporary exception outside the store, unsandboxed IOUSBHost, Wi-Fi), so "Developer ID first" was incoherent: the driver is never needed there. | **Accepted.** Alternatives table added; triggers 3 and 4 marked weak; the channel advice rewritten. The recommendation (request now, spike, do not build) stands. |
| M3 | The matrix repeats mid-page kills and unplugs in every cell, which CLAUDE.md shows can hang a scanner. | **Accepted.** Once per model, one labelled sheet, Home quit. |
| M4 | Wrong counts (twelve personalities, nine untested), wrong cross-reference, and A1 needs activation code. | **Accepted.** Fixed. |
| M5 | A three-model plist leaves a capability gap against the defaults of `USBChannel.open`. | **Accepted.** Piece 1 says the channel must report "not covered", not "not connected". |
| M6 | Seize described loosely; "nothing else matches" stated as fact. | **Accepted.** Reworded and marked inferred or not checked. |
| L1 | A personal name in a public file. | **Accepted.** Now "the maintainer". |
| L2 | Sleep and wake and re-enumeration only as a test line. | **Accepted.** A reopen policy added as piece 7. |
| L3 | An old driver answers `kIOReturnUnsupported` to the version selector. | **Accepted.** The client reads it as version 0. |
| L4 | `scansnip --transport driver` could never work. | **Accepted.** Dropped. |
| Open question 2 | (Reviewer) The sharing question is already answered by Apple's `Open` page. | **Accepted, verified.** Marked answered. |

Not rejected: every finding was either accepted or accepted in part (H2). Not re-checked: the forum threads cited through
the research note (842748, 847383, 785223, 128181), and the reviewer's recollection that `systemextensionsctl developer
on` is refused with SIP on.
