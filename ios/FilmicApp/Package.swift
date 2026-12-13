// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FilmicAppMac",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .executable(name: "FilmicApp", targets: ["FilmicApp"])
    ],
    dependencies: [
        .package(path: "Packages/FilmicEngine")
    ],
    targets: [
        .executableTarget(
            name: "FilmicApp",
            dependencies: [
                .product(name: "FilmicEngine", package: "FilmicEngine")
            ],
            path: "App",
            exclude: ["Info.plist"]
        )
    ]
)
