// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Chell",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "Chell", targets: ["Chell"])],
    targets: [
        .target(name: "CPTY", path: "Sources/CPTY"),
        .executableTarget(
            name: "Chell",
            dependencies: ["CPTY"],
            path: "Sources/Chell",
            swiftSettings: [.swiftLanguageMode(.v5), .unsafeFlags(["-Ounchecked"], .when(configuration: .release))],
            linkerSettings: [.linkedFramework("Carbon")]
        ),
        .testTarget(name: "ChellTests", dependencies: ["Chell"], path: "Tests/ChellTests",
                    swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
