#if os(macOS)
import AppKit
#endif

/// ScanSnap Home, the scanner maker's own app. While it runs it holds the scanners it has set up: over Wi-Fi a
/// registration answers −4 (busy), and over USB its helper `SshResident` holds the interface from login. Quit it
/// (from its menu bar item, not by killing the helper) before scanning with this package.
///
/// On this Mac, `runningOnThisMac()` finds it. On another computer it shows up only through the scanner: a holder of
/// kind `.pairedHost` in the discovery reply (`VENS.Announcement.holder`), as only ScanSnap Home pairs computers.
/// iOS gives apps no view of other apps, so an iPhone or iPad app can use only the scanner's view.
public enum ScanSnapHome {
    /// The bundle IDs of the parts that hold a scanner: the app, and `SshResident`, the helper started at login
    /// (ScanSnap Home 4.1.0 for macOS).
    public static let bundleIdentifiers = ["com.fujitsu.pfu.ScanSnapHome", "com.fujitsu.pfu.SshResident"]

    #if os(macOS)
    /// The parts of ScanSnap Home running in this user's session (empty if none), as bundle IDs from
    /// `bundleIdentifiers`. Works in a sandboxed app too.
    public static func runningOnThisMac() -> [String] {
        bundleIdentifiers.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
    }
    #endif
}
