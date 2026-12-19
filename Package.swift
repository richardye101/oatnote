// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Oatnote",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(name: "OatnoteCore", targets: ["OatnoteCore"]),
        .executable(name: "Oatnote", targets: ["Oatnote"])
    ],
    targets: [
        .binaryTarget(
            name: "SherpaOnnxC",
            path: "Vendor/sherpa-onnx.xcframework"
        ),
        .target(
            name: "OatnoteCore",
            dependencies: ["SherpaOnnxC"],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedFramework("Accelerate"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreML"),
                .linkedFramework("EventKit"),
                .linkedFramework("Speech")
            ]
        ),
        .executableTarget(
            name: "Oatnote",
            dependencies: ["OatnoteCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .testTarget(
            name: "OatnoteCoreTests",
            dependencies: ["OatnoteCore"]
        )
    ]
)
