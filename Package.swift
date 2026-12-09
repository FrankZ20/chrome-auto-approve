// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ChromeAutoApprove",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "ChromeAutoApproveCore",
            targets: ["ChromeAutoApproveCore"]
        ),
        .executable(
            name: "ChromeAutoApprove",
            targets: ["ChromeAutoApprove"]
        )
    ],
    targets: [
        .target(
            name: "ChromeAutoApproveCore",
            path: "Sources/ChromeAutoApproveCore"
        ),
        .executableTarget(
            name: "ChromeAutoApprove",
            dependencies: ["ChromeAutoApproveCore"],
            path: "Sources/ChromeAutoApprove"
        ),
        .testTarget(
            name: "ChromeAutoApproveCoreTests",
            dependencies: ["ChromeAutoApproveCore"],
            path: "Tests/ChromeAutoApproveCoreTests"
        )
    ]
)
