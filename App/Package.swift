// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "SpellCheck",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "SpellCheck", targets: ["SpellCheck"]),
        .executable(name: "SpellCheckWidget", targets: ["SpellCheckWidget"])
    ],
    dependencies: [
        .package(path: "../Core"),
        .package(path: "../Engine"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.7.0")
    ],
    targets: [
        .target(
            name: "SpellCheckStats",
            dependencies: [
                .product(name: "SpellCheckCore", package: "Core"),
                .product(name: "SpellCheckEngine", package: "Engine")
            ],
            path: "Sources/SpellCheckStats"
        ),
        .executableTarget(
            name: "SpellCheck",
            dependencies: [
                "SpellCheckStats",
                .product(name: "SpellCheckCore", package: "Core"),
                .product(name: "SpellCheckEngine", package: "Engine"),
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/SpellCheck"
        ),
        .executableTarget(
            name: "SpellCheckWidget",
            dependencies: [
                "SpellCheckStats",
                .product(name: "SpellCheckCore", package: "Core"),
                .product(name: "SpellCheckEngine", package: "Engine")
            ],
            path: "Sources/SpellCheckWidget"
        ),
        .testTarget(
            name: "SpellCheckTests",
            dependencies: ["SpellCheck", "SpellCheckStats"],
            path: "Tests/SpellCheckTests"
        )
    ]
)
