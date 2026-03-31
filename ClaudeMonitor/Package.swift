// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "ClaudeMonitor",
    platforms: [
        .macOS(.v13),
    ],
    targets: [
        .target(
            name: "ClaudeMonitorLib",
            path: "Sources/ClaudeMonitorLib"
        ),
        .executableTarget(
            name: "ClaudeMonitor",
            dependencies: ["ClaudeMonitorLib"],
            path: "Sources/ClaudeMonitor"
        ),
        .testTarget(
            name: "ClaudeMonitorTests",
            dependencies: ["ClaudeMonitorLib"],
            path: "Tests/ClaudeMonitorTests"
        ),
    ]
)
