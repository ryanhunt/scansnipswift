# Note for the App Review appointment

Written 2026-12-12 in Simple Technical English. Replace the text in [brackets]. This is a draft for the maintainer.
Background and sources: [mac-app-sandbox-usb-and-app-review.md](mac-app-sandbox-usb-and-app-review.md).

## Who we are and what the app does

- Our Mac app is [app name]. It scans paper documents.
- It controls Fujitsu and Ricoh ScanSnap document scanners (USB vendor ID 0x04C5). We do not make these scanners.
- It talks to them over USB and over Wi-Fi.
- We wrote the protocol code ourselves. We used public information and tests on scanners we own.
- We use only Apple frameworks. We use no third-party libraries.
- We use no Fujitsu, PFU or Ricoh names, logos or code.
- The scanning code runs in a login item (a background agent inside the app). The user turns it on.
- We want to ship on the Mac App Store, so the app and the login item are sandboxed.

## What we found

- Test system: macOS 27.2, App Sandbox on, `com.apple.security.device.usb` on.
- IOUSBHost fails. `IOServiceOpen` for the USB interface returns `0xe00002e2` (`kIOReturnNotPermitted`).
- The same code works with the sandbox off.
- The legacy IOUSBLib works in the sandbox. We can open the scanner and scan with it.
- Apple's forum thread 851767 shows the same problem. It has no answer on whether this is intended.
- A 2016 Apple answer says `device.usb` gates only `IOUSBDeviceUserClientV2` and `IOUSBInterfaceUserClientV3`. IOUSBHost opens a different class.

## Our plan

- We want to use IOUSBLib in the sandbox, with `device.usb` only. We want no temporary exception.
- We keep IOUSBHost for builds that are not sandboxed.
- We may use a DriverKit driver later.

## Questions, in order of importance

1. Is IOUSBLib an accepted way to reach a USB device from a sandboxed Mac App Store app? Will it stay that way?
2. Is it intended that `device.usb` does not cover IOUSBHost? If not, is a fix planned?
3. If we needed `com.apple.security.temporary-exception.iokit-user-client-class` for `AppleUSBHostFrameworkInterfaceClient`, would App Review accept it? What would you need from us?
4. Does anything in the guidelines stop an app from driving another company's hardware with a protocol we worked out ourselves? Is there anything we should say on the store page or in the review notes?
5. Is a login item that talks to USB hardware in the background acceptable? We register it only after the user turns it on. Is that enough for guideline 2.4.5(iii)?
6. The scanners also work over Wi-Fi. Is there anything we must show for the local network prompt?
7. For DriverKit: do we need permission from the device maker to get a `transport.usb` grant for vendor ID 0x04C5? A DTS engineer said in August 2026 that this is not normally needed. How long does a request take now?

## What we are not asking

- We do not ask you to approve the app or any feature in advance.
- We know the appointment is for guidance only.

## If time is short

Ask questions 1, 3 and 5 first.

## Notes to fill in during the call

- Answer 1:
- Answer 2:
- Answer 3:
- Answer 4:
- Answer 5:
- Answer 6:
- Answer 7:
- Names, dates, any case numbers:
