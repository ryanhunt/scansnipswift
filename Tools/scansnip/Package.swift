// swift-tools-version: 6.0
// A command-line tool for checking ScanSnipScanner against a real scanner. Kept out of the main package so
// that package stays library-only and builds for iOS.
import PackageDescription

let package = Package(
    name: "scansnip",
    platforms: [.macOS(.v13)],
    dependencies: [.package(path: "../..")],
    targets: [
        .executableTarget(
            name: "scansnip",
            dependencies: [
                "ScansnipSupport",
                .product(name: "ScanSnipProtocol", package: "scansnipswift"),
                .product(name: "ScanSnipScanner", package: "scansnipswift"),
                .product(name: "ScanSnipUSB", package: "scansnipswift"),
                .product(name: "ScanSnipCapture", package: "scansnipswift"),
                .product(name: "ScanSnipMetadata", package: "scansnipswift"),
            ]
        ),
        // Which scanner a command may use, and where its pages go: apart from the tool so it can be tested.
        .target(
            name: "ScansnipSupport",
            dependencies: [
                .product(name: "ScanSnipProtocol", package: "scansnipswift"),
                .product(name: "ScanSnipScanner", package: "scansnipswift"),
                .product(name: "ScanSnipUSB", package: "scansnipswift"),
                .product(name: "ScanSnipMetadata", package: "scansnipswift"),
            ]
        ),
        .testTarget(
            name: "ScansnipSupportTests",
            dependencies: ["ScansnipSupport", .product(name: "ScanSnipMetadata", package: "scansnipswift")]
        ),
    ]
)
