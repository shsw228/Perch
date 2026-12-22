// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Perch",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "PerchKit", targets: ["PerchKit"]),
    ],
    targets: [
        .target(name: "PerchKit"),
    ],
    swiftLanguageModes: [.v5]
)
