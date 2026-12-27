// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MAIN",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "MAIN", targets: ["MainApp"]),
        .executable(name: "MAINEngineer", targets: ["MainEngineer"]),
        .executable(name: "MAINServer", targets: ["MainServer"])
    ],
    targets: [
        .target(name: "MainDomain", path: "engine"),
        .target(name: "MainStore", dependencies: ["MainDomain"], path: "server/Storage"),
        .executableTarget(name: "MainServer", dependencies: ["MainStore", "MainDomain"], path: "server/Runner"),
        .target(name: "MainCore", dependencies: ["MainDomain"], path: "app/Sources/MainCore"),
        .executableTarget(name: "MainEngineer", dependencies: ["MainCore"], path: "app/Sources/MainEngineer"),
        .executableTarget(name: "MainApp", dependencies: ["MainCore", "MainDomain"], path: "app/Sources/MainApp"),
        .testTarget(name: "MainAppTests", dependencies: ["MainApp", "MainCore", "MainDomain"], path: "app/Tests/MainAppTests"),
        .testTarget(name: "MainCoreTests", dependencies: ["MainCore", "MainStore", "MainDomain"], path: "app/Tests/MainCoreTests")
    ]
)
