// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "Kumone",
    defaultLocalization: "zh-Hans",
    platforms: [.iOS(.v16)],
    products: [.library(name: "KumoneCore", targets: ["KumoneCore"])],
    targets: [
        .target(name: "KumoneCore", dependencies: ["KumoneAudioDSP"],
                path: "Sources/Kumone", exclude: ["Resources"],
                swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "KumoneAudioDSP", path: "Sources/KumoneAudioDSP",
                publicHeadersPath: "include")
    ]
)
