# USB in a sandboxed Mac app: what needs Apple's approval, and what App Review may accept

Research done 2026-12-12 (macOS 27.2, Xcode SDK on the maintainer's Mac). Desk research only: no code was
changed and no scanner was used. Apple's documentation pages were read as Markdown (`.md` on the URL); forum
threads as fetched. Quotes are short. "Staff" means a DTS engineer or other Apple staff, named where the page
names them. Claims marked **inferred** are our reading, not Apple's words. Claims marked **search summary** come
from search-result text, because the page could not be read.

## Short answer

- Opening a USB scanner from a sandboxed app needs **no approval from Apple**. `com.apple.security.device.usb`
  is an ordinary sandbox key, and the legacy IOUSBLib route works under it.
- IOUSBHost does **not** work under that key on macOS 27 (`IOServiceOpen` refused). No Apple source explains
  this, and none says whether it is intended.
- A **DriverKit** driver does need Apple's approval for distribution. Staff say a third-party vendor ID is
  allowed and no authorisation from the device maker is normally needed.
- The main App Review risk is a **temporary-exception entitlement**. The IOUSBLib route with `device.usb`
  avoids one.

## 1. What needs Apple's approval

| Route | Approval? | Source |
|---|---|---|
| `com.apple.security.device.usb` | No. A plain sandbox key; staff say `com.apple.security.*` entitlements are unrestricted and need no provisioning profile. | [Entitlement page](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.device.usb): "whether your app may interact with USB devices". [Thread 774311](https://developer.apple.com/forums/thread/774311) (staff, Feb '25) |
| IOUSBLib (`IOCreatePlugInInterfaceForService`, `IOUSBInterfaceInterface`) in the sandbox | No separate approval; the path `device.usb` gates. | [Thread 65780](https://developer.apple.com/forums/thread/65780) (staff, 2016): the key gates `IOHIDLibUserClient`, `IOUSBDeviceUserClientV2`, `IOUSBInterfaceUserClientV3` in `application.sb`; the profile is "not API" |
| IOUSBHost in the sandbox | No approval route found; fails today. | [Thread 851767](https://developer.apple.com/forums/thread/851767) |
| `temporary-exception.iokit-user-client-class` (`AppleUSBHostFrameworkInterfaceClient`) | Nothing to sign, but App Review must accept it. | [Archived sandbox reference](https://developer.apple.com/library/archive/documentation/Miscellaneous/Reference/EntitlementKeyReference/Chapters/AppSandboxTemporaryExceptionEntitlements.html) |
| `com.apple.vm.device-access` | Yes. Restricted; meant for hypervisor apps. | [Thread 701980](https://developer.apple.com/forums/thread/701980) (staff, May '22): "not as a general mechanism for USB device access" |
| DriverKit on macOS: `com.apple.developer.driverkit`, `transport.usb` (vendor ID), and `userclient-access` on the app | Yes, via Apple's request form. A development-only variant matching any vendor ID is free on a paid account. | [Requesting entitlements](https://developer.apple.com/documentation/driverkit/requesting-entitlements-for-driverkit-development); [thread 842748](https://developer.apple.com/forums/thread/842748) |
| DriverKit on iPadOS (what `Drivers/ScanSnipUSBDriver` uses) | Yes for TestFlight and the App Store: `driverkit` and `transport.usb` on the driver, `communicates-with-drivers` on the app. Development profiles allow any vendor ID. | `Drivers/ScanSnipUSBDriver/README.md` |
| Login item or helper agent (`SMAppService`) | No entitlement; the user approves it in System Settings. | [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice): "subject to user approval" |
| XPC service | No. | |
| Wi-Fi (local network) | No entitlement; a runtime prompt the user grants. | [TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy) |

### The sandbox failure with IOUSBHost

- No source explains `0xe00002e2` (`kIOReturnNotPermitted`). We assume it is the sandbox refusing the open;
  that was not checked.
- The documented gate covers IOUSBLib's user clients. IOUSBHost opens `AppleUSBHostFrameworkInterfaceClient`,
  which is not on that list.
- [Thread 851767](https://developer.apple.com/forums/thread/851767) (macOS 27, Oct '26) reports the same
  failure. The poster read `application.sb` the same way and worked around it with IOUSBLib
  (`IOUSBInterfaceInterface942`). DTS (Quinn) called needing the legacy interface "less than ideal" and asked
  for a bug number. They did not say it is deprecated, blocked or fixed. The poster filed FB25324561.
- Staff said the opposite in Feb '25 (Kevin Elliott, [thread 774311](https://developer.apple.com/forums/thread/774311)):
  `device.usb` "should bypass that failure" for `IOUSBHostInterface`. That does not match macOS 27, so a
  Feedback report from us is justified.
- Staff recommend IOUSBHost over IOUSBLib: "a far nicer API that the old IOUSBLib" (same thread).

### Is IOUSBLib deprecated?

- Only some functions. In the macOS SDK's `IOUSBLib.h`, one function is marked deprecated in favour of its V3
  version. The library and `IOCreatePlugInInterfaceForService` carry no marker.
- No Apple notice of removal or blocking was found. Apple's kernel-extension page deprecates the IOUSBFamily
  kernel interfaces, which is a different layer.
- Watch for it anyway: the "less than ideal" remark and the sandbox gap suggest Apple may change this path.

### DriverKit approval details

- **Vendor ID.** The form asks for "your company's hardware vendor ID for the type of devices". The page does
  not say the ID must be yours.
- **Third-party IDs.** DTS (Kevin Elliott, Aug '26, [thread 842748](https://developer.apple.com/forums/thread/842748)),
  for another company's ID: "our goal has never been to restrict driver development to the original hardware
  developer." Also: "Outside of very unusual circumstances, we don't require any specific authorization."
  `Drivers/ScanSnipUSBDriver/README.md` expects Apple to ask for PFU's authorisation; this suggests otherwise.
  Update the README only after a real request.
- **Timing.** Apple gives no figure ("It varies a bit depending on people schedules and complexity", same
  thread). Developers report over three weeks, and one reports 10+ weeks with the wrong request approved
  ([thread 847383](https://developer.apple.com/forums/thread/847383), search summary).
- **Several vendor IDs.** Developers report getting back one ID per grant
  ([thread 767083](https://developer.apple.com/forums/thread/767083), search summary).
- **Mac App Store.** Allowed. An Apple frameworks engineer: "Yes, this was mentioned in the System Extensions
  session as one of the benefits" ([thread 128181](https://developer.apple.com/forums/thread/128181)). Each
  grant states which distribution channels it covers (search summary).

## 2. App Review: likely, risky, unlikely

The App Review Guidelines were read verbatim only up to 2.5.8. Items marked inferred are our reading.

**Likely to pass**
- **Sandboxed app with `device.usb` and IOUSBLib.** Public headers and a documented key.
  [Guideline 2.5.1](https://developer.apple.com/app-store/review/guidelines/): "Apps may only use public APIs".
  Inferred: IOUSBLib is not a "deprecated technology" under 2.4.5(viii), since the library is not marked
  deprecated. Staff ([thread 768686](https://developer.apple.com/forums/thread/768686), Nov '24) called
  `device.usb` the main sandbox need and said they did not expect an App Store issue, adding that App Review
  decides.
- **Sandboxed login item via `SMAppService`.** Guideline 2.4.5(iii): apps "may not auto-launch or have other
  code run automatically at startup or login without consent". Register it only after the user opts in, with a
  visible toggle. Forum answers say a Service Management login item is the expected route and a hand-installed
  launchd agent will not pass ([thread 750484](https://developer.apple.com/forums/thread/750484), search
  summary). Every helper in the bundle must be sandboxed (search summary).
- **Wi-Fi scanning.** TN3179: "The multicast entitlement isn't required on macOS." Add
  `NSLocalNetworkUsageDescription` (and `NSBonjourServices` for Bonjour) and sign with an Apple-issued
  identity. The launchd exemption does not cover launchd agents, so the agent will be prompted. The prompt had
  bugs on macOS 15 and early macOS 27 betas ([thread 814226](https://developer.apple.com/forums/thread/814226)).

**Risky**
- **`temporary-exception.iokit-user-client-class` for IOUSBHost.** Apple's reference says to file a bug and
  "explain why your app needs the exception" in App Store Connect. DTS (Quinn, Apr '26,
  [thread 823455](https://developer.apple.com/forums/thread/823455)): "App Review rarely approves folks to use
  temporary exception entitlements", though he cannot speak for App Review. In 2018 App Review rejected
  `temporary-exception.sbpl` with `iokit-open`: "will not be granted"
  ([thread 111046](https://developer.apple.com/forums/thread/111046)). No approval for a USB case was found.
- **A reverse-engineered protocol for another company's device.** No guideline against it was found, but the
  5.2 section was read only as a summary. Keep Fujitsu, PFU, Ricoh and ScanSnap names and logos out of the
  app's name and store page, and do not imply endorsement. Inferred.
- **Local-network prompt for the agent on macOS 27 betas.** Test on the shipping OS.

**Unlikely**
- A temporary exception accepted as routine (see above).
- A non-sandboxed helper in a Mac App Store app: guideline 2.4.5(i) requires sandboxing.
- A hand-written `LaunchAgents` plist.
- Root escalation or custom installers: guideline 2.4.5(ii) and (v).

**DriverKit on the Mac App Store.** Possible. The grant must cover the App Store, and the app must be
sandboxed. The user approves the extension in System Settings, and grants are slow. No shipped Mac App Store
app that drives a scanner or label printer over USB was found.

## 3. Outside the Mac App Store

- No App Review. Developer ID, notarization and the hardened runtime apply; the sandbox is optional.
- Unsandboxed IOUSBHost should work as before (inferred from the scanner working unsandboxed). One macOS 15.3
  report has IOUSBHost failing even unsandboxed, so test on the shipping OS.
- A sandboxed Developer ID build still hits the IOUSBHost problem, but temporary exceptions are then fine,
  since nobody reviews them.
- DriverKit on Developer ID is reported to work ([thread 785223](https://developer.apple.com/forums/thread/785223)).

## 4. Channels for asking Apple

Checked 2026-12-12 on Apple's own pages. None of them pre-approves anything.

| Channel | Good for | Limits |
|---|---|---|
| **App Review appointment** ([help page](https://developer.apple.com/help/app-review/before-submitting-for-review/app-review-appointment)). A 30-minute Webex video call with App Review, requested on the Meet with Apple schedule page ([experts](https://developer.apple.com/experts/)). Slots are Tuesdays and Thursdays in local business hours. Include the app's App Store Connect ID if you have one, and specific questions. | Asking how a guideline applies: login items, temporary exceptions, third-party hardware. | "It doesn't replace, expedite, or guarantee the outcome of your app's review." "App Review cannot preapprove apps or specific features." No membership requirement is stated. Forum reports say slots fill up and the option is not visible to every account. |
| **Code-level support** ([page](https://developer.apple.com/support/technical/)). Members can request it for "Apple frameworks, APIs, and tools"; one issue per request, in English. | The IOUSBHost sandbox behaviour, `application.sb`, what `device.usb` gates. | Apple cannot do development work or explain internals. Apple's old limit of 2 incidents a year is no longer enforced, according to a developer's quoted Apple email ([thread 761576](https://developer.apple.com/forums/thread/761576)); the current page gives no count. |
| **Entitlement forms** (linked from the code-level support page: "Request entitlements using entitlement forms and ask for status updates in the resulting email thread"). | The DriverKit grant for `0x04C5`. Put the third-party-vendor question in the "Describe" field. | Slow, as above. |
| **Developer Forums**, tag `iousbhost` or `driverkit`. | Staff (Quinn, Kevin Elliott) answer here, and already have a thread on this exact sandbox problem. | Public. Not a commitment. |
| **Feedback Assistant**. | A bug report that `device.usb` does not cover IOUSBHost. | No reply guaranteed. |

Not read: Apple's `/contact/` page (sign-in redirect) and the code-level support request form.

## 5. Questions only Apple can answer

1. Does `device.usb` intentionally exclude `AppleUSBHostFrameworkInterfaceClient` on macOS 27? Is a fix planned,
   or is IOUSBLib the supported sandbox path?
2. Will IOUSBLib be restricted or removed, and when?
3. Would App Review accept `temporary-exception.iokit-user-client-class` for
   `AppleUSBHostFrameworkInterfaceClient` with a bug number? The poster on
   [thread 851767](https://developer.apple.com/forums/thread/851767) asked and got no answer.
4. Does a DriverKit grant for vendor ID `0x04C5` need the vendor's authorisation, given the Aug '26 DTS
   statement? How long does review take now?
5. Does a sandboxed helper or login item inherit `device.usb`? One forum poster reported a helper failing to
   launch with the entitlement added (search summary).
6. Does App Review accept a login item that drives USB hardware in the background?

## Gaps

- [Thread 741428](https://developer.apple.com/forums/thread/741428),
  [856830](https://developer.apple.com/forums/thread/856830),
  [721509](https://developer.apple.com/forums/thread/721509),
  [847493](https://developer.apple.com/forums/thread/847493) and
  [743878](https://developer.apple.com/forums/thread/743878) returned HTTP 429 and were not read.
- App Store Connect's sandbox-information page returned 404, so the wording shown at upload for temporary
  exceptions is unverified.
- Guideline text after 2.5.8 and the 5.2 section were read only as a summary.
