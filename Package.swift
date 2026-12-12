// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ScanSnip",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        // Wire formats only, no I/O: the iX500 Wi-Fi ("VENS") protocol, SCSI sense data, the model table.
        .library(name: "ScanSnipProtocol", targets: ["ScanSnipProtocol"]),
        // Talks to a scanner over Wi-Fi with Network.framework: discovery and scan sessions.
        .library(name: "ScanSnipScanner", targets: ["ScanSnipScanner"]),
        // Talks to a scanner over USB: IOUSBHost or IOUSBLib (sandboxed apps) on macOS, the ScanSnip driver extension
        // (Drivers/ScanSnipUSBDriver) on iPadOS.
        .library(name: "ScanSnipUSB", targets: ["ScanSnipUSB"]),
        // Reads USB captures (pcap/pcapng from USBPcap or Linux usbmon) and rebuilds the scanner commands in them,
        // for learning what an app sends. Tooling, not needed by apps.
        .library(name: "ScanSnipCapture", targets: ["ScanSnipCapture"]),
        // Optional scan provenance (scanner, firmware, time, resolution, side) written into JPEG, PNG and TIFF pages
        // without re-encoding, and into a PDFDocument's info. Apple frameworks only (ImageIO, CoreGraphics, PDFKit).
        .library(name: "ScanSnipMetadata", targets: ["ScanSnipMetadata"]),
        // macOS only: pictures of each model from the user's installed ScanSnap Home (PFU's artwork, not shipped
        // here); nothing when Home is not installed.
        .library(name: "ScanSnipHomeImages", targets: ["ScanSnipHomeImages"]),
        // For an app's tests, not the app: in-memory scanners that speak the Wi-Fi protocols as the real ones were seen
        // to (an iX100 or iX500, and an iX1500), so standby, the Scan button, pages and the release run without hardware.
        .library(name: "ScanSnipTesting", targets: ["ScanSnipTesting"]),
    ],
    targets: [
        .target(name: "ScanSnipProtocol"),
        .target(name: "ScanSnipMetadata"),
        .testTarget(name: "ScanSnipMetadataTests", dependencies: ["ScanSnipMetadata"]),
        .testTarget(name: "ScanSnipProtocolTests", dependencies: ["ScanSnipProtocol"]),
        .target(name: "ScanSnipScanner", dependencies: ["ScanSnipProtocol", "ScanSnipMetadata"]),
        .target(name: "ScanSnipTesting", dependencies: ["ScanSnipProtocol", "ScanSnipScanner"]),
        .testTarget(name: "ScanSnipScannerTests", dependencies: ["ScanSnipScanner", "ScanSnipMetadata", "ScanSnipTesting"]),
        .testTarget(name: "ScanSnipTestingTests", dependencies: ["ScanSnipTesting", "ScanSnipScanner", "ScanSnipProtocol"]),
        // C client for the iPadOS driver extension: IOKit has no Swift module on iOS.
        .target(name: "CScanSnipDriverKit",
                linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        // macOS only: IOKit's IOUSBLib plug-in, the USB route the App Sandbox allows (IOUSBHost is refused there).
        // COM-style C, so a thin C layer calls it.
        .target(name: "CScanSnipIOUSBLib",
                linkerSettings: [.linkedFramework("IOKit", .when(platforms: [.macOS])),
                                 .linkedFramework("CoreFoundation", .when(platforms: [.macOS]))]),
        .target(name: "ScanSnipUSB", dependencies: [
            "ScanSnipProtocol", "ScanSnipScanner", "ScanSnipMetadata", "CScanSnipDriverKit",
            .target(name: "CScanSnipIOUSBLib", condition: .when(platforms: [.macOS])),
        ]),
        .testTarget(name: "ScanSnipUSBTests", dependencies: ["ScanSnipUSB", "ScanSnipMetadata"]),
        .target(name: "ScanSnipCapture", dependencies: ["ScanSnipProtocol"]),
        .testTarget(name: "ScanSnipCaptureTests", dependencies: ["ScanSnipCapture"]),
        .target(name: "ScanSnipHomeImages", dependencies: ["ScanSnipProtocol"]),
        .testTarget(name: "ScanSnipHomeImagesTests", dependencies: ["ScanSnipHomeImages"]),
    ]
)
