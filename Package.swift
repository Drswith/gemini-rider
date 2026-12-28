// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GeminiRider",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "geminirider", targets: ["geminirider"])],
    targets: [
        .target(name: "GeminiRiderCore"),
        .target(name: "GeminiRiderAX", dependencies: ["GeminiRiderCore"]),
        .target(name: "GeminiRiderFS", dependencies: ["GeminiRiderCore"]),
        .target(name: "GeminiRiderRouter", dependencies: [
            "GeminiRiderCore", "GeminiRiderAX", "GeminiRiderFS",
        ]),
        .executableTarget(name: "geminirider", dependencies: ["GeminiRiderCore", "GeminiRiderAX", "GeminiRiderRouter"]),
        .testTarget(name: "GeminiRiderCoreTests", dependencies: ["GeminiRiderCore"]),
        .testTarget(name: "GeminiRiderAXTests", dependencies: ["GeminiRiderAX"]),
        .testTarget(name: "GeminiRiderRouterTests", dependencies: ["GeminiRiderRouter", "GeminiRiderCore", "GeminiRiderAX", "GeminiRiderFS"]),
        .testTarget(name: "GeminiRiderFSTests", dependencies: ["GeminiRiderFS"]),
    ],
    swiftLanguageModes: [.v6]
)
