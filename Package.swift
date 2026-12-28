// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "TerminalKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TerminalKit", targets: ["TerminalKit"]),
        .library(name: "TerminalUI", targets: ["TerminalUI"]),
        .library(name: "TerminalWorkspace", targets: ["TerminalWorkspace"]),
        .library(name: "TerminalCore", targets: ["TerminalCore"]),
        .library(name: "TerminalRuntime", targets: ["TerminalRuntime"]),
        .library(name: "TerminalPTY", targets: ["TerminalPTY"]),
        .executable(name: "TerminalDaemon", targets: ["TerminalDaemon"]),
        .executable(name: "TerminalTools", targets: ["TerminalTools"])
    ],
    dependencies: [
        .package(path: "../agent-providers"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.21.0")
    ],
    targets: [
        .target(name: "TerminalCore"),
        .target(name: "TerminalUI", dependencies: ["TerminalCore", "TerminalRuntime", "SwiftTerm"]),
        .target(name: "TerminalWorkspace", dependencies: [
            "TerminalCore", "TerminalRuntime", "TerminalUI", "SwiftTerm",
            .product(name: "AgentProviders", package: "agent-providers")
        ]),
        .target(name: "TerminalKit", dependencies: [
            "TerminalCore", "TerminalRuntime", "TerminalUI", "TerminalWorkspace",
            .product(name: "AgentProviders", package: "agent-providers")
        ]),
        .testTarget(name: "WorkspaceTests", dependencies: ["TerminalKit"]),
        .target(name: "TerminalRuntime", dependencies: ["TerminalCore"]),
        .target(name: "TerminalPTY"),
        .executableTarget(name: "TerminalDaemon", dependencies: ["TerminalCore", "TerminalRuntime", "TerminalPTY", "SwiftTerm"]),
        .executableTarget(name: "TerminalTools", dependencies: ["TerminalCore", "TerminalRuntime"]),
        .testTarget(name: "CoreTests", dependencies: ["TerminalCore"]),
        .testTarget(name: "RuntimeTests", dependencies: ["TerminalRuntime"])
    ]
)
