// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RepeatDesk",
    platforms: [.macOS("15.0")],
    products: [.executable(name: "RepeatDesk", targets: ["RepeatDesk"])],
    targets: [
        .executableTarget(name: "RepeatDesk"),
        .testTarget(name: "RepeatDeskTests", dependencies: ["RepeatDesk"])
    ]
)
