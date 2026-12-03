// swift-tools-version: 6.0
import Foundation
import PackageDescription

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let rustLibrary = root.appending(path: ".build/rust/release").path

let package = Package(
    name: "KeyCorrect",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "KeyCorrect", targets: ["KeyCorrect"])
    ],
    targets: [
        .systemLibrary(name: "CKeyCorrectCore"),
        .executableTarget(
            name: "KeyCorrect",
            dependencies: ["CKeyCorrectCore"],
            linkerSettings: [
                .unsafeFlags(["-L", rustLibrary]),
                .linkedLibrary("keycorrect_core")
            ]
        ),
        .testTarget(name: "KeyCorrectTests", dependencies: ["KeyCorrect", "CKeyCorrectCore"])
    ]
)
