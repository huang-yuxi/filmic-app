// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FilmicEngine",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "FilmicEngine",
            targets: ["FilmicEngine"]
        ),
        .executable(
            name: "FilmicVerify",
            targets: ["FilmicVerify"]
        )
    ],
    targets: [
        .target(
            name: "FilmicEngine",
            resources: [
                .copy("Metal/FilmicShaders.metal")
            ]
        ),
        .executableTarget(
            name: "FilmicVerify",
            dependencies: ["FilmicEngine"]
        ),
        .testTarget(
            name: "FilmicEngineTests",
            dependencies: ["FilmicEngine"]
        )
    ]
)
