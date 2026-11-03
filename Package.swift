// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FangCun",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "FangCun", targets: ["FangCun"]),
        .executable(name: "FangCunFanHelper", targets: ["FangCunFanHelper"]),
        .executable(name: "FangCunChecks", targets: ["FangCunChecks"]),
        .library(name: "FangCunCore", targets: ["FangCunCore"])
    ],
    targets: [
        .target(name: "FangCunCore"),
        .target(name: "SMCBridge", publicHeadersPath: "include", linkerSettings: [.linkedFramework("IOKit")]),
        .target(name: "DisplayBridge", publicHeadersPath: "include", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation"), .linkedFramework("CoreGraphics")]),
        .target(name: "FanSessionBridge", publicHeadersPath: "include", linkerSettings: [.linkedFramework("Security"), .linkedFramework("CoreFoundation")]),
        .target(name: "SpacesBridge", publicHeadersPath: "include", cSettings: [.unsafeFlags(["-fobjc-arc"])],
                linkerSettings: [.linkedFramework("Foundation"), .linkedFramework("ApplicationServices"), .linkedFramework("CoreGraphics")]),
        .executableTarget(
            name: "FangCun", dependencies: ["FangCunCore", "SMCBridge", "DisplayBridge", "SpacesBridge", "FanSessionBridge"],
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ApplicationServices"), .linkedFramework("Carbon"), .linkedFramework("ServiceManagement")]
        ),
        .executableTarget(name: "FangCunFanHelper", dependencies: ["SMCBridge"],
                          linkerSettings: [.linkedFramework("Security"), .linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        .executableTarget(name: "FangCunChecks", dependencies: ["FangCunCore"], path: "Tests/Standalone"),
        .testTarget(name: "FangCunCoreTests", dependencies: ["FangCunCore"])
    ],
    swiftLanguageModes: [.v5]
)
