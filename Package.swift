// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "task_timer",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "TaskTimerCore", targets: ["TaskTimerCore"]),
        .library(name: "TaskTimerServer", targets: ["TaskTimerServer"]),
        .executable(name: "TaskTimerApp", targets: ["TaskTimerApp"]),
        .executable(name: "task-timer", targets: ["TaskTimerCLI"])
    ],
    targets: [
        .target(
            name: "TaskTimerCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "TaskTimerServer",
            dependencies: ["TaskTimerCore"]
        ),
        .executableTarget(
            name: "TaskTimerApp",
            dependencies: ["TaskTimerCore", "TaskTimerServer"]
        ),
        .executableTarget(
            name: "TaskTimerCLI",
            dependencies: ["TaskTimerCore"]
        ),
        .testTarget(
            name: "TaskTimerCoreTests",
            dependencies: ["TaskTimerCore", "TaskTimerServer"]
        )
    ]
)
