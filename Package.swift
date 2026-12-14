// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "AgentMonitor",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "AgentMonitor", targets: ["AgentMonitor"]),
        .executable(name: "agent-monitor-hook", targets: ["AgentMonitorHook"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.1"),
    ],
    targets: [
        .target(name: "MonitorCore", dependencies: [.product(name: "GRDB", package: "GRDB.swift")]),
        .executableTarget(name: "AgentMonitor", dependencies: ["MonitorCore"]),
        .executableTarget(name: "AgentMonitorHook", dependencies: ["MonitorCore"]),
        .testTarget(name: "MonitorCoreTests", dependencies: ["MonitorCore", "AgentMonitorHook"]),
    ]
)
