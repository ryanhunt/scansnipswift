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
        // Talks to a scanner over USB: IOUSBHost on macOS, the ScanSnip driver extension (Drivers/ScanSnipUSBDriver)
        // on iPadOS.
        .library(name: "ScanSnipUSB", targets: ["ScanSnipUSB"]),
        // Reads USB captures (pcap/pcapng from USBPcap or Linux usbmon) and rebuilds the scanner commands in them,
        // for learning what an app sends. Tooling, not needed by apps.
        .library(name: "ScanSnipCapture", targets: ["ScanSnipCapture"]),
    ],
    targets: [
        .target(name: "ScanSnipProtocol"),
        .testTarget(name: "ScanSnipProtocolTests", dependencies: ["ScanSnipProtocol"]),
        .target(name: "ScanSnipScanner", dependencies: ["ScanSnipProtocol"]),
        .testTarget(name: "ScanSnipScannerTests", dependencies: ["ScanSnipScanner"]),
        // C client for the iPadOS driver extension: IOKit has no Swift module on iOS.
        .target(name: "CScanSnipDriverKit",
                linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        .target(name: "ScanSnipUSB", dependencies: ["ScanSnipProtocol", "ScanSnipScanner", "CScanSnipDriverKit"]),
        .testTarget(name: "ScanSnipUSBTests", dependencies: ["ScanSnipUSB"]),
        .target(name: "ScanSnipCapture", dependencies: ["ScanSnipProtocol"]),
        .testTarget(name: "ScanSnipCaptureTests", dependencies: ["ScanSnipCapture"]),
    ]
)
