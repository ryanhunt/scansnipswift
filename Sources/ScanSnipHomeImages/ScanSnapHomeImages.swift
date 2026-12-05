#if os(macOS)
import AppKit
import CoreServices
import ScanSnipProtocol

/// Pictures of ScanSnap models from the user's own copy of ScanSnap Home, found where it is installed.
///
/// The pictures are PFU's artwork, so this package does not ship them: it only points at the copy on the user's Mac,
/// and returns nothing when ScanSnap Home is not installed. Apps should keep a picture of their own for that case.
/// The names below are ScanSnap Home 4.2's (checked 2026-12-06); a later version may rename or drop them, and every
/// lookup then returns nil.
///
/// ```swift
/// if let home = ScanSnapHomeImages(), let icon = home.image(.listIcon, model: "iX500") { … }
/// let file = ScanSnapHomeImages()?.pictureFile(model: ScanSnapModel.iX100)   // a PNG on disk
/// ```
///
/// A sandboxed app can read other apps' bundles in /Applications, but that is not yet checked here.
public struct ScanSnapHomeImages: Sendable {
    /// ScanSnap Home's bundle identifier.
    public static let bundleIdentifier = "com.fujitsu.pfu.ScanSnapHome"

    /// Where ScanSnap Home is installed.
    public let appURL: URL

    /// A picture in ScanSnap Home's asset catalog.
    public enum Kind: Sendable, Hashable {
        /// The small icon beside each scanner in Home's Preferences > Scanner list: 25 × 25 points, 1x only.
        case listIcon
        /// The larger picture of the scanner: about 164 × 118 points.
        case picture
    }

    /// Finds ScanSnap Home through Launch Services (it is usually `/Applications/ScanSnapHomeMain.app`); nil when it
    /// is not installed.
    public init?() {
        guard let url = Self.installedAppURL() else { return nil }
        self.init(appURL: url)
    }

    /// Uses ScanSnap Home at `appURL`; nil when nothing is there.
    public init?(appURL: URL) {
        guard FileManager.default.fileExists(atPath: appURL.appendingPathComponent("Contents/Info.plist").path) else {
            return nil
        }
        self.appURL = appURL
    }

    /// The asset name ScanSnap Home uses for a model, for example `icn_iX500_s` or `ix500`. `model` is the name as
    /// printed on the scanner and in its discovery reply ("iX500", "iX1500", "S1300"), with or without "ScanSnap ".
    public static func assetName(_ kind: Kind, model: String) -> String {
        let name = modelName(model)
        switch kind {
        case .listIcon: return "icn_\(name)_s"
        case .picture: return name.lowercased()
        }
    }

    /// Loads a picture from ScanSnap Home's asset catalog, or nil if Home has none for this model.
    public func image(_ kind: Kind, model: String) -> NSImage? {
        Bundle(url: appURL)?.image(forResource: Self.assetName(kind, model: model))
    }

    /// Loads a picture of a model this package knows.
    public func image(_ kind: Kind, model: ScanSnapModel) -> NSImage? {
        image(kind, model: model.name)
    }

    /// The model's picture as a PNG file on disk (about 145 × 80 pixels, 1x only), or nil if Home has none. The only
    /// one of Home's model pictures that is a file of its own: the others are inside its asset catalog (`image`).
    public func pictureFile(model: String) -> URL? {
        let url = appURL.appendingPathComponent("Contents/Helpers/SshResident.app/Contents/Resources")
            .appendingPathComponent(Self.assetName(.picture, model: model) + ".png")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The picture file of a model this package knows.
    public func pictureFile(model: ScanSnapModel) -> URL? {
        pictureFile(model: model.name)
    }

    /// "ScanSnap iX500  " → "iX500".
    private static func modelName(_ model: String) -> String {
        var words = model.split(separator: " ")
        if words.first?.lowercased() == "scansnap" { words.removeFirst() }
        return words.joined(separator: " ")
    }

    private static func installedAppURL() -> URL? {
        let urls = LSCopyApplicationURLsForBundleIdentifier(bundleIdentifier as CFString, nil)?
            .takeRetainedValue() as? [URL]
        return urls?.first
    }
}
#endif
