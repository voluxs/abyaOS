// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "HarnessAppleClient",
    platforms: [
        .macOS(.v15),
        .iOS(.v18)
    ],
    products: [
        .library(
            name: "HarnessContracts",
            targets: ["HarnessContracts"]
        ),
        .library(
            name: "HarnessClient",
            targets: ["HarnessClient"]
        ),
        .library(
            name: "HarnessIOSCore",
            targets: ["HarnessIOSCore"]
        ),
        .library(
            name: "HarnessMacUI",
            targets: ["HarnessMacUI"]
        ),
        .executable(
            name: "HarnessMacApp",
            targets: ["HarnessMacApp"]
        )
    ],
    dependencies: [],
    targets: [
        .target(
            name: "HarnessContracts",
            path: "Shared/HarnessContracts"
        ),
        .target(
            name: "HarnessClient",
            dependencies: ["HarnessContracts"],
            path: "Shared/HarnessClient"
        ),
        .target(
            name: "HarnessIOSCore",
            dependencies: ["HarnessContracts", "HarnessClient"],
            path: "iOS/HarnessIOSCore"
        ),
        .target(
            name: "HarnessMacUI",
            dependencies: ["HarnessContracts", "HarnessClient"],
            path: "macOS/HarnessMacUI"
        ),
        .executableTarget(
            name: "HarnessMacApp",
            dependencies: ["HarnessMacUI", "HarnessContracts", "HarnessClient"],
            path: "macOS/HarnessMacApp"
        ),
        .testTarget(
            name: "HarnessClientTests",
            dependencies: ["HarnessContracts", "HarnessClient"],
            path: "Tests/HarnessClientTests"
        ),
        .testTarget(
            name: "HarnessMacUITests",
            dependencies: ["HarnessContracts", "HarnessClient", "HarnessMacUI"],
            path: "Tests/HarnessMacUITests"
        ),
        .testTarget(
            name: "HarnessIOSCoreTests",
            dependencies: ["HarnessContracts", "HarnessClient", "HarnessIOSCore"],
            path: "Tests/HarnessIOSCoreTests"
        )
    ]
)
