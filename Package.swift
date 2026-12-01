// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Naveway",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Naveway", targets: ["Naveway"])],
    dependencies: [
        .package(url: "https://github.com/spider-man-peter-park/CodexMeter.git",
                 revision: "dc5f877345bcaab42db80b8b3baffda41d440571")
    ],
    targets: [
        .target(name: "BobPluginBuiltins", path: "Integrations/ServicePlugins/vendor", resources: [.copy("crypto-js.js"), .copy("LICENSE")]),
        .target(name: "NavewaySensors", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        .executableTarget(name: "Naveway", dependencies: [
            "NavewaySensors",
            "BobPluginBuiltins",
            .product(name: "CodexMeterCore", package: "CodexMeter"),
            .product(name: "OrbMotionKit", package: "CodexMeter"),
            .product(name: "ProjectionMotionKit", package: "CodexMeter")
        ], resources: [.copy("Projection/Resources/ProjectionProfile.json")]),
        .testTarget(name: "NavewayTests", dependencies: ["Naveway"])
    ],
    swiftLanguageModes: [.v5]
)
