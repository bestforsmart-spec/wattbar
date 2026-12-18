// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WattBar",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "CSMC",
            path: "Sources/CSMC",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "WattBar",
            dependencies: ["CSMC"],
            path: "Sources/WattBar",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
    ]
)
