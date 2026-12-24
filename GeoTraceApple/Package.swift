// swift-tools-version:5.9
// Lets the pure-Swift core be unit-tested with `swift test` on a Mac, no simulator needed.
// The iOS app itself is built from project.yml (XcodeGen).
import PackageDescription

let package = Package(
    name: "GeoTraceCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "GeoTraceCore", targets: ["GeoTraceCore"])],
    targets: [
        .target(name: "GeoTraceCore", path: "GeoTraceCore"),
        .testTarget(name: "GeoTraceCoreTests", dependencies: ["GeoTraceCore"], path: "GeoTraceCoreTests")
    ]
)
